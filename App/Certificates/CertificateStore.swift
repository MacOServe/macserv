import CryptoKit
import Foundation
import Observation

/// Creates, imports, issues and renews certificates. The list lives in the user's settings;
/// the files live in root-owned folders written by the helper, with private keys readable by
/// root only.
@MainActor @Observable
final class CertificateStore {
    private static let settingsName = "certificates"
    static let apacheLabel = MSConstants.managedLabelPrefix + "apache"

    private(set) var certificates: [ManagedCertificate]
    private(set) var info: [UUID: CertificateInfo] = [:]
    /// Certificates Let's Encrypt is working on right now.
    private(set) var inProgress: Set<UUID> = []

    /// Which websites use each certificate (set up by AppModel, from Apache's settings).
    var usage: () -> [UUID: [String]] = { [:] }

    private let homebrew: Homebrew
    private let helper: HelperClient
    private let activity: ActivityLog

    init(homebrew: Homebrew, helper: HelperClient, activity: ActivityLog) {
        self.homebrew = homebrew
        self.helper = helper
        self.activity = activity
        certificates = SettingsFile.load([ManagedCertificate].self, name: Self.settingsName) ?? []
    }

    private func save() throws {
        try SettingsFile.save(certificates, name: Self.settingsName)
    }

    func certificate(_ id: UUID) -> ManagedCertificate? {
        certificates.first { $0.id == id }
    }

    /// Has a certificate file, so websites can use it.
    func isReady(_ certificate: ManagedCertificate) -> Bool {
        certificate.kind != .request && FileManager.default.fileExists(atPath: CertificatePaths.certificate(certificate.id))
    }

    var readyCertificates: [ManagedCertificate] { certificates.filter(isReady) }

    // MARK: - Reading

    /// The OpenSSL Homebrew's Apache uses (macOS's own LibreSSL lacks options MacServ needs).
    var openssl: String? {
        guard let prefix = homebrew.prefix else { return nil }
        return ["\(prefix)/opt/openssl@4/bin/openssl", "\(prefix)/opt/openssl@3/bin/openssl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func requireOpenSSL() throws -> String {
        guard let openssl else { throw MacServError("OpenSSL isn't installed. Install Apache (Web) first; it brings Homebrew's OpenSSL with it.") }
        return openssl
    }

    func refreshInfo() async {
        for certificate in certificates where isReady(certificate) {
            if let parsed = await readInfo(CertificatePaths.certificate(certificate.id)) { info[certificate.id] = parsed }
        }
    }

    func readInfo(_ path: String) async -> CertificateInfo? {
        guard let openssl,
              let result = try? await ProcessRunner.run(openssl, [
                  "x509", "-in", path, "-noout", "-subject", "-issuer", "-enddate", "-ext", "subjectAltName",
                  "-nameopt", "RFC2253", "-dateopt", "iso_8601",
              ]),
              result.exitCode == 0 else { return nil }
        return CertificateInfo.parse(result.stdout)
    }

    /// The request (CSR) text to send to a certificate authority.
    func requestText(_ id: UUID) -> String? {
        try? String(contentsOfFile: CertificatePaths.request(id), encoding: .utf8)
    }

    // MARK: - Self-signed and requests

    @discardableResult
    func createSelfSigned(name: String, domains: [String]) async throws -> UUID {
        try ManagedCertificate.validate(name: name)
        try ManagedCertificate.validate(domains: domains, allowWildcards: true)
        var certificate = ManagedCertificate(name: name, kind: .selfSigned, domains: domains)
        certificate.id = UUID()
        try await generateSelfSigned(domains: domains, certificatePath: CertificatePaths.certificate(certificate.id),
                                     keyPath: CertificatePaths.key(certificate.id))
        certificates.append(certificate)
        try save()
        await refreshInfo()
        activity.add("Certificates", "Created a self-signed certificate for \(domains.joined(separator: ", ")).")
        return certificate.id
    }

    /// MacServ's own certificate for HTTPS requests that match no website. Made once.
    func ensureFallback(serverName: String) async throws {
        guard !FileManager.default.fileExists(atPath: CertificatePaths.fallbackCertificate) else { return }
        try await generateSelfSigned(domains: [serverName], certificatePath: CertificatePaths.fallbackCertificate,
                                     keyPath: CertificatePaths.fallbackKey)
        activity.add("Certificates", "Created MacServ's fallback certificate for HTTPS requests that match no website.")
    }

    /// Valid for 825 days, the most macOS accepts for a certificate you trust yourself.
    private func generateSelfSigned(domains: [String], certificatePath: String, keyPath: String) async throws {
        let openssl = try requireOpenSSL()
        try await withScratchFolder { scratch in
            let result = try await ProcessRunner.run(openssl, [
                "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-noenc",
                "-keyout", "\(scratch)/key.pem", "-out", "\(scratch)/cert.pem", "-days", "825",
                "-subj", "/CN=\(domains[0])",
                "-addext", "subjectAltName=" + domains.map { "DNS:\($0)" }.joined(separator: ","),
                "-addext", "extendedKeyUsage=serverAuth",
                "-addext", "basicConstraints=critical,CA:FALSE",
            ])
            guard result.exitCode == 0 else { throw MacServError("OpenSSL couldn't create the certificate:\n\(result.combinedOutput)") }
            try await install(keyFrom: "\(scratch)/key.pem", to: keyPath)
            try await install(certificateFrom: "\(scratch)/cert.pem", to: certificatePath)
        }
    }

    /// Makes a private key and a request (CSR) to send to a certificate authority.
    func createRequest(name: String, domains: [String], organization: String, country: String) async throws {
        try ManagedCertificate.validate(name: name)
        try ManagedCertificate.validate(domains: domains, allowWildcards: true)
        guard organization.count <= 64, !organization.contains(where: { "/\"\\=+".contains($0) || $0.isNewline }) else {
            throw MacServError("Use an organisation name of up to 64 characters, without / \" \\ = or +.")
        }
        guard country.isEmpty || country.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else {
            throw MacServError("Use a two-letter country code, such as GB or US.")
        }
        let openssl = try requireOpenSSL()
        var certificate = ManagedCertificate(name: name, kind: .request, domains: domains)
        certificate.id = UUID()
        var subject = "/CN=\(domains[0])"
        if !organization.isEmpty { subject += "/O=\(organization)" }
        if !country.isEmpty { subject += "/C=\(country)" }

        try await withScratchFolder { scratch in
            let result = try await ProcessRunner.run(openssl, [
                "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-noenc",
                "-keyout", "\(scratch)/key.pem", "-out", "\(scratch)/request.csr", "-subj", subject,
                "-addext", "subjectAltName=" + domains.map { "DNS:\($0)" }.joined(separator: ","),
            ])
            guard result.exitCode == 0 else { throw MacServError("OpenSSL couldn't create the request:\n\(result.combinedOutput)") }
            try await install(keyFrom: "\(scratch)/key.pem", to: CertificatePaths.key(certificate.id))
            try await install(certificateFrom: "\(scratch)/request.csr", to: CertificatePaths.request(certificate.id))
        }
        certificates.append(certificate)
        try save()
        activity.add("Certificates", "Created a certificate request for \(domains.joined(separator: ", ")).")
    }

    /// Adds the certificate a certificate authority signed, after checking it matches the request.
    /// `pem` may include the authority's intermediate certificates after it.
    func installSigned(_ id: UUID, pem: String) async throws {
        guard var certificate = certificate(id), certificate.kind == .request else { return }
        let openssl = try requireOpenSSL()
        try await withScratchFolder { scratch in
            let path = "\(scratch)/cert.pem"
            try Data(pem.utf8).write(to: URL(fileURLWithPath: path))
            let certificateKey = try await publicKey(openssl, ["x509", "-in", path, "-noout", "-pubkey"], what: "the certificate")
            let requestKey = try await publicKey(openssl, ["req", "-in", CertificatePaths.request(id), "-noout", "-pubkey"], what: "the request")
            guard certificateKey == requestKey else {
                throw MacServError("This certificate wasn't made from this request (their keys don't match).")
            }
            try await install(certificateFrom: path, to: CertificatePaths.certificate(id))
        }
        certificate.kind = .signed
        replace(certificate)
        try save()
        await refreshInfo()
        activity.add("Certificates", "Added the signed certificate for \(certificate.displayName).")
    }

    /// Brings in a certificate and its (unencrypted) private key, after checking they belong together.
    func importCertificate(name: String, certificatePEM: Data, keyPEM: Data) async throws {
        try ManagedCertificate.validate(name: name)
        let openssl = try requireOpenSSL()
        var certificate = ManagedCertificate(name: name, kind: .imported)
        certificate.id = UUID()
        try await withScratchFolder { scratch in
            let certPath = "\(scratch)/cert.pem"
            let keyPath = "\(scratch)/key.pem"
            try certificatePEM.write(to: URL(fileURLWithPath: certPath))
            try keyPEM.write(to: URL(fileURLWithPath: keyPath))
            let certificateKey = try await publicKey(openssl, ["x509", "-in", certPath, "-noout", "-pubkey"], what: "the certificate")
            let privateKey = try await publicKey(openssl, ["pkey", "-in", keyPath, "-pubout", "-passin", "pass:"],
                                                 what: "the private key (it must be PEM and not password-protected)")
            guard certificateKey == privateKey else { throw MacServError("This private key doesn't belong to this certificate.") }
            let parsed = await readInfo(certPath)
            certificate.domains = parsed?.names ?? []
            try await install(keyFrom: keyPath, to: CertificatePaths.key(certificate.id))
            try await install(certificateFrom: certPath, to: CertificatePaths.certificate(certificate.id))
        }
        certificates.append(certificate)
        try save()
        await refreshInfo()
        activity.add("Certificates", "Imported the certificate \(certificate.displayName).")
    }

    private func publicKey(_ openssl: String, _ arguments: [String], what: String) async throws -> String {
        let result = try await ProcessRunner.run(openssl, arguments)
        guard result.exitCode == 0, result.stdout.contains("PUBLIC KEY") else {
            throw MacServError("Couldn't read \(what).")
        }
        return result.stdout
    }

    // MARK: - Let's Encrypt

    /// How Let's Encrypt checks a certificate through DNS: the provider and its values.
    struct DNSCheck: Sendable {
        var provider: DNSProvider
        var settings: [String: String] = [:]
        var secrets: [String: String] = [:]
    }

    /// Gets a certificate from Let's Encrypt. Without `dns`, Let's Encrypt checks each domain by
    /// fetching a file over plain HTTP (port 80), so each domain must point to this Mac in public
    /// DNS, port 80 must reach it from the internet, and Web must be running. With `dns`, lego
    /// adds a TXT record through the provider instead: wildcards work, and nothing needs to reach
    /// this Mac.
    func requestLetsEncrypt(name: String, domains: [String], email: String, staging: Bool, dns: DNSCheck? = nil) async throws {
        try ManagedCertificate.validate(name: name)
        try ManagedCertificate.validate(domains: domains, allowWildcards: dns != nil)
        try ManagedCertificate.validate(email: email)
        if let dns { try dns.provider.validate(settings: dns.settings, secrets: dns.secrets) }
        if dns == nil, !(await SystemChecks.isLaunchdJobLoaded("system/\(Self.apacheLabel)")) {
            throw MacServError("Start Web first: Let's Encrypt checks your domains through it.")
        }
        guard let prefix = homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        let lego = "\(prefix)/bin/lego"
        if !FileManager.default.isExecutableFile(atPath: lego) {
            try await homebrew.install(["lego"])
        }

        var certificate = ManagedCertificate(name: name, kind: .letsEncrypt, domains: domains, email: email, useStagingServer: staging)
        certificate.id = UUID()
        if let dns {
            certificate.dnsProvider = dns.provider.id
            certificate.dnsSettings = dns.settings.filter { key, _ in dns.provider.fields.contains { !$0.secret && $0.variable == key } }
        }
        try await prepareLegoAccount()
        // Readable, so the app can see when cert.pem arrives; lego keeps its own data in a private subfolder.
        try await helper.createDirectory(CertificatePaths.folder(certificate.id))
        if let dns { try await writeDNSSecrets(dns, for: certificate.id) }
        try await helper.writeFile(CertificatePaths.legoScript(certificate.id),
                                   contents: Data(LegoScript.render(certificate, lego: lego, apacheLabel: Self.apacheLabel).utf8),
                                   mode: 0o700)
        certificates.append(certificate)
        try save()

        do {
            try await runLego(certificate, mode: "issue")
        } catch {
            // Nothing usable came of it, so don't leave a half-made certificate behind.
            try? await helper.removeFile(CertificatePaths.folder(certificate.id))
            certificates.removeAll { $0.id == certificate.id }
            try? save()
            throw error
        }

        // Renew daily at a quiet, random minute (lego only renews when it's due).
        let renew = DaemonSpec(
            label: CertificatePaths.renewLabel(certificate),
            programArguments: ["/bin/sh", CertificatePaths.legoScript(certificate.id), "renew"],
            keepAlive: false,
            runAtLoad: false,
            calendarInterval: ["Hour": Int.random(in: 2...5), "Minute": Int.random(in: 0...59)]
        )
        try await helper.installDaemon(renew)
        try await helper.startDaemon(renew.label)
        await refreshInfo()
        activity.add("Certificates", "Let's Encrypt issued a certificate for \(domains.joined(separator: ", ")). It renews automatically.")
    }

    /// The DNS provider's secrets, each in a file that root owns and only lego's account can read.
    private func writeDNSSecrets(_ dns: DNSCheck, for id: UUID) async throws {
        let folder = CertificatePaths.dnsFolder(id)
        try await helper.createDirectory(folder, mode: 0o750, group: CertificatePaths.legoAccount)
        for file in dns.provider.secretFiles(dns.secrets) {
            try await helper.writeFile(folder + "/" + file.name, contents: Data(file.contents.utf8), mode: 0o640, group: CertificatePaths.legoAccount)
        }
    }

    /// New credentials for a certificate checked through DNS (when a token expires or is replaced).
    func updateDNSCheck(_ id: UUID, settings: [String: String], secrets: [String: String]) async throws {
        guard var certificate = certificate(id), let provider = DNSProvider.named(certificate.dnsProvider) else { return }
        try provider.validate(settings: settings, secrets: secrets)
        guard let prefix = homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        try await writeDNSSecrets(DNSCheck(provider: provider, settings: settings, secrets: secrets), for: id)
        certificate.dnsSettings = settings.filter { key, _ in provider.fields.contains { !$0.secret && $0.variable == key } }
        try await helper.writeFile(CertificatePaths.legoScript(id),
                                   contents: Data(LegoScript.render(certificate, lego: "\(prefix)/bin/lego", apacheLabel: Self.apacheLabel).utf8),
                                   mode: 0o700)
        replace(certificate)
        try save()
        activity.add("Certificates", "Changed the \(provider.name) credentials for \(certificate.displayName).")
    }

    /// lego's hidden account, and the folder for Let's Encrypt's checks, which it writes to.
    private func prepareLegoAccount() async throws {
        if getpwnam(CertificatePaths.legoAccount) == nil { try await helper.createSiteAccount(CertificatePaths.legoAccount) }
        try await ensureKeyGroup()
        try await helper.createDirectory(CertificatePaths.acmeChallengeDirectory, mode: 0o755, owner: CertificatePaths.legoAccount)
    }

    /// Brings Let's Encrypt certificates' scripts up to date with this version of MacServ (run at
    /// launch): since 0.9.0 beta 6, lego runs as its own account rather than root.
    func updateLegoScripts() async {
        let letsEncrypt = certificates.filter { $0.kind == .letsEncrypt }
        guard !letsEncrypt.isEmpty, let prefix = homebrew.prefix else { return }
        do {
            try await prepareLegoAccount()
            for certificate in letsEncrypt {
                let path = CertificatePaths.legoScript(certificate.id)
                let text = Data(LegoScript.render(certificate, lego: "\(prefix)/bin/lego", apacheLabel: Self.apacheLabel).utf8)
                if (try? await helper.readConfigFile(path)) != text {
                    try await helper.writeFile(path, contents: text, mode: 0o700)
                }
            }
        } catch {
            activity.add("Certificates", "Couldn't update Let's Encrypt's scripts: \(error.localizedDescription)", isError: true)
        }
    }

    /// Renews a Let's Encrypt certificate now, whether or not it's due.
    func renewNow(_ id: UUID) async throws {
        guard let certificate = certificate(id), certificate.kind == .letsEncrypt else { return }
        try await runLego(certificate, mode: "force")
        await refreshInfo()
        activity.add("Certificates", "Renewed \(certificate.displayName).")
    }

    /// Runs the lego script once as a root launchd job and waits for its result line.
    private func runLego(_ certificate: ManagedCertificate, mode: String) async throws {
        guard !inProgress.contains(certificate.id) else { throw MacServError("Let's Encrypt is already working on this certificate.") }
        inProgress.insert(certificate.id)
        defer { inProgress.remove(certificate.id) }

        let spec = DaemonSpec(
            label: CertificatePaths.issueLabel(certificate),
            programArguments: ["/bin/sh", CertificatePaths.legoScript(certificate.id), mode],
            keepAlive: false,
            runAtLoad: true
        )
        let log = spec.logPath
        let offset = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
        activity.add("Certificates", "Asking Let's Encrypt for \(certificate.domains.joined(separator: ", "))…")
        try await helper.installDaemon(spec)
        try await helper.startDaemon(spec.label)
        defer { Task { try? await helper.removeDaemon(spec.label) } }

        let deadline = Date().addingTimeInterval(300)
        var output = ""
        while Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            output = Self.read(log, from: offset)
            if output.contains("\(LegoScript.resultMarker) ok") { return }
            if output.contains("\(LegoScript.resultMarker) failed") { break }
        }
        let lines = output.split(separator: "\n").map(String.init)
        for line in lines { activity.add("lego", line) }
        let summary = lines.filter { !$0.hasPrefix(LegoScript.resultMarker) }.suffix(8).joined(separator: "\n")
        throw MacServError(output.isEmpty
            ? "Let's Encrypt didn't answer within 5 minutes. Check Activity and try again."
            : "Let's Encrypt couldn't issue the certificate. Each domain must point to this Mac in public DNS, and port 80 must reach this Mac from the internet.\n\n\(summary)")
    }

    nonisolated private static func read(_ path: String, from offset: Int) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }

    // MARK: - Other actions

    /// Adds a self-signed certificate to your login keychain as trusted, so this Mac's browsers
    /// accept it. macOS asks for your password.
    func trustOnThisMac(_ id: UUID) async throws {
        let result = try await ProcessRunner.run("/usr/bin/security", [
            "add-trusted-cert", "-r", "trustRoot", "-p", "ssl", CertificatePaths.certificate(id),
        ])
        guard result.exitCode == 0 else {
            throw MacServError("macOS didn't add the trust setting: \(result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        activity.add("Certificates", "This Mac now trusts \(certificate(id)?.displayName ?? "the certificate").")
    }

    /// Undoes `trustOnThisMac`: the trust setting, and the copy in your login keychain. Nothing
    /// to undo (it was never trusted) is fine.
    private func untrust(_ id: UUID) async {
        let path = CertificatePaths.certificate(id)
        guard let pem = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        _ = try? await ProcessRunner.run("/usr/bin/security", ["remove-trusted-cert", path], timeout: .seconds(120))
        let body = pem.components(separatedBy: "-----END CERTIFICATE-----").first?
            .components(separatedBy: "-----BEGIN CERTIFICATE-----").last?
            .filter { !$0.isWhitespace } ?? ""
        if let der = Data(base64Encoded: body), !der.isEmpty {
            let hash = Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
            _ = try? await ProcessRunner.run("/usr/bin/security", ["delete-certificate", "-Z", hash], timeout: .seconds(30))
        }
    }

    /// Stops this Mac trusting every certificate MacServ made (when MacServ removes itself).
    func untrustAll() async {
        for certificate in certificates where certificate.kind == .selfSigned { await untrust(certificate.id) }
    }

    func delete(_ id: UUID) async throws {
        guard let certificate = certificate(id) else { return }
        if let sites = usage()[id], !sites.isEmpty {
            throw MacServError("\(certificate.displayName) is used by \(sites.joined(separator: ", ")). Choose another certificate for them first.")
        }
        if certificate.kind == .letsEncrypt {
            try await helper.removeDaemon(CertificatePaths.renewLabel(certificate))
            try await helper.removeDaemon(CertificatePaths.issueLabel(certificate))
        }
        if certificate.kind == .selfSigned { await untrust(id) }
        try await helper.removeFile(CertificatePaths.folder(id))
        certificates.removeAll { $0.id == id }
        info[id] = nil
        try save()
        activity.add("Certificates", "Deleted \(certificate.displayName).")
    }

    func rename(_ id: UUID, to name: String) throws {
        try ManagedCertificate.validate(name: name)
        guard var certificate = certificate(id) else { return }
        certificate.name = name
        replace(certificate)
        try save()
    }

    // MARK: - Files

    private func replace(_ certificate: ManagedCertificate) {
        if let index = certificates.firstIndex(where: { $0.id == certificate.id }) { certificates[index] = certificate }
    }

    /// Private keys: root's, readable by Apache's group only (CertificatePaths.keyGroup).
    private func install(keyFrom path: String, to destination: String) async throws {
        try await ensureKeyGroup()
        try await helper.writeFile(destination, contents: try Data(contentsOf: URL(fileURLWithPath: path)), mode: 0o640,
                                   group: CertificatePaths.keyGroup)
    }

    /// The hidden account whose group may read private keys (Apache's).
    func ensureKeyGroup() async throws {
        if getgrnam(CertificatePaths.keyGroup) == nil { try await helper.createSiteAccount(CertificatePaths.keyGroup) }
    }

    private func install(certificateFrom path: String, to destination: String) async throws {
        try await helper.writeFile(destination, contents: try Data(contentsOf: URL(fileURLWithPath: path)), mode: 0o644)
    }

    /// A private temporary folder for OpenSSL's output, removed afterwards (with any key in it).
    private func withScratchFolder(_ body: (String) async throws -> Void) async throws {
        let scratch = "/tmp/macserv-cert-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        try await body(scratch)
    }
}
