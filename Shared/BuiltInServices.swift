import Foundation

/// macOS's own services that MacServ switches on and off (System Settings › General › Sharing).
/// The helper only ever touches these.
enum BuiltInService: String, Codable, CaseIterable, Sendable, Identifiable {
    case contentCaching, remoteLogin, screenSharing, printerSharing

    var id: String { rawValue }

    /// Services that are Apple launchd jobs (on = enabled and loaded).
    var launchdJob: (label: String, plist: String)? {
        switch self {
        case .remoteLogin: ("com.openssh.sshd", "/System/Library/LaunchDaemons/ssh.plist")
        case .screenSharing: ("com.apple.screensharing", "/System/Library/LaunchDaemons/com.apple.screensharing.plist")
        case .contentCaching, .printerSharing: nil
        }
    }

    var shortTitle: String {
        switch self {
        case .contentCaching: "Caching"
        case .remoteLogin: "SSH"
        case .screenSharing: "Screen Sharing"
        case .printerSharing: "Printers"
        }
    }

    var title: String {
        switch self {
        case .contentCaching: "Content Caching"
        case .remoteLogin: "Remote Login (SSH and SFTP)"
        case .screenSharing: "Screen Sharing"
        case .printerSharing: "Printer Sharing"
        }
    }
}

/// `AssetCacheManagerUtil -j status`.
struct ContentCacheStatus: Equatable, Sendable {
    var activated = false
    var active = false
    var used: Int64 = 0
    var free: Int64 = 0
    /// 0 means no limit.
    var limit: Int64 = 0
    var status = ""

    static func parse(_ data: Data) -> ContentCacheStatus? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else { return nil }
        func number(_ key: String) -> Int64 { (result[key] as? NSNumber)?.int64Value ?? 0 }
        return ContentCacheStatus(activated: (result["Activated"] as? Bool) ?? false, active: (result["Active"] as? Bool) ?? false,
                                  used: number("CacheUsed"), free: number("CacheFree"), limit: number("CacheLimit"),
                                  status: result["CacheStatus"] as? String ?? "")
    }
}

enum PrinterNames {
    /// CUPS queue names: letters, numbers, dashes, underscores and dots (not starting with a
    /// dash, which the tools would take for an option).
    static func validate(_ name: String) throws {
        guard name.range(of: #"^[A-Za-z0-9_.][A-Za-z0-9_.-]{0,126}$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(name)” isn't a printer name.")
        }
    }

    /// `lpstat -p` lines: "printer NAME is idle.  enabled since …".
    static func parse(lpstat: String) -> [String] {
        lpstat.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count >= 2, parts[0] == "printer" else { return nil }
            return String(parts[1])
        }
    }
}
