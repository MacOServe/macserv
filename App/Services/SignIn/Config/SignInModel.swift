#if SIGN_IN
import Foundation

/// Sign-in: Authelia checks who someone is (password, plus a one-time code or passkey where a
/// website asks for it), and a Caddy on this Mac asks Authelia about every request to a
/// protected website before passing it on. Apache keeps HTTPS and the websites themselves:
///
///     browser → Apache (HTTPS) → Caddy on 127.0.0.1 → Authelia: allowed? → the app
enum SignInPaths {
    static var directory: String { SignInFiles.directory }
    static var dataDirectory: String { SignInFiles.dataDirectory }
    static var config: String { directory + "/configuration.yml" }
    static var users: String { directory + "/users.yml" }
    static var caddyfile: String { directory + "/Caddyfile" }
    static var secretsDirectory: String { SignInFiles.secretsDirectory }
    static var database: String { dataDirectory + "/db.sqlite3" }
    static var caddyData: String { dataDirectory + "/caddy" }

    /// Authelia, built by MacServ (there's no Homebrew formula or macOS release), kept with
    /// Homebrew's other programs so launchd may run it.
    static func binary(homebrewPrefix: String) -> String { "\(homebrewPrefix)/var/macserv/signin/authelia" }

    /// Secret → the environment variable Authelia reads its file's path from.
    static let secrets: [(file: String, variable: String)] = [
        ("session", "AUTHELIA_SESSION_SECRET_FILE"),
        ("storage", "AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE"),
        ("reset", "AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE"),
    ]
    static func secret(_ name: String) -> String { secretsDirectory + "/" + name }

    /// The mail server's password, when Sign-in sends email and the server wants one. Written
    /// by MacServ when you type it, and never read back.
    static let emailPasswordFile = "smtp-password"
    static let emailPasswordVariable = "AUTHELIA_NOTIFIER_SMTP_PASSWORD_FILE"
}

/// The mail server Authelia sends its messages through (codes for setting up a one-time code
/// or passkey). Without one, messages go to a file that Sign-in › Codes shows.
struct SignInEmail: Codable, Equatable, Sendable {
    enum Security: String, Codable, CaseIterable, Sendable, Identifiable {
        /// STARTTLS, required (port 587, "submission").
        case startTLS
        /// TLS from the start (port 465, "submissions").
        case tls
        /// Neither: only for a mail server on this Mac or a network you trust.
        case none
        var id: Self { self }
        var title: String {
            switch self {
            case .startTLS: "STARTTLS (usually port 587)"
            case .tls: "TLS (usually port 465)"
            case .none: "None (a server on this network only)"
            }
        }
        var defaultPort: Int {
            switch self {
            case .startTLS: 587
            case .tls: 465
            case .none: 25
            }
        }
    }

    var host = ""
    var port = 587
    var security = Security.startTLS
    /// Empty if the server doesn't want a login.
    var username = ""
    /// The address messages come from, such as auth@example.com.
    var sender = ""
    var senderName = "Sign-in"

    /// Authelia's form, such as submission://smtp.example.com:587.
    var address: String {
        let scheme = switch security {
        case .startTLS: "submission"
        case .tls: "submissions"
        case .none: "smtp"
        }
        return "\(scheme)://\(host):\(port)"
    }

    var needsPassword: Bool { !username.isEmpty }

    func validate() throws {
        guard host.range(of: #"^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$"#, options: .regularExpression) != nil,
              host.count <= 253 else {
            throw MacServError("Enter the mail server's name, such as smtp.example.com.")
        }
        guard (1...65535).contains(port) else { throw MacServError("The mail server's port is a number from 1 to 65535.") }
        guard username.count <= 256, !username.contains(where: { $0.isNewline || $0.isASCII && $0.asciiValue! < 32 }) else {
            throw MacServError("The mail server's user name can't have line breaks.")
        }
        guard sender.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$"#, options: .regularExpression) != nil else {
            throw MacServError("Enter the address messages come from, such as auth@example.com.")
        }
        guard !senderName.isEmpty, senderName.count <= 64,
              !senderName.contains(where: { "<>\"\\,;:@".contains($0) || $0.isNewline }) else {
            throw MacServError("Use a sender name of up to 64 characters, without < > \" , ; : @.")
        }
    }

    /// Sends a test message with curl, with the password (typed again, as MacServ can't read
    /// the saved one) given on standard input, never as an argument.
    func sendTest(password: String, to recipient: String) async throws {
        let email = self
        try email.validate()
        guard recipient.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil else {
            throw MacServError("Enter the address to send the test to.")
        }
        if email.needsPassword { try SignInEmail.validate(password: password) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-mail-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let message = [
            "From: \(email.senderName) <\(email.sender)>", "To: <\(recipient)>", "Subject: Test from MacServ Sign-in",
            "Date: \(date.string(from: Date()))", "Message-ID: <\(UUID().uuidString)@\(email.sender.split(separator: "@").last ?? "localhost")>",
            "Content-Type: text/plain; charset=utf-8", "",
            "This is a test from MacServ. Sign-in can send email through \(email.host).", "",
        ].joined(separator: "\r\n")
        try Data(message.utf8).write(to: URL(fileURLWithPath: folder + "/message.txt"))

        let scheme = email.security == .tls ? "smtps" : "smtp"
        var arguments = ["--silent", "--show-error", "--max-time", "30", "--url", "\(scheme)://\(email.host):\(email.port)",
                         "--mail-from", email.sender, "--mail-rcpt", recipient, "--upload-file", folder + "/message.txt", "--config", "-"]
        if email.security == .startTLS { arguments.insert("--ssl-reqd", at: 0) }
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let config = email.needsPassword ? "user = \(quoted(email.username + ":" + password))\n" : ""
        let result = try await ProcessRunner.run("/usr/bin/curl", arguments, input: Data(config.utf8), timeout: .seconds(45))
        guard result.exitCode == 0 else {
            throw MacServError("The mail server didn't take the message: \(result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    static func validate(password: String) throws {
        guard !password.isEmpty, password.count <= 1024, !password.contains(where: \.isNewline) else {
            throw MacServError("Enter the mail server's password (without line breaks).")
        }
    }
}

enum SignInPorts {
    /// Authelia's own pages and API (this Mac only).
    static let authelia = 9091
    /// Caddy, which protected websites go through (this Mac only).
    static let gate = 9092
}

/// Someone who can sign in. Passwords are stored as bcrypt hashes (made with Apache's htpasswd).
struct SignInUser: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var name = ""
    var displayName = ""
    var email = ""
    var groups: [String] = []
    var passwordHash = ""
    var disabled = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SignInUser()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? d.displayName
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? d.email
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? d.groups
        passwordHash = try c.decodeIfPresent(String.self, forKey: .passwordHash) ?? d.passwordHash
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? d.disabled
    }

    private enum CodingKeys: String, CodingKey { case id, name, displayName, email, groups, passwordHash, disabled }

    static func validate(name: String) throws {
        guard name.range(of: #"^[a-z0-9][a-z0-9._-]{0,63}$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(name)” isn't a valid sign-in name. Use lower-case letters, numbers, dots, dashes and underscores.")
        }
    }

    static func validate(group: String) throws {
        guard group.range(of: #"^[a-z0-9][a-z0-9._-]{0,63}$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(group)” isn't a valid group name. Use lower-case letters, numbers, dots, dashes and underscores.")
        }
    }

    static func validate(email: String) throws {
        guard email.range(of: #"^[^@\s'"]+@[^@\s'"]+\.[^@\s'"]+$"#, options: .regularExpression) != nil, email.count <= 254 else {
            throw MacServError("“\(email)” isn't an email address.")
        }
    }

    func validate() throws {
        try Self.validate(name: name)
        guard !displayName.isEmpty, displayName.count <= 100, !displayName.contains(where: \.isNewline) else {
            throw MacServError("Give \(name) a display name of up to 100 characters.")
        }
        try Self.validate(email: email)
        for group in groups { try Self.validate(group: group) }
        guard passwordHash.range(of: #"^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$"#, options: .regularExpression) != nil else {
            throw MacServError("Set a password for \(name).")
        }
    }
}

/// What a protected website asks for.
struct SignInRule: Codable, Equatable, Sendable {
    /// Only these groups may use it; empty means anyone who can sign in.
    var groups: [String] = []
    /// A one-time code or passkey as well as the password.
    var twoFactor = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? []
        twoFactor = try c.decodeIfPresent(Bool.self, forKey: .twoFactor) ?? false
    }

    private enum CodingKeys: String, CodingKey { case groups, twoFactor }
}

struct SignInSettings: Codable, Equatable, Sendable {
    /// The sign-in page's address, such as auth.example.com. Protected websites must be in the
    /// same domain (example.com), because they share its sign-in cookie.
    var portalDomain = ""
    var portalWebsiteID: UUID?
    /// The sign-in page is a test address (in /etc/hosts, with a self-signed certificate).
    var portalIsTest = false
    var portalCertificateID: UUID?
    /// The Authelia version MacServ built, such as v4.39.28.
    var builtVersion = ""
    var users: [SignInUser] = []
    /// How long someone stays signed in without using a protected website, and at most.
    var inactivityMinutes = 60
    var sessionHours = 12
    /// Where Authelia's messages go: a mail server, or (nil) the messages file.
    var email: SignInEmail?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SignInSettings()
        portalDomain = try c.decodeIfPresent(String.self, forKey: .portalDomain) ?? d.portalDomain
        portalWebsiteID = try c.decodeIfPresent(UUID.self, forKey: .portalWebsiteID)
        portalIsTest = try c.decodeIfPresent(Bool.self, forKey: .portalIsTest) ?? d.portalIsTest
        portalCertificateID = try c.decodeIfPresent(UUID.self, forKey: .portalCertificateID)
        builtVersion = try c.decodeIfPresent(String.self, forKey: .builtVersion) ?? d.builtVersion
        users = try c.decodeIfPresent([SignInUser].self, forKey: .users) ?? d.users
        inactivityMinutes = try c.decodeIfPresent(Int.self, forKey: .inactivityMinutes) ?? d.inactivityMinutes
        sessionHours = try c.decodeIfPresent(Int.self, forKey: .sessionHours) ?? d.sessionHours
        email = try c.decodeIfPresent(SignInEmail.self, forKey: .email)
    }

    private enum CodingKeys: String, CodingKey {
        case portalDomain, portalWebsiteID, portalIsTest, portalCertificateID, builtVersion, users, inactivityMinutes, sessionHours, email
    }

    /// example.com for auth.example.com.
    /// Sign-in can't be configured until its sign-in page has an address.
    var isSetUp: Bool { !portalDomain.isEmpty }

    var cookieDomain: String {
        let labels = portalDomain.lowercased().split(separator: ".")
        return labels.count >= 3 ? labels.dropFirst().joined(separator: ".") : ""
    }

    /// True if a website's address can share the sign-in cookie.
    func covers(_ domain: String) -> Bool {
        let domain = domain.lowercased()
        return !cookieDomain.isEmpty && (domain == cookieDomain || domain.hasSuffix("." + cookieDomain))
    }

    static func validate(portal domain: String) throws {
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard domain.range(of: #"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$"#, options: .regularExpression) != nil,
              labels.count >= 3 else {
            throw MacServError("Use an address with at least three parts, such as auth.example.com: your protected websites go under example.com. Without a domain of your own, tick “Just on this Mac” and use \(LocalHostNames.suggestion(for: "auth")).")
        }
    }

    func validate() throws {
        if !portalDomain.isEmpty { try Self.validate(portal: portalDomain) }
        guard (5...1440).contains(inactivityMinutes) else { throw MacServError("Sign people out after 5 minutes to 24 hours of not using a website.") }
        guard (1...720).contains(sessionHours) else { throw MacServError("Sign-ins can last 1 hour to 30 days.") }
        guard inactivityMinutes <= sessionHours * 60 else { throw MacServError("The inactivity time can't be longer than the sign-in itself.") }
        try email?.validate()
        var names = Set<String>()
        for user in users {
            try user.validate()
            guard names.insert(user.name).inserted else { throw MacServError("There are two people called \(user.name).") }
        }
    }
}

/// A website that needs sign-in, as Authelia and Caddy see it.
struct ProtectedSite: Equatable, Sendable {
    let name: String
    let domains: [String]
    /// http://127.0.0.1:3001 (no path).
    let target: String
    let rule: SignInRule

    /// The websites that need sign-in. Only websites that pass requests to an app can be protected.
    static func from(_ sites: [WebSite]) -> [ProtectedSite] {
        sites.compactMap { site in
            guard site.isEnabled, site.isProxy, let rule = site.signIn, !site.domainName.isEmpty else { return nil }
            let target = site.proxyTarget.hasSuffix("/") ? String(site.proxyTarget.dropLast()) : site.proxyTarget
            return ProtectedSite(name: site.displayName, domains: ([site.domainName] + site.serverAliases).map { $0.lowercased() },
                                 target: target, rule: rule)
        }
    }

    /// Caddy forwards to an address with no path.
    static func validate(target: String) throws {
        guard target.range(of: #"^http://(127\.0\.0\.1|localhost|\[::1\]):[0-9]{1,5}/?$"#, options: .regularExpression) != nil else {
            throw MacServError("Sign-in can only protect a website that passes requests to an app on this Mac, such as http://127.0.0.1:3001.")
        }
    }
}

enum SignInRenderer {
    struct Layout: Sendable {
        var users = SignInPaths.users
        var database = SignInPaths.database
        var messages = SignInFiles.messages
        var caddyData = SignInPaths.caddyData
    }

    /// YAML single-quoted string.
    static func q(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    static func autheliaConfig(_ settings: SignInSettings, sites: [ProtectedSite], layout: Layout = Layout()) -> String {
        // Authelia uses the first rule that matches, so exact addresses come before wildcards:
        // otherwise one site's *.example.com alias would decide for admin.example.com too.
        var rules: [String] = []
        for wildcards in [false, true] {
            for site in sites {
                let domains = site.domains.filter { settings.covers($0) && $0.hasPrefix("*") == wildcards }
                guard !domains.isEmpty else { continue }
                rules.append("    # \(site.name.replacingOccurrences(of: "\n", with: " "))")
                rules.append("    - domain: [\(domains.map(q).joined(separator: ", "))]")
                rules.append("      policy: \(q(site.rule.twoFactor ? "two_factor" : "one_factor"))")
                if !site.rule.groups.isEmpty {
                    rules.append("      subject: [\(site.rule.groups.map { q("group:" + $0) }.joined(separator: ", "))]")
                }
            }
        }
        return """
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
            # Secrets come from files named in the environment (see MacServ's launchd job).
            theme: 'auto'
            server:
              address: 'tcp://127.0.0.1:\(SignInPorts.authelia)/'
            log:
              level: 'info'
            ntp:
              # A Mac keeps its own time; don't fail to start when offline.
              disable_startup_check: true
            totp:
              issuer: \(q(settings.cookieDomain))
            webauthn:
              display_name: \(q(settings.cookieDomain))
              enable_passkey_login: true
            authentication_backend:
              # People are managed in MacServ, which sets their passwords.
              password_reset:
                disable: true
              password_change:
                disable: true
              file:
                path: \(q(layout.users))
                watch: true
            access_control:
              default_policy: 'deny'
              rules:
            \(rules.isEmpty ? Self.denyEverything(settings) : rules.joined(separator: "\n"))
            session:
              inactivity: '\(settings.inactivityMinutes)m'
              expiration: '\(settings.sessionHours)h'
              cookies:
                - domain: \(q(settings.cookieDomain))
                  authelia_url: \(q("https://" + settings.portalDomain))
            storage:
              local:
                path: \(q(layout.database))
            \(notifier(settings, layout: layout))
            """
    }

    /// With no websites protected yet, Authelia won't take an empty list of rules with "deny"
    /// as the default, so one rule says the same thing: nothing under the domain is allowed.
    static func denyEverything(_ settings: SignInSettings) -> String {
        let domain = settings.cookieDomain.isEmpty ? "example.invalid" : settings.cookieDomain
        return """
                # No websites need sign-in yet.
                - domain: [\(q(domain)), \(q("*." + domain))]
                  policy: 'deny'
            """
    }

    /// Email through the mail server, or the messages file. Authelia doesn't check the mail
    /// server when it starts, so Sign-in still works while the server is unreachable.
    static func notifier(_ settings: SignInSettings, layout: Layout) -> String {
        guard let email = settings.email else {
            return """
                notifier:
                  filesystem:
                    filename: \(q(layout.messages))

                """
        }
        var lines = [
            "notifier:",
            "  disable_startup_check: true",
            "  smtp:",
            "    address: \(q(email.address))",
            "    sender: \(q("\(email.senderName) <\(email.sender)>"))",
            "    identifier: \(q(settings.portalDomain.isEmpty ? "localhost" : settings.portalDomain))",
        ]
        if !email.username.isEmpty {
            lines.append("    # The password comes from a file named in the environment.")
            lines.append("    username: \(q(email.username))")
        }
        if email.security == .none {
            lines += ["    disable_require_tls: true", "    disable_starttls: true"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func users(_ users: [SignInUser]) -> String {
        var lines = ["# Generated by MacServ. Don't edit this file: MacServ rewrites it whenever people change."]
        if users.isEmpty {
            lines.append("users: {}")
        } else {
            lines.append("users:")
            for user in users.sorted(by: { $0.name < $1.name }) {
                lines.append("  \(q(user.name)):")
                lines.append("    disabled: \(user.disabled)")
                lines.append("    displayname: \(q(user.displayName))")
                lines.append("    password: \(q(user.passwordHash))")
                lines.append("    email: \(q(user.email))")
                lines.append("    groups: [\(user.groups.map(q).joined(separator: ", "))]")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Caddy asks Authelia about every request (forward_auth), then passes allowed ones to the
    /// app with who signed in (Remote-User and friends, replacing any the browser sent).
    static func caddyfile(sites: [ProtectedSite], layout: Layout = Layout()) -> String {
        var text = """
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
            {
            \tadmin off
            \tauto_https off
            \tpersist_config off
            \tstorage file_system \(caddyQuote(layout.caddyData))
            \tservers {
            \t\t# Apache, which sets X-Forwarded-Proto and X-Forwarded-For.
            \t\ttrusted_proxies static 127.0.0.1/32 ::1/128
            \t}
            }

            """
        for site in sites {
            text += """

                # \(site.name.replacingOccurrences(of: "\n", with: " "))
                \(site.domains.map { "http://\($0):\(SignInPorts.gate)" }.joined(separator: ", ")) {
                \tbind 127.0.0.1
                \tforward_auth 127.0.0.1:\(SignInPorts.authelia) {
                \t\turi /api/authz/forward-auth
                \t\tcopy_headers Remote-User Remote-Groups Remote-Email Remote-Name
                \t}
                \treverse_proxy \(site.target)
                }

                """
        }
        return text
    }

    private static func caddyQuote(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "") + "\"" }
}

/// Building Authelia from its source: Go downloads the source through its module proxy and
/// checks it against Go's public checksum database; the web pages come from Authelia's release
/// and are checked against the release's checksums.sha256.
enum SignInBuild {
    static let module = "github.com/authelia/authelia/v4"
    static let versionPattern = #"^v4\.[0-9]{1,3}\.[0-9]{1,3}$"#

    static func validate(version: String) throws {
        guard version.range(of: versionPattern, options: .regularExpression) != nil else {
            throw MacServError("“\(version)” isn't an Authelia version MacServ can build.")
        }
    }

    static func webPagesName(_ version: String) -> String { "authelia-\(version)-public_html.tar.gz" }
    static func releaseURL(_ version: String, file: String) -> String { "https://github.com/authelia/authelia/releases/download/\(version)/\(file)" }

    /// Stamps the version, as Authelia's own build does.
    static func linkerFlags(_ version: String) -> String {
        let utils = module + "/internal/utils"
        return "-s -w -X '\(utils).BuildTag=\(version)' -X '\(utils).BuildState=tagged clean' -X '\(utils).BuildBranch=\(version)'"
    }

    /// The SHA-256 for a file in a checksums.sha256 ("<hash>  <file>" lines).
    static func checksum(for file: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "*")) == file,
               parts[0].range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
                return String(parts[0])
            }
        }
        return nil
    }
}
#endif
