import Foundation

/// Hidden accounts that websites' PHP runs as, one per website, so a compromised website can't
/// read another's files. Shared between the app and the helper, which checks everything again.
enum SiteAccounts {
    /// Hidden group listing the website accounts MacServ made (the only ones it may change).
    static let managedGroup = "com.macserv.siteaccounts"
    /// Below 500, so macOS treats them as system accounts and hides them from the login window.
    static let idRange = 400...499

    /// The group Apache's workers run with (as user _www), and the only one besides each website's
    /// own account that may use the website's PHP socket. The shared PHP runs as _www too, but
    /// without this group, so PHP on one website can't run code as another website's account.
    static let apacheGroup = name(for: UUID(uuidString: "3B9E2F71-6C4D-4A85-B0E7-91D2C5A8F346")!)

    /// "_ms" and the first 8 hex digits of the website's ID, e.g. "_ms1a2b3c4d".
    static func name(for siteID: UUID) -> String {
        "_ms" + String(siteID.uuidString.lowercased().filter(\.isHexDigit).prefix(8))
    }

    static func validate(name: String) throws {
        guard name.range(of: "^_ms[0-9a-f]{8}$", options: .regularExpression) != nil else {
            throw MacServError("“\(name)” isn't a MacServ website account.")
        }
    }

    /// Where a website account may own a folder.
    static let allowedFolderRoots = ["/Users/", "/Volumes/", "/opt/homebrew/var/www/", "/usr/local/var/www/"]

    static func validate(folder: String) throws {
        guard PathPolicy.isCleanAbsolutePath(folder), allowedFolderRoots.contains(where: { folder.hasPrefix($0) }),
              !folder.contains(where: \.isNewline), !["/Users/Shared"].contains(folder) else {
            throw MacServError("A website with its own PHP account needs its own folder inside /Users (for example /Users/Shared/Sites/example), on another disk, or in Homebrew's var/www.")
        }
        // Not someone's whole home folder.
        let parts = folder.split(separator: "/")
        guard !(parts.count == 2 && parts[0] == "Users") else {
            throw MacServError("Choose a folder for the website itself, not a whole home folder.")
        }
    }

    /// Apache may read the website's files, to serve images, CSS and the like: its group, not
    /// the user _www, which the shared PHP runs as too.
    static let webServerReadEntry = "group:\(apacheGroup) allow \(webServerReadPermissions)"
    /// The entry MacServ gave before 1.0 beta 3, taken away when a folder is handed over again.
    static let legacyWebServerReadEntry = "user:_www allow \(webServerReadPermissions)"
    private static let webServerReadPermissions = "list,search,read,readattr,readextattr,readsecurity,file_inherit,directory_inherit"

    /// You can still change the website's files in the Finder.
    static func adminEntry(_ user: String) -> String {
        "user:\(user) allow \(ShareAccess.readWritePermissions)"
    }
}
