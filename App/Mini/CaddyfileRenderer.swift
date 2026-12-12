#if !SYSTEM_SERVICES
import Foundation

/// Writes Caddy's configuration for the websites. Pure, so it's tested.
enum CaddyfileRenderer {
    static func render(sites: [WebSite]) -> String {
        var text = "{\n\tadmin off\n\tauto_https off\n}\n"
        for site in sites where site.isEnabled {
            let root = quoted(site.documentRoot)
            // An address makes the website answer only there (127.0.0.1: this Mac only); empty is every address.
            let bind = Self.isAddress(site.address) ? "\tbind \(site.address)\n" : ""
            text += "\nhttp://\(site.domainName):\(site.port) {\n\(bind)\troot * \(root)\n\tfile_server\(site.folderListing ? " browse" : "")\n}\n"
        }
        return text
    }

    /// A double-quoted Caddyfile word. Newlines would end the line, so they're not allowed through.
    static func quoted(_ value: String) -> String {
        let clean = value.filter { $0 != "\n" && $0 != "\r" }
        return "\"" + clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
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
