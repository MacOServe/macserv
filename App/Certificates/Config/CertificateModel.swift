import Foundation

/// A certificate MacServ looks after, for websites now and other services later.
struct ManagedCertificate: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        /// Made and signed by MacServ: fine for testing, but browsers warn unless it's trusted.
        case selfSigned
        /// A request (CSR) waiting for a certificate authority to sign it.
        case request
        /// Signed by a certificate authority, from a request MacServ made.
        case signed
        /// Brought in from elsewhere, with its private key.
        case imported
        /// Issued and renewed automatically by Let's Encrypt.
        case letsEncrypt

        var title: String {
            switch self {
            case .selfSigned: "Self-signed"
            case .request: "Waiting for signed certificate"
            case .signed: "Signed by a certificate authority"
            case .imported: "Imported"
            case .letsEncrypt: "Let's Encrypt"
            }
        }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.selfSigned
    var domains: [String] = []
    /// Let's Encrypt only.
    var email = ""
    var useStagingServer = false
    /// Let's Encrypt checks through this DNS provider (`DNSProvider.id`) instead of over HTTP.
    /// Needed for wildcard names.
    var dnsProvider: String?
    /// The provider's settings that aren't secret (a region, an endpoint); secrets are in files.
    var dnsSettings: [String: String]?

    /// Ready to use in a website (it has a certificate, not just a request or a pending issue).
    var isUsable: Bool { kind != .request }

    var shortID: String { String(id.uuidString.prefix(8)).lowercased() }

    var displayName: String { name.isEmpty ? (domains.first ?? "Certificate") : name }

    static func validate(domains: [String], allowWildcards: Bool) throws {
        guard !domains.isEmpty else { throw MacServError("Enter at least one domain name.") }
        guard domains.count <= 100 else { throw MacServError("A certificate can have at most 100 names.") }
        for domain in domains {
            let wildcard = domain.hasPrefix("*.")
            if wildcard, !allowWildcards {
                throw MacServError("Let's Encrypt can only issue “\(domain)” with a DNS check: choose your DNS provider under Check.")
            }
            guard WebSite.isHostName(wildcard ? String(domain.dropFirst(2)) : domain) else {
                throw MacServError("“\(domain)” isn't a valid domain name.")
            }
        }
    }

    static func validate(email: String) throws {
        guard email.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil else {
            throw MacServError("Enter a valid email address. Let's Encrypt uses it for account recovery.")
        }
    }

    static func validate(name: String) throws {
        guard name.count <= 64, !ApacheSettings.containsUnsafeCharacters(name), !name.contains("/") else {
            throw MacServError("Use a name of up to 64 characters, without quotes or slashes.")
        }
    }
}

/// Where certificate files live. Each certificate has its own root-owned folder; private keys
/// are readable by root only (Apache reads them before it switches to _www).
enum CertificatePaths {
    static var directory: String { MSConstants.rootConfigDirectory + "/certificates" }

    static func folder(_ id: UUID) -> String { "\(directory)/\(id.uuidString)" }
    static func certificate(_ id: UUID) -> String { folder(id) + "/cert.pem" }
    static func key(_ id: UUID) -> String { folder(id) + "/key.pem" }
    static func request(_ id: UUID) -> String { folder(id) + "/request.csr" }
    static func legoScript(_ id: UUID) -> String { folder(id) + "/lego.sh" }
    /// The hidden account lego runs as: it owns lego's data and the folder for Let's Encrypt's
    /// checks, and nothing else. (lego is Homebrew's, which your account can change, so it never
    /// runs as root.)
    static let legoAccount = SiteAccounts.name(for: UUID(uuidString: "1E6A0C3B-9D24-4B71-8F5E-2C7A9D3E6B10")!)
    /// The group that may read private keys: Apache's, which runs as _www with this group (since
    /// 1.1). Not _www itself, which websites' shared PHP runs as. A hidden account of MacServ's.
    static let keyGroup = SiteAccounts.name(for: UUID(uuidString: "3B9E2F71-6C4D-4A85-B0E7-91D2C5A8F346")!)
    static func legoData(_ id: UUID) -> String { folder(id) + "/acme" }
    /// The DNS provider's secrets, root's but readable by lego's account only.
    static func dnsFolder(_ id: UUID) -> String { folder(id) + "/dns" }

    /// MacServ's own self-signed certificate, used for HTTPS requests that match no website
    /// when the default website has no certificate of its own.
    static var fallbackFolder: String { directory + "/fallback" }
    static var fallbackCertificate: String { fallbackFolder + "/cert.pem" }
    static var fallbackKey: String { fallbackFolder + "/key.pem" }

    /// Let's Encrypt fetches http://<domain>/.well-known/acme-challenge/<token> from here.
    static var acmeWebroot: String { MSConstants.rootConfigDirectory + "/acme" }
    static var acmeChallengeDirectory: String { acmeWebroot + "/.well-known/acme-challenge" }

    static func issueLabel(_ certificate: ManagedCertificate) -> String {
        MSConstants.managedLabelPrefix + "cert-\(certificate.shortID)-issue"
    }

    static func renewLabel(_ certificate: ManagedCertificate) -> String {
        MSConstants.managedLabelPrefix + "cert-\(certificate.shortID)-renew"
    }
}

/// What a certificate file says about itself.
struct CertificateInfo: Equatable, Sendable {
    var subject = ""
    var issuer = ""
    var names: [String] = []
    var notAfter: Date?

    var isSelfSigned: Bool { !subject.isEmpty && subject == issuer }

    func daysLeft(from now: Date = Date()) -> Int? {
        notAfter.map { Int(($0.timeIntervalSince(now) / 86_400).rounded(.down)) }
    }

    /// Whether the certificate covers a host name, including through a wildcard.
    func covers(_ host: String) -> Bool {
        let host = host.lowercased()
        return names.contains { name in
            let name = name.lowercased()
            if name.hasPrefix("*.") {
                let suffix = name.dropFirst(1)  // ".example.com"
                return host.hasSuffix(suffix) && !host.dropLast(suffix.count).contains(".")
            }
            return name == host
        }
    }

    /// Parses `openssl x509 -noout -subject -issuer -enddate -ext subjectAltName -nameopt RFC2253 -dateopt iso_8601`.
    static func parse(_ text: String) -> CertificateInfo {
        var info = CertificateInfo()
        var inNames = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("subject=") {
                info.subject = String(line.dropFirst("subject=".count))
            } else if line.hasPrefix("issuer=") {
                info.issuer = String(line.dropFirst("issuer=".count))
            } else if line.hasPrefix("notAfter=") {
                info.notAfter = parseDate(String(line.dropFirst("notAfter=".count)))
            } else if line.hasPrefix("X509v3 Subject Alternative Name") {
                inNames = true
            } else if inNames {
                info.names = line.split(separator: ",").compactMap { entry in
                    let entry = entry.trimmingCharacters(in: .whitespaces)
                    if entry.hasPrefix("DNS:") { return String(entry.dropFirst(4)) }
                    if entry.hasPrefix("IP Address:") { return String(entry.dropFirst(11)) }
                    return nil
                }
                inNames = false
            }
        }
        if info.names.isEmpty, let cn = info.subject.split(separator: ",").first(where: { $0.hasPrefix("CN=") }) {
            info.names = [String(cn.dropFirst(3))]
        }
        return info
    }

    /// "2028-12-02 13:00:00Z"
    static func parseDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss'Z'"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}

/// The shell script launchd runs (as root) to get and renew a Let's Encrypt certificate with lego.
///
/// - `issue`: get the certificate now.
/// - `renew`: run daily; lego only renews when the certificate is due.
/// - `force`: renew now, whether due or not.
///
/// After a new certificate arrives, the script copies it to cert.pem and key.pem and gives Apache
/// a graceful restart. Its last line is always "MACSERV-RESULT ok" or "MACSERV-RESULT failed",
/// which the app watches for.
enum LegoScript {
    static let resultMarker = "MACSERV-RESULT"

    /// The script runs as root (it installs the certificate and tells Apache), but root only runs
    /// macOS's own tools: lego runs as `account`, and so does reading lego's files, so a lego that
    /// had been tampered with can't make root copy anything else. `account` nil runs everything
    /// directly, and `folder`, `legoData` and `webroot` are only overridden by tests.
    static func render(
        _ certificate: ManagedCertificate, lego: String, apacheLabel: String, account: String? = CertificatePaths.legoAccount,
        folder: String? = nil, legoData: String? = nil, webroot: String? = nil
    ) -> String {
        let folder = folder ?? CertificatePaths.folder(certificate.id)
        let legoData = legoData ?? CertificatePaths.legoData(certificate.id)
        let webroot = webroot ?? CertificatePaths.acmeWebroot
        let domains = certificate.domains.map { "--domains \(quote($0))" }.joined(separator: " ")
        // How Let's Encrypt checks: a file on the website, or a TXT record through the DNS provider.
        let check: String
        var environment = ""
        if let provider = DNSProvider.named(certificate.dnsProvider) {
            check = "--dns \(quote(provider.id))"
            environment = provider.environment(settings: certificate.dnsSettings ?? [:], folder: folder + "/dns").map { " " + quote($0) }.joined()
        } else {
            check = "--http --http.webroot \(quote(webroot))"
        }
        let server = certificate.useStagingServer ? "letsencrypt-staging" : "letsencrypt"
        return """
            #!/bin/sh
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever the certificate changes.
            DIR=\(quote(folder))
            ACME=\(quote(legoData))
            ACCOUNT=\(quote(account ?? ""))
            umask 077

            # Runs a command as lego's account (sudo also clears the environment).
            as_account() {
                if [ -n "$ACCOUNT" ]; then /usr/bin/sudo -u "$ACCOUNT" "$@"; else "$@"; fi
            }

            # lego's data folder belongs to its account. One made by root (before MacServ ran lego as
            # its own account) is handed over once, while only root has written to it.
            prepare() {
                [ -n "$ACCOUNT" ] || return 0
                [ -d "$ACME" ] || /bin/mkdir -m 700 "$ACME" || return 1
                [ -L "$ACME" ] && { echo "$ACME is a symbolic link."; return 1; }
                if [ "$(/usr/bin/stat -f %Su "$ACME")" != "$ACCOUNT" ]; then
                    /usr/sbin/chown -R "$ACCOUNT" "$ACME" || return 1
                fi
            }

            run_lego() {
                prepare || return 1
                as_account /usr/bin/env LEGO_LOG_FORMAT=text\(environment) \(quote(lego)) run --accept-tos --email \(quote(certificate.email)) --server \(server) \\
                    --path "$ACME" --cert.name macserv --key-type EC256 \\
                    \(check) \\
                    \(domains) "$@"
            }

            # lego's own files, wherever its version keeps them.
            lego_file() {
                as_account /usr/bin/find "$ACME" -type f -name "$1" 2>/dev/null | /usr/bin/head -n 1
            }

            install_certificate() {
                crt=$(lego_file macserv.crt)
                key=$(lego_file macserv.key)
                if [ -z "$crt" ] || [ -z "$key" ]; then
                    echo "lego finished, but its certificate files weren't found in $ACME."
                    return 1
                fi
                # Read as lego's account, written by root: new files, then renamed into place.
                # Readable by Apache's group only (root's alone if that group is missing).
                as_account /bin/cat "$key" > "$DIR/key.pem.new" || return 1
                { /usr/bin/chgrp \(quote(CertificatePaths.keyGroup)) "$DIR/key.pem.new" && /bin/chmod 640 "$DIR/key.pem.new"; } || /bin/chmod 600 "$DIR/key.pem.new" || return 1
                as_account /bin/cat "$crt" > "$DIR/cert.pem.new" && /bin/chmod 644 "$DIR/cert.pem.new" || return 1
                /bin/mv -f "$DIR/key.pem.new" "$DIR/key.pem" && /bin/mv -f "$DIR/cert.pem.new" "$DIR/cert.pem" || return 1
                echo "Installed the new certificate."
                /bin/launchctl kill SIGUSR1 system/\(apacheLabel) 2>/dev/null
                return 0
            }

            fingerprint() {
                f=$(lego_file macserv.crt)
                [ -n "$f" ] && as_account /sbin/md5 -q "$f"
            }

            finish() {
                if [ "$1" = 0 ]; then echo "\(resultMarker) ok"; else echo "\(resultMarker) failed"; fi
                exit "$1"
            }

            echo "$(/bin/date): $1"
            case "$1" in
                issue)
                    run_lego --no-random-sleep && install_certificate
                    finish $? ;;
                force)
                    run_lego --no-random-sleep --renew-force && install_certificate
                    finish $? ;;
                renew)
                    before=$(fingerprint)
                    run_lego || finish 1
                    if [ "$(fingerprint)" != "$before" ]; then install_certificate; finish $?; fi
                    echo "Not due for renewal yet."
                    finish 0 ;;
                *)
                    echo "Usage: $0 issue|renew|force"
                    finish 2 ;;
            esac

            """
    }

    /// Single-quotes for sh. Values are validated (domains, email, fixed paths), but quote anyway.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
