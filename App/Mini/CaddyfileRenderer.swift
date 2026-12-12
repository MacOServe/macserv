#if !SYSTEM_SERVICES
import Foundation

/// Writes Caddy's configuration for the websites. Pure, so it's tested.
enum CaddyfileRenderer {
    static func render(sites: [WebSite]) -> String {
        var text = "{\n\tadmin off\n\tauto_https off\n}\n"
        for site in sites where site.isEnabled {
            let root = quoted(site.documentRoot)
            text += "\nhttp://\(site.domainName):\(site.port) {\n\troot * \(root)\n\tfile_server\(site.folderListing ? " browse" : "")\n}\n"
        }
        return text
    }

    /// A double-quoted Caddyfile word. Newlines would end the line, so they're not allowed through.
    static func quoted(_ value: String) -> String {
        let clean = value.filter { $0 != "\n" && $0 != "\r" }
        return "\"" + clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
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
