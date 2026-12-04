import Foundation

/// Accounts and groups MacServ makes in the Mac's local directory. Shared between the app and
/// the helper, which checks everything again.
enum DirectorySpec {
    /// Sharing-only accounts: they can use File Sharing but can't log in to the Mac.
    static let sharingShell = "/usr/bin/false"
    static let sharingHome = "/var/empty"
    /// Hidden group whose members are the accounts MacServ made (and so may change or delete).
    static let managedUsersGroup = "com.macserv.users"
    /// Comment on groups MacServ made (and so may change or delete).
    static let managedGroupComment = "Managed by MacServ"
    /// IDs start here, like the accounts System Settings makes.
    static let firstID = 501

    static func validate(shortName: String) throws {
        guard shortName.range(of: #"^[a-z_][a-z0-9_.-]{0,30}$"#, options: .regularExpression) != nil,
              !shortName.hasPrefix("com.") else {
            throw MacServError("Use up to 31 lower-case letters, numbers, dots, dashes or underscores, starting with a letter.")
        }
        let reserved: Set = ["root", "daemon", "nobody", "admin", "staff", "wheel", "everyone", "guest", "macserv"]
        guard !reserved.contains(shortName) else { throw MacServError("“\(shortName)” is reserved by macOS.") }
    }

    static func validate(fullName: String) throws {
        guard (1...64).contains(fullName.count),
              !fullName.contains(where: { $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else {
            throw MacServError("Use a full name of 1 to 64 characters.")
        }
    }

    static func validate(password: String) throws {
        guard password.count >= 8 else { throw MacServError("Use a password of at least 8 characters.") }
        guard !password.contains(where: { $0.isNewline || $0 == "\0" }) else { throw MacServError("Passwords can't contain line breaks.") }
    }
}

struct NewAccountSpec: Codable, Equatable, Sendable {
    var shortName = ""
    var fullName = ""

    func validate() throws {
        try DirectorySpec.validate(shortName: shortName)
        try DirectorySpec.validate(fullName: fullName)
    }
}

/// A local user as the app shows it (from `dscl -plist . -readall /Users`).
struct LocalUser: Equatable, Sendable, Identifiable {
    let shortName: String
    let fullName: String
    let uid: Int
    let shell: String
    var id: String { shortName }
    var isSharingOnly: Bool { shell == DirectorySpec.sharingShell }
}

/// A local group (from `dscl -plist . -readall /Groups`).
struct LocalGroup: Equatable, Sendable, Identifiable {
    let name: String
    let fullName: String
    let gid: Int
    let members: [String]
    let isManaged: Bool
    var id: String { name }
}

enum DirectoryListing {
    /// Parses `dscl -plist . -readall /Users RecordName RealName UniqueID UserShell`, keeping
    /// people's accounts (ID 500 and up, not system accounts starting with "_").
    static func users(_ data: Data) -> [LocalUser] {
        records(data).compactMap { record in
            guard let name = first(record, "dsAttrTypeStandard:RecordName"), !name.hasPrefix("_"),
                  let uid = first(record, "dsAttrTypeStandard:UniqueID").flatMap(Int.init), uid >= 500 else { return nil }
            return LocalUser(shortName: name, fullName: first(record, "dsAttrTypeStandard:RealName") ?? name, uid: uid,
                             shell: first(record, "dsAttrTypeStandard:UserShell") ?? "")
        }
        .sorted { $0.shortName < $1.shortName }
    }

    /// Parses `dscl -plist . -readall /Groups RecordName RealName PrimaryGroupID GroupMembership Comment`.
    static func groups(_ data: Data) -> [LocalGroup] {
        records(data).compactMap { record in
            guard let name = first(record, "dsAttrTypeStandard:RecordName"),
                  let gid = first(record, "dsAttrTypeStandard:PrimaryGroupID").flatMap(Int.init) else { return nil }
            return LocalGroup(name: name, fullName: first(record, "dsAttrTypeStandard:RealName") ?? name, gid: gid,
                              members: record["dsAttrTypeStandard:GroupMembership"] ?? [],
                              isManaged: first(record, "dsAttrTypeStandard:Comment") == DirectorySpec.managedGroupComment)
        }
        .sorted { $0.name < $1.name }
    }

    private static func records(_ data: Data) -> [[String: [String]]] {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return [] }
        return list.map { record in record.compactMapValues { $0 as? [String] } }
    }

    private static func first(_ record: [String: [String]], _ key: String) -> String? {
        record[key]?.first
    }
}
