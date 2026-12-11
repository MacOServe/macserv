import Foundation
import Testing

private let openssl = ["/opt/homebrew/opt/openssl@4/bin/openssl", "/opt/homebrew/opt/openssl@3/bin/openssl"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

@discardableResult
private func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, output)
}

private func scratchFolder() throws -> String {
    let path = "/tmp/macserv-test-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

struct CertificateModelTests {
    @Test func parsesOpenSSLOutput() {
        let info = CertificateInfo.parse("""
            subject=CN=www.example.com,O=Example
            issuer=CN=R12,O=Let's Encrypt,C=US
            notAfter=2027-03-02 10:00:00Z
            X509v3 Subject Alternative Name:\u{20}
                DNS:www.example.com, DNS:*.example.org, IP Address:192.0.2.1
            """)
        #expect(info.names == ["www.example.com", "*.example.org", "192.0.2.1"])
        #expect(!info.isSelfSigned)
        #expect(info.notAfter == CertificateInfo.parseDate("2027-03-02 10:00:00Z"))
        #expect(info.daysLeft(from: CertificateInfo.parseDate("2027-03-01 10:00:00Z")!) == 1)
        #expect(info.covers("WWW.example.com"))
        #expect(info.covers("shop.example.org"))
        #expect(!info.covers("example.org"))          // a wildcard covers one level only
        #expect(!info.covers("a.b.example.org"))
        #expect(!info.covers("example.com"))
    }

    @Test func fallsBackToTheCommonName() {
        let info = CertificateInfo.parse("subject=CN=old.example.com\nissuer=CN=old.example.com\n")
        #expect(info.names == ["old.example.com"])
        #expect(info.isSelfSigned)
    }

    @Test func validation() throws {
        try ManagedCertificate.validate(domains: ["example.com", "*.example.com"], allowWildcards: true)
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(domains: ["*.example.com"], allowWildcards: false) }
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(domains: [], allowWildcards: true) }
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(domains: ["a b.com"], allowWildcards: true) }
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(domains: ["x.com'; rm -rf /"], allowWildcards: true) }
        try ManagedCertificate.validate(email: "me@example.com")
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(email: "me@example.com' --server evil") }
        #expect(throws: MacServError.self) { try ManagedCertificate.validate(name: "a\"b") }
    }

    @Test func calendarSchedulesAreChecked() throws {
        var spec = DaemonSpec(label: "com.macserv.service.cert-1234abcd-renew", programArguments: ["/bin/sh", "/x"],
                              keepAlive: false, runAtLoad: false, calendarInterval: ["Hour": 3, "Minute": 17])
        try spec.validate()
        #expect((spec.propertyList()["StartCalendarInterval"] as? [String: Int]) == ["Hour": 3, "Minute": 17])
        spec.calendarInterval = ["Hour": 24]
        #expect(throws: MacServError.self) { try spec.validate() }
        spec.calendarInterval = ["Second": 1]
        #expect(throws: MacServError.self) { try spec.validate() }
    }
}

/// Runs the generated lego script against a stand-in lego that "issues" a certificate.
struct LegoScriptTests {
    private func setUp() throws -> (folder: String, script: String) {
        let folder = try scratchFolder()
        // The stand-in writes lego's files where lego 5 keeps them, with new contents each time
        // it's told to renew (or on first issue).
        let fakeLego = """
            #!/bin/sh
            echo "fake lego $*" >> "\(folder)/calls"
            case "$*" in *fail*) echo "urn:ietf:params:acme:error:connection"; exit 1 ;; esac
            mkdir -p "\(folder)/acme/certificates"
            if [ ! -f "\(folder)/acme/certificates/macserv.crt" ] || [ -f "\(folder)/due" ] || echo "$*" | grep -q renew-force; then
                /usr/bin/uuidgen > "\(folder)/acme/certificates/macserv.crt"
                echo key > "\(folder)/acme/certificates/macserv.key"
            fi
            """
        try Data(fakeLego.utf8).write(to: URL(fileURLWithPath: "\(folder)/lego"))
        try run("/bin/chmod", ["755", "\(folder)/lego"])
        var certificate = ManagedCertificate(name: "", kind: .letsEncrypt, domains: ["www.example.com", "example.com"], email: "me@example.com")
        certificate.useStagingServer = true
        let text = LegoScript.render(certificate, lego: "\(folder)/lego", apacheLabel: "com.macserv.service.test-not-loaded",
                                     account: nil, folder: folder, legoData: "\(folder)/acme", webroot: "\(folder)/webroot")
        try Data(text.utf8).write(to: URL(fileURLWithPath: "\(folder)/lego.sh"))
        return (folder, "\(folder)/lego.sh")
    }

    @Test func issuesRenewsAndReportsResults() throws {
        let (folder, script) = try setUp()
        defer { try? FileManager.default.removeItem(atPath: folder) }

        var result = try run("/bin/sh", [script, "issue"])
        #expect(result.status == 0)
        #expect(result.output.contains("MACSERV-RESULT ok"), "\(result.output)")
        let first = try String(contentsOfFile: "\(folder)/cert.pem", encoding: .utf8)
        let mode = try FileManager.default.attributesOfItem(atPath: "\(folder)/key.pem")[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let calls = try String(contentsOfFile: "\(folder)/calls", encoding: .utf8)
        #expect(calls.contains("--server letsencrypt-staging"))
        #expect(calls.contains("--domains www.example.com --domains example.com"))
        #expect(calls.contains("--http.webroot \(folder)/webroot"))
        #expect(calls.contains("--no-random-sleep"))

        // Not due: nothing changes.
        result = try run("/bin/sh", [script, "renew"])
        #expect(result.output.contains("Not due for renewal yet."))
        #expect(result.output.contains("MACSERV-RESULT ok"))
        #expect(try String(contentsOfFile: "\(folder)/cert.pem", encoding: .utf8) == first)

        // Due: the new certificate is installed.
        FileManager.default.createFile(atPath: "\(folder)/due", contents: nil)
        result = try run("/bin/sh", [script, "renew"])
        #expect(result.output.contains("Installed the new certificate."), "\(result.output)")
        #expect(try String(contentsOfFile: "\(folder)/cert.pem", encoding: .utf8) != first)
    }

    @Test func reportsFailure() throws {
        let (folder, script) = try setUp()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        // Make the stand-in fail by putting "fail" in its arguments through the email.
        let text = try String(contentsOfFile: script, encoding: .utf8).replacingOccurrences(of: "me@example.com", with: "fail@example.com")
        try Data(text.utf8).write(to: URL(fileURLWithPath: script))
        let result = try run("/bin/sh", [script, "issue"])
        #expect(result.status != 0)
        #expect(result.output.contains("MACSERV-RESULT failed"))
        #expect(!FileManager.default.fileExists(atPath: "\(folder)/cert.pem"))
    }
}

struct ApacheHTTPSTests {
    private let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")

    private func httpsSite(_ name: String = "www.example.com", redirect: Bool = false) -> WebSite {
        var site = WebSite()
        site.domainName = name
        site.documentRoot = "/Users/Shared/Sites/\(name)"
        site.https = true
        site.certificateID = UUID()
        site.redirectToHTTPS = redirect
        return site
    }

    @Test func validation() throws {
        var settings = ApacheSettings()
        var site = httpsSite()
        site.certificateID = nil
        settings.sites = [site]
        #expect(throws: MacServError.self) { try settings.validate() }

        site = httpsSite()
        site.httpsPort = 80
        settings.sites = [site]
        #expect(throws: MacServError.self) { try settings.validate() }

        // 8080 is plain HTTP in General, so it can't also be a site's HTTPS port.
        settings.listen = [.init(port: 80), .init(port: 8080)]
        site = httpsSite()
        site.httpsPort = 8080
        settings.sites = [site]
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.listen = [.init(port: 80)]
        settings.sites = [httpsSite()]
        try settings.validate()
        #expect(settings.effectiveModules.isSuperset(of: ["ssl", "socache_shmcb"]))
    }

    @Test func listensOnHTTPSPorts() {
        var settings = ApacheSettings()
        var other = httpsSite("b.example.com")
        other.httpsPort = 8443
        settings.sites = [httpsSite(), other]
        #expect(ApacheConfigRenderer.listenDirectives(settings) == ["80", "443 https", "8443 https"])
    }

    @Test func rendersHTTPSAndRedirect() {
        let site = httpsSite(redirect: true)
        let text = ApacheConfigRenderer.renderSite(site, paths: paths)
        #expect(text.contains("<VirtualHost *:80>"))
        #expect(text.contains("<VirtualHost *:443>"))
        #expect(text.contains("SSLEngine on"))
        #expect(text.contains(#"SSLCertificateFile "\#(CertificatePaths.certificate(site.certificateID!))""#))
        #expect(text.contains(#"RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/"#))
        #expect(text.contains("RewriteRule ^ https://%{SERVER_NAME}%{REQUEST_URI} [R=301,L]"))
        // The HTTP side only redirects; the content is on the HTTPS side, once.
        #expect(text.components(separatedBy: "DocumentRoot").count == 2)

        var other = httpsSite()
        other.httpsPort = 8443
        #expect(ApacheConfigRenderer.redirectLines(httpsPort: other.httpsPort).last == "RewriteRule ^ https://%{SERVER_NAME}:8443%{REQUEST_URI} [R=301,L]")
    }

    @Test func defaultHTTPSHostUsesTheFallbackCertificate() {
        var settings = ApacheSettings()
        settings.sites = [httpsSite()]
        #expect(ApacheConfigRenderer.needsFallbackCertificate(settings))
        let text = ApacheConfigRenderer.render(settings, paths: paths, moduleOrder: [])
        #expect(text.contains("Listen 443 https"))
        #expect(text.contains(#"SSLCertificateFile "\#(CertificatePaths.fallbackCertificate)""#))
        #expect(text.contains("SSLSessionCache shmcb:ssl_scache(512000)"))
        #expect(text.contains(#"Alias /.well-known/acme-challenge/ "\#(CertificatePaths.acmeChallengeDirectory)/""#))

        settings.defaultSite.https = true
        settings.defaultSite.certificateID = UUID()
        #expect(!ApacheConfigRenderer.needsFallbackCertificate(settings))
        #expect(ApacheConfigRenderer.render(settings, paths: paths, moduleOrder: []).contains(CertificatePaths.certificate(settings.defaultSite.certificateID!)))
    }

    @Test func realmsLetLetsEncryptThrough() {
        var site = httpsSite()
        site.realms = [WebSite.Realm()]
        let content = ApacheConfigRenderer.siteContent(site, paths: paths)
        let realm = content.firstIndex { $0.contains(#"<Location "/">"#) }
        let exemption = content.firstIndex { $0.contains(#"<Location "/.well-known/acme-challenge/">"#) }
        #expect(realm != nil && exemption != nil && realm! < exemption!)
    }

    /// HTTPS websites, the default website over HTTPS and redirects, checked by the real Apache
    /// with real certificates.
    @Test(.enabled(if: openssl != nil && FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/httpd/bin/httpd")))
    func installedApacheAcceptsHTTPS() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        for sub in ["www", "a", "certificates/fallback"] {
            try FileManager.default.createDirectory(atPath: "\(folder)/\(sub)", withIntermediateDirectories: true)
        }
        var testPaths = paths
        testPaths.configDirectory = folder
        testPaths.logsDirectory = folder

        var settings = ApacheSettings()
        settings.defaultSite.documentRoot = "\(folder)/www"
        var a = httpsSite("a.example.com", redirect: true)
        a.documentRoot = "\(folder)/a"
        a.realms = [WebSite.Realm()]
        var b = httpsSite("b.example.com")
        b.documentRoot = "\(folder)/a"
        b.httpsPort = 8443
        b.certificateID = a.certificateID
        settings.sites = [a, b]
        try settings.validate()

        // Real certificates where the config expects them (moved into the scratch folder).
        for (id, name) in [(a.certificateID!.uuidString, "a.example.com"), ("fallback", "localhost")] {
            let dir = "\(folder)/certificates/\(id)"
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let made = try run(openssl!, ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-noenc",
                                          "-keyout", "\(dir)/key.pem", "-out", "\(dir)/cert.pem", "-days", "30", "-subj", "/CN=\(name)"])
            #expect(made.status == 0, "\(made.output)")
        }
        func relocate(_ text: String) -> String {
            text.replacingOccurrences(of: CertificatePaths.directory, with: "\(folder)/certificates")
                .replacingOccurrences(of: CertificatePaths.acmeWebroot, with: "\(folder)/acme")
        }
        let order = ApacheModuleCatalog.loadOrder(fromConfig: (try? String(contentsOfFile: testPaths.originalConfig, encoding: .utf8)) ?? "")
        for defaultHTTPS in [false, true] {
            settings.defaultSite.https = defaultHTTPS
            settings.defaultSite.redirectToHTTPS = defaultHTTPS
            settings.defaultSite.certificateID = defaultHTTPS ? a.certificateID : nil
            try Data(relocate(ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: order, group: "_www")).utf8)
                .write(to: URL(fileURLWithPath: testPaths.mainConfig))
            try Data(relocate(ApacheConfigRenderer.renderDefaultSite(settings.defaultSite, paths: testPaths)).utf8)
                .write(to: URL(fileURLWithPath: testPaths.defaultSiteConfig))
            try FileManager.default.createDirectory(atPath: testPaths.sitesDirectory, withIntermediateDirectories: true)
            for (path, text) in ApacheConfigRenderer.siteFiles(settings, paths: testPaths) {
                try Data(relocate(text).utf8).write(to: URL(fileURLWithPath: path))
            }
            let checked = try run(testPaths.httpd, ["-t", "-f", testPaths.mainConfig])
            #expect(checked.status == 0, "default HTTPS \(defaultHTTPS): \(checked.output)")
        }
    }
}
