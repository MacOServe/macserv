#if !SYSTEM_SERVICES
import Foundation

/// Writes Caddy's configuration for the websites. Pure, so it's tested.
enum CaddyfileRenderer {
    /// `temporaryDirectory` is where PHP may write its working files: the sandbox doesn't let it use /tmp.
    static func render(sites: [WebSite], temporaryDirectory: String = "/tmp") -> String {
        var text = "{\n\tadmin off\n\tauto_https off\n"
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
            let root = quoted(site.documentRoot)
            // An address makes the website answer only there (127.0.0.1: this Mac only); empty is every address.
            let bind = Self.isAddress(site.address) ? "\tbind \(site.address)\n" : ""
            text += "\nhttp://\(site.domainName):\(site.port) {\n\(bind)\troot * \(root)\n\t\(Self.serve(site))\n}\n"
        }
        return text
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
