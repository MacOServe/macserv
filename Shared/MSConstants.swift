import Foundation

/// Names and locations shared by the app and the privileged helper.
enum MSConstants {
    static let appBundleIdentifier = "com.macserv.MacServ"
    static let helperBundleIdentifier = "com.macserv.helper"
    static let helperLabel = "com.macserv.helper"
    static let helperPlistName = "com.macserv.helper.plist"

    /// Every launchd job the helper manages has a label starting with this prefix.
    static let managedLabelPrefix = "com.macserv.service."

    static let launchDaemonsDirectory = "/Library/LaunchDaemons"
    static let logsDirectory = "/Library/Logs/MacServ"

    /// Root-owned configuration area: the only place the helper will write files on request.
    static let rootConfigDirectory = "/Library/Application Support/MacServ"

    /// Root-owned area for services whose tools can't handle spaces in paths (MariaDB's
    /// set-up script). The helper may write here too.
    static let rootDataDirectory = "/Library/MacServ"

    /// Programs MacServ downloads and checks itself (not from Homebrew), such as AdGuard Home,
    /// with their data. Root-owned, so a root service never runs a file another account could
    /// replace; the helper checks that before starting one.
    static var appsRootDirectory: String { rootDataDirectory + "/apps" }

    /// Bump whenever `MacServHelperProtocol` changes, so the app can spot a stale helper.
    static let helperProtocolVersion = 20
    /// Said wherever macOS refuses to let the helper delete an account. The app recognises it
    /// (`FullDiskAccess.isRefusal`) and offers buttons to open the setting and show the helper.
    static let fullDiskAccessAdvice = "macOS asks for Full Disk Access for MacServHelper (inside the MacServ app) to delete accounts: Settings › Helper in MacServ shows how. Then try again."


    /// macOS's own services that clash with ones MacServ runs, and that the helper may switch off.
    static let conflictingSystemServices: Set<String> = [
        "org.apache.httpd",  // built-in Apache
    ]
}

struct MacServError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
