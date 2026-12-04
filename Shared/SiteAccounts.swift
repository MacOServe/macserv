import Foundation

/// Hidden accounts that websites' PHP runs as, one per website, so a compromised website can't
/// read another's files. Shared between the app and the helper, which checks everything again.
enum SiteAccounts {
    /// Hidden group listing the website accounts MacServ made (the only ones it may change).
    static let managedGroup = "com.macserv.siteaccounts"
    /// Below 500, so macOS treats them as system accounts and hides them from the login window.
    static let idRange = 400...499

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

    /// Apache (_www) may read the website's files, to serve images, CSS and the like.
    static let webServerReadEntry = "user:_www allow list,search,read,readattr,readextattr,readsecurity,file_inherit,directory_inherit"

    /// You can still change the website's files in the Finder.
    static func adminEntry(_ user: String) -> String {
        "user:\(user) allow \(ShareAccess.readWritePermissions)"
    }
}
