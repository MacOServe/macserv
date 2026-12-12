#if !SYSTEM_SERVICES
import Foundation

/// A website's password: one user, and the bcrypt hash of their password (never the password itself).
struct SiteLogin: Codable, Equatable, Sendable {
    var user: String
    var hash: String

    /// Only a plain name and a bcrypt hash go into the Caddyfile.
    var isValid: Bool {
        !user.isEmpty && user.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            && hash.range(of: #"^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$"#, options: .regularExpression) != nil
    }
}

/// Writes Caddy's configuration for the websites. Pure, so it's tested.
enum CaddyfileRenderer {
    /// `temporaryDirectory` is where PHP may write its working files: the sandbox doesn't let it use /tmp.
    /// `localName` is this Mac's Bonjour name (like "studio.local"), which a shared HTTPS website's certificate also covers.
    static func render(sites: [WebSite], temporaryDirectory: String = "/tmp", localName: String = "", logins: [UUID: SiteLogin] = [:],
                        options: [UUID: SiteOptions] = [:], accessLogPath: (WebSite) -> String = { _ in "" }) -> String {
        // A website with HTTPS gets a certificate from Caddy's own authority (tls internal). Automatic HTTPS
        // stays on for that, minus its redirects (they'd want port 80) and minus installing the authority
        // in the keychain (the sandbox can't; the person trusts the exported certificate instead).
        let anyHTTPS = sites.contains { $0.isEnabled && $0.https }
        var text = "{\n\tadmin off\n"
        text += anyHTTPS ? "\tauto_https disable_redirects\n\tskip_install_trust\n" : "\tauto_https off\n"
        if sites.contains(where: { $0.isEnabled && !$0.phpVersion.isEmpty }) {
            let tmp = quoted(temporaryDirectory)
            text += "\tfrankenphp {\n"
            for setting in ["opcache.lockfile_path", "sys_temp_dir", "upload_tmp_dir", "session.save_path"] {
                text += "\t\tphp_ini \(setting) \(tmp)\n"
            }
            text += "\t}\n"
        }
        text += "}\n"
        for site in sites where site.isEnabled {
            // An address makes the website answer only there (127.0.0.1: this Mac only); empty is every address.
            // "This Mac only" is both loopback addresses: names ending in .localhost resolve to the IPv6 one.
            let bind = Self.isAddress(site.address) ? "\tbind \(site.address == "127.0.0.1" ? "127.0.0.1 ::1" : site.address)\n" : ""
            let tls = site.https ? "\ttls internal\n" : ""
            var body = site.isProxy ? "\t\(Self.proxy(site))\n" : "\troot * \(quoted(site.documentRoot))\n\t\(Self.serve(site))\n"
            // Redirects come first, so they apply before anything is served; a "not found" page is the answer to a missing file.
            var extras = ""
            for redirect in site.redirects {
                guard isRedirectPath(redirect.urlPath), isRedirectTarget(redirect.target) else { continue }
                extras += "\tredir \(quoted(redirect.urlPath)) \(quoted(redirect.target)) \(redirect.permanent ? "permanent" : "temporary")\n"
            }
            if !site.isProxy, isPagePath(site.notFoundPage) {
                let page = site.notFoundPage.hasPrefix("/") ? site.notFoundPage : "/" + site.notFoundPage
                extras += "\thandle_errors {\n\t\t@missing expression {err.status_code} == 404\n\t\trewrite @missing \(quoted(page))\n\t\tfile_server\n\t}\n"
            }
            extras += Self.optionLines(options[site.id] ?? SiteOptions(), logPath: accessLogPath(site))
            body = extras + body
            if let login = logins[site.id] {
                // A website that should have a password never goes out without one: a damaged entry serves nothing.
                body = login.isValid ? "\tbasic_auth {\n\t\t\(login.user) \(login.hash)\n\t}\n" + body
                    : "\trespond \"This website's password needs setting again.\" 503\n"
            }
            text += "\n\(Self.addresses(site, localName: localName)) {\n\(bind)\(tls)\(body)}\n"
        }
        return text
    }

    /// The address line. Plain HTTP answers on any name; HTTPS needs names for its certificate, so it
    /// lists localhost, 127.0.0.1 and (when shared on the network) this Mac's Bonjour name.
    static func addresses(_ site: WebSite, localName: String) -> String {
        // A host name is checked, so nothing else can be slipped into the line.
        let domain = isHostName(site.domainName) ? site.domainName : ""
        guard site.https else { return "http://\(domain):\(site.port)" }
        var names = ["localhost", "127.0.0.1"]
        if !domain.isEmpty { names.append(domain) }
        if site.address.isEmpty, isHostName(localName) { names.append(localName) }
        return names.map { "https://\($0):\(site.port)" }.joined(separator: ", ")
    }

    static func isHostName(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }

    /// A double-quoted Caddyfile word. Newlines would end the line, so they're not allowed through.
    static func quoted(_ value: String) -> String {
        let clean = value.filter { $0 != "\n" && $0 != "\r" }
        return "\"" + clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// What serves the folder: files as they are, or PHP too when the website runs PHP (a website's
    /// `phpVersion` is set for it; there is only one PHP, the one built into the web server).
    static func serve(_ site: WebSite) -> String {
        // php_server can't list folders (it sends a folder without an index to index.php), so a PHP website has no listing.
        if !site.phpVersion.isEmpty { return "php_server" }
        return "file_server" + (site.folderListing ? " browse" : "")
    }

    /// Forwards to another program on this Mac (or elsewhere). A target that isn't understood answers 503
    /// rather than putting whatever was typed into the file.
    static func proxy(_ site: WebSite) -> String {
        guard let target = normalizedTarget(site.proxyTarget) else { return "respond \"The address to forward to isn't valid.\" 503" }
        return "reverse_proxy \(target)"
    }

    /// "3000", "localhost:3000" or "http://localhost:3000" as a full address: http or https, a host, a port, nothing else.
    static func normalizedTarget(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.allSatisfy(\.isNumber), !value.isEmpty { value = "localhost:" + value }
        if !value.contains("://") { value = "http://" + value }
        guard let parts = URLComponents(string: value), let scheme = parts.scheme, ["http", "https"].contains(scheme),
              let host = parts.host, isHostName(host) || isAddress(host),
              parts.user == nil, parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { return nil }
        if let port = parts.port, !(1...65535).contains(port) { return nil }
        return "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
    }

    /// The lines for compression, CORS, caching and the access log.
    static func optionLines(_ options: SiteOptions, logPath: String) -> String {
        var text = ""
        if options.compress { text += "\tencode zstd gzip\n" }
        if options.cors {
            text += "\t@preflight method OPTIONS\n\trespond @preflight 204\n"
            text += "\theader Access-Control-Allow-Origin \"*\"\n"
            text += "\theader Access-Control-Allow-Methods \"GET, POST, PUT, PATCH, DELETE, OPTIONS\"\n"
            text += "\theader Access-Control-Allow-Headers \"*\"\n"
        }
        switch options.cache {
        case .normal: break
        case .never: text += "\theader Cache-Control \"no-store\"\n"
        case .day: text += "\theader Cache-Control \"public, max-age=86400\"\n"
        }
        if options.accessLog, !logPath.isEmpty {
            text += "\tlog {\n\t\toutput file \(quoted(logPath)) {\n\t\t\troll_size 5MiB\n\t\t\troll_keep 3\n\t\t}\n\t\tformat console\n\t}\n"
        }
        return text
    }

    /// A path on the website to send elsewhere: starts with a slash, plain characters only (a trailing * matches everything below).
    static func isRedirectPath(_ value: String) -> Bool {
        value.hasPrefix("/") && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._~/*%-".contains($0)) }
    }

    /// Where a redirect goes: another path on the website, or a web address.
    static func isRedirectTarget(_ value: String) -> Bool {
        guard value.hasPrefix("/") || value.hasPrefix("http://") || value.hasPrefix("https://") else { return false }
        return !value.hasPrefix("//") && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._~:/?#[]@!$&'()*+,;=%-".contains($0)) }
    }

    /// The "not found" page: a file in the website's folder, named plainly and not climbing out of it.
    static func isPagePath(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("..") && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._/-".contains($0)) }
    }

    /// A numeric address, so nothing else can be slipped into the line.
    static func isAddress(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" }
    }

    /// Two enabled websites can't share a port.
    static func duplicatePort(in sites: [WebSite]) -> Int? {
        var seen = Set<Int>()
        for site in sites where site.isEnabled {
            if !seen.insert(site.port).inserted { return site.port }
        }
        return nil
    }
}
#endif
