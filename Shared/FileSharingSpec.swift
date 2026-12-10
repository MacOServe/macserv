import Foundation

/// A shared folder, as MacServ asks the helper to set it up with macOS's `sharing` tool.
/// Shared between the app and the helper, which validates it again before acting.
struct ShareSpec: Codable, Equatable, Sendable {
    /// The share's current name when editing (nil for a new share).
    var originalName: String?
    var name = ""
    var path = ""
    var readOnly = false
    var guestAccess = false
    /// SMB 3 encryption required.
    var encrypted = false
    /// Advertised as a Time Machine backup destination (a marker file in the folder).
    var timeMachine = false

    /// Folders that may be shared: home folders, other disks, and /Users/Shared.
    static let allowedRoots = ["/Users/", "/Volumes/"]

    static let timeMachineMarker = ".com.apple.timemachine.supported"

    static func validate(name: String) throws {
        guard (1...80).contains(name.count),
              name == name.trimmingCharacters(in: .whitespaces), !name.hasPrefix("-"),
              !name.contains(where: { "/\\:*?\"<>|".contains($0) || $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else {
            throw MacServError("Use a share name of up to 80 characters, not starting with -, without / \\ : * ? \" < > |.")
        }
    }

    static func validate(path: String) throws {
        guard PathPolicy.isCleanAbsolutePath(path), allowedRoots.contains(where: { path.hasPrefix($0) }),
              !path.contains(where: { $0.isNewline }) else {
            throw MacServError("Share a folder inside /Users or on another disk (/Volumes).")
        }
    }

    func validate() throws {
        try Self.validate(name: name)
        if let originalName { try Self.validate(name: originalName) }
        try Self.validate(path: path)
    }

    /// `sharing -a` for a new share.
    func addArguments() -> [String] {
        ["-a", path, "-S", name, "-n", name, "-s", "001", "-g", guestAccess ? "001" : "000",
         "-R", readOnly ? "1" : "0", "-E", encrypted ? "1" : "0"]
    }

    /// `sharing -e` for an existing share whose name and folder stay the same.
    func editArguments() -> [String] {
        ["-e", name, "-s", "001", "-g", guestAccess ? "001" : "000", "-R", readOnly ? "1" : "0", "-E", encrypted ? "1" : "0"]
    }
}

/// macOS's SMB server settings (/Library/Preferences/SystemConfiguration/com.apple.smb.server).
struct SMBServerSettings: Codable, Equatable, Sendable {
    /// The name Windows computers see (up to 15 characters).
    var netBIOSName = ""
    var workgroup = "WORKGROUP"
    var serverDescription = ""

    func validate() throws {
        guard netBIOSName.range(of: #"^[A-Za-z0-9-]{1,15}$"#, options: .regularExpression) != nil else {
            throw MacServError("The computer name for Windows must be 1 to 15 letters, numbers or dashes.")
        }
        guard workgroup.range(of: #"^[A-Za-z0-9_.-]{1,15}$"#, options: .regularExpression) != nil else {
            throw MacServError("The workgroup must be 1 to 15 letters, numbers, dots, dashes or underscores.")
        }
        guard serverDescription.count <= 64,
              !serverDescription.contains(where: { $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else {
            throw MacServError("Use a description of up to 64 characters.")
        }
    }
}

/// Who a share's folder grants access to, as an ACL entry MacServ manages.
struct ShareAccess: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case user, group }
    enum Level: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, readOnly, readWrite
        var id: Self { self }
        var title: String {
            switch self {
            case .none: "No access"
            case .readOnly: "Read only"
            case .readWrite: "Read & write"
            }
        }
    }

    var kind: Kind
    var name: String
    var level: Level

    var id: String { "\(kind.rawValue):\(name)" }
    var principal: String { "\(kind.rawValue):\(name)" }

    /// The two entries MacServ writes, inherited by everything added to the folder later.
    /// Removing exactly these texts never touches ACL entries MacServ didn't make.
    static let readWritePermissions = "list,add_file,search,add_subdirectory,delete_child,read,write,append,execute,delete,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit"
    static let readOnlyPermissions = "list,search,read,execute,readattr,readextattr,readsecurity,file_inherit,directory_inherit"

    func entry(for level: Level) -> String? {
        switch level {
        case .none: nil
        case .readOnly: "\(principal) allow \(Self.readOnlyPermissions)"
        case .readWrite: "\(principal) allow \(Self.readWritePermissions)"
        }
    }

    func validate() throws {
        guard name.range(of: #"^[A-Za-z0-9_.-]{1,64}$"#, options: .regularExpression) != nil,
              !(kind == .user && name == "root"), !(kind == .group && name == "wheel") else {
            throw MacServError("“\(name)” isn't a user or group MacServ can give access to.")
        }
    }

    /// Reads allow entries from `ls -lde` output ("0: group:staff allow list,add_file,…").
    /// Entries that can add files count as read & write; ones that can only list, as read only.
    static func parse(lsOutput: String) -> [ShareAccess] {
        var result: [ShareAccess] = []
        for line in lsOutput.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard let colon = text.firstIndex(of: ":"), text[..<colon].allSatisfy(\.isNumber) else { continue }
            let entry = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let parts = entry.split(separator: " ")
            guard parts.count >= 3, parts.contains("allow"), let permissions = parts.last else { continue }
            let principal = parts[0].split(separator: ":", maxSplits: 1)
            guard principal.count == 2, let kind = Kind(rawValue: String(principal[0])) else { continue }
            let level: Level = permissions.contains("add_file") ? .readWrite : (permissions.contains("list") ? .readOnly : .none)
            guard level != .none, !result.contains(where: { $0.kind == kind && $0.name == principal[1] }) else { continue }
            result.append(ShareAccess(kind: kind, name: String(principal[1]), level: level))
        }
        return result
    }
}

/// One share as macOS lists it (`sharing -l -f json`).
struct ShareInfo: Equatable, Sendable, Identifiable {
    let name: String
    let path: String
    let readOnly: Bool
    let guestAccess: Bool
    let encrypted: Bool
    var id: String { name }

    static func parseList(_ data: Data) -> [ShareInfo] {
        guard let shares = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [] }
        return shares.compactMap { name, info in
            guard (info["smb_shared"] as? NSNumber)?.boolValue != false, let path = info["path"] as? String else { return nil }
            return ShareInfo(name: info["smb_name"] as? String ?? name, path: path,
                             readOnly: (info["smb_read_only"] as? NSNumber)?.boolValue ?? false,
                             guestAccess: (info["smb_guest_access"] as? NSNumber)?.boolValue ?? false,
                             encrypted: (info["smb_sealed"] as? NSNumber)?.boolValue ?? false)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
