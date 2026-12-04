import Foundation

/// Whether Apache (which serves files as the _www user) can change files in a web folder, and
/// giving it that access. WebDAV uploads, renames and deletes all need it.
enum WebFolderAccess {
    static let webUser = "_www"

    /// One access-control entry giving _www full use of the folder. It's inherited, so files and
    /// folders added later (by WebDAV or by you) get it too.
    static let aclEntry = "user:\(webUser) allow list,add_file,search,add_subdirectory,delete_child,read,write,append,execute,delete,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit"

    enum Status: Equatable {
        case writable, readOnly, missing
    }

    static func status(of path: String) async -> Status {
        let manager = FileManager.default
        var isFolder: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue,
              let attributes = try? manager.attributesOfItem(atPath: path) else { return .missing }
        let mode = (attributes[.posixPermissions] as? Int) ?? 0
        if attributes[.ownerAccountName] as? String == webUser, mode & 0o300 == 0o300 { return .writable }
        if attributes[.groupOwnerAccountName] as? String == webUser, mode & 0o030 == 0o030 { return .writable }
        if mode & 0o003 == 0o003 { return .writable }
        return await hasWritableACL(path) ? .writable : .readOnly
    }

    /// Looks for an allow entry for _www that lets it add files, in `ls -lde` output such as
    /// " 0: user:_www allow list,add_file,search,…".
    private static func hasWritableACL(_ path: String) async -> Bool {
        guard let result = try? await ProcessRunner.run("/bin/ls", ["-lde", path]), result.exitCode == 0 else { return false }
        return result.stdout.split(separator: "\n").contains { line in
            line.contains("user:\(webUser) ") && !line.contains(" deny ") && line.contains("add_file")
        }
    }

    /// Adds the entry to the folder and everything already in it. Runs as you, so it works on
    /// folders you own; the folder's ordinary permissions are left alone.
    static func grantWrite(to path: String) async throws {
        guard PathPolicy.isCleanAbsolutePath(path), path != "/" else {
            throw MacServError("“\(path)” isn't a folder MacServ can change.")
        }
        let result = try await ProcessRunner.run("/bin/chmod", ["-R", "+a", aclEntry, path])
        guard result.exitCode == 0 else {
            let detail = result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MacServError("""
                Couldn't give the web server access to “\(path)”. You can only change folders you own; \
                choose a folder in your own space (or /Users/Shared) instead.\n\(detail)
                """)
        }
    }
}
