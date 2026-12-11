import Darwin
import Foundation

// <membership.h> isn't exposed to Swift through the Darwin module.
@_silgen_name("mbr_user_name_to_uuid")
private func membershipUserUUID(_ name: UnsafePointer<CChar>, _ uu: UnsafeMutablePointer<UInt8>) -> Int32
@_silgen_name("mbr_group_name_to_uuid")
private func membershipGroupUUID(_ name: UnsafePointer<CChar>, _ uu: UnsafeMutablePointer<UInt8>) -> Int32

/// File operations for the helper that can't be redirected by links, even inside folders another
/// account can change while the operation runs. Everything goes through open folder descriptors,
/// opened one path component at a time with O_NOFOLLOW, and acts on what was opened rather than
/// looking the path up again.
enum SafeFiles {
    /// Opens a folder, walking from / one component at a time without following links.
    /// With `create`, missing folders are made (mode 0755; owned by whoever runs this).
    static func openDirectory(_ path: String, create: Bool = false) throws -> Int32 {
        guard PathPolicy.isCleanAbsolutePath(path) || path == "/" else { throw MacServError("“\(path)” isn't a clean absolute path.") }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw error("open /") }
        for component in path.split(separator: "/").map(String.init) {
            var next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, create {
                if mkdirat(fd, component, 0o755) != 0, errno != EEXIST { let e = error("make \(component) in \(path)"); close(fd); throw e }
                next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                // A folder the helper makes belongs to root:wheel, not to the group of the folder above.
                if next >= 0, geteuid() == 0 { _ = fchown(next, 0, 0) }
            }
            close(fd)
            guard next >= 0 else {
                if errno == ELOOP || errno == ENOTDIR { throw MacServError("“\(path)” goes through a symbolic link or something that isn't a folder.") }
                throw error("open \(path)")
            }
            fd = next
        }
        return fd
    }

    /// Makes a folder (or takes over an existing one) and sets its owner, group and mode on the
    /// open folder. Missing parents are made.
    static func makeDirectory(_ path: String, mode: mode_t, owner: uid_t, group: gid_t) throws {
        let parent = try openDirectory((path as NSString).deletingLastPathComponent, create: true)
        defer { close(parent) }
        let name = (path as NSString).lastPathComponent
        if mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw error("make \(path)") }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP || errno == ENOTDIR { throw MacServError("“\(path)” exists and isn't a folder.") }
            throw error("open \(path)")
        }
        defer { close(fd) }
        guard fchown(fd, owner, group) == 0, fchmod(fd, mode) == 0 else { throw error("set the owner of \(path)") }
    }

    /// Throws unless the folder holding `path` belongs to root and only root can change it, so
    /// no other account can swap what's at `path` while the helper works on it.
    static func checkParentIsRootOnly(_ path: String) throws {
        close(try openRootOnlyParent(path))
    }

    /// Opens the folder holding `path` (making missing folders with `create`), and throws unless
    /// it belongs to root and only root can change it.
    static func openRootOnlyParent(_ path: String, create: Bool = false) throws -> Int32 {
        let parent = try openDirectory((path as NSString).deletingLastPathComponent, create: create)
        var info = stat()
        guard fstat(parent, &info) == 0 else { let e = error("look at the folder of \(path)"); close(parent); throw e }
        guard info.st_uid == 0, info.st_mode & 0o022 == 0, !aclLetsOthersWrite(parent) else {
            close(parent)
            throw MacServError("“\((path as NSString).deletingLastPathComponent)” can be changed by an account other than root, so the helper won't work in it.")
        }
        return parent
    }

    /// Writes a file in a root-only folder: a temporary file that's private from the start gets
    /// its owner and mode before anything is in it, then is renamed into place, so a secret is
    /// never readable by others, even for a moment. Missing folders are made with `create`.
    static func writeFile(_ data: Data, to path: String, mode: mode_t, owner: uid_t = 0, group: gid_t = 0, create: Bool = false) throws {
        let parent = try openRootOnlyParent(path, create: create)
        defer { close(parent) }
        let name = (path as NSString).lastPathComponent
        let temporary = ".macserv-\(UUID().uuidString)"
        let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw error("write \(path)") }
        var renamed = false
        defer { if !renamed { unlinkat(parent, temporary, 0) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchown(fd, owner, group) == 0, fchmod(fd, mode) == 0 else { throw error("set the permissions on \(path)") }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard renameat(parent, temporary, parent, name) == 0 else { throw error("write \(path)") }
        renamed = true
    }

    /// Deletes a file or a folder and everything in it, never following links (a link is
    /// deleted itself). Nothing there is no error.
    static func removeTree(_ path: String) throws {
        let parent = try openDirectory((path as NSString).deletingLastPathComponent)
        defer { close(parent) }
        try remove((path as NSString).lastPathComponent, in: parent, label: path)
    }

    private static func remove(_ name: String, in parent: Int32, label: String) throws {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw error("look at \(label)")
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                defer { close(fd) }
                for child in try entries(of: fd) { try remove(child, in: fd, label: label + "/" + child) }
                if unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT { return }
                throw error("delete \(label)")
            }
            // Swapped for something else since it was looked at: delete that thing itself.
        }
        if unlinkat(parent, name, 0) != 0, errno != ENOENT { throw error("delete \(label)") }
    }

    /// The names in an open folder (not . or ..).
    static func entries(of directory: Int32) throws -> [String] {
        let copy = dup(directory)
        guard copy >= 0, let listing = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw error("list a folder") }
        defer { closedir(listing) }
        rewinddir(listing)
        var names: [String] = []
        while let entry = readdir(listing) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }

    /// True if the folder's access entries let anyone add, remove or rename things in it, or
    /// change its owner or permissions (mode bits aside, which are checked separately).
    static func aclLetsOthersWrite(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        return aclLetsOthersWrite(acl)
    }

    static func aclLetsOthersWrite(_ acl: acl_t) -> Bool {
        let writing = [ACL_ADD_FILE, ACL_ADD_SUBDIRECTORY, ACL_DELETE_CHILD, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER, ACL_WRITE_DATA]
        var entry: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, which, &entry) == 0, let current = entry {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(current, &tag) == 0, tag == ACL_EXTENDED_ALLOW else { continue }
            var permissions: acl_permset_t?
            acl_get_permset(current, &permissions)
            if writing.contains(where: { acl_get_perm_np(permissions, $0) == 1 }) { return true }
        }
        return false
    }

    static func error(_ what: String) -> MacServError {
        MacServError("Couldn't \(what): \(String(cString: strerror(errno)))")
    }
}

/// One access-control entry, in chmod's form: "user:_www allow read,list,…,file_inherit".
struct AccessEntry: Equatable, Sendable {
    enum Kind: String, Sendable { case user, group }

    let kind: Kind
    let name: String
    let permissions: [acl_perm_t]
    let flags: [acl_flag_t]

    private static let permissionNames: [String: acl_perm_t] = [
        "read": ACL_READ_DATA, "list": ACL_LIST_DIRECTORY, "write": ACL_WRITE_DATA, "add_file": ACL_ADD_FILE,
        "execute": ACL_EXECUTE, "search": ACL_SEARCH, "delete": ACL_DELETE, "append": ACL_APPEND_DATA,
        "add_subdirectory": ACL_ADD_SUBDIRECTORY, "delete_child": ACL_DELETE_CHILD,
        "readattr": ACL_READ_ATTRIBUTES, "writeattr": ACL_WRITE_ATTRIBUTES,
        "readextattr": ACL_READ_EXTATTRIBUTES, "writeextattr": ACL_WRITE_EXTATTRIBUTES,
        "readsecurity": ACL_READ_SECURITY, "writesecurity": ACL_WRITE_SECURITY, "chown": ACL_CHANGE_OWNER,
    ]
    private static let flagNames: [String: acl_flag_t] = [
        "file_inherit": ACL_ENTRY_FILE_INHERIT, "directory_inherit": ACL_ENTRY_DIRECTORY_INHERIT,
        "limit_inherit": ACL_ENTRY_LIMIT_INHERIT, "only_inherit": ACL_ENTRY_ONLY_INHERIT,
    ]
    /// Every permission, for comparing entries.
    static let allPermissions = Array(Set(permissionNames.values.map(\.rawValue))).sorted().map { acl_perm_t(rawValue: $0) }

    init(_ text: String) throws {
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count == 3, parts[1] == "allow" else { throw MacServError("“\(text)” isn't an access entry MacServ makes.") }
        let principal = parts[0].split(separator: ":", maxSplits: 1).map(String.init)
        guard principal.count == 2, let kind = Kind(rawValue: principal[0]), !principal[1].isEmpty, !principal[1].hasPrefix("-") else {
            throw MacServError("“\(parts[0])” isn't a user or group.")
        }
        var permissions: [acl_perm_t] = [], flags: [acl_flag_t] = []
        for word in parts[2].split(separator: ",").map(String.init) {
            if let permission = Self.permissionNames[word] { permissions.append(permission) }
            else if let flag = Self.flagNames[word] { flags.append(flag) }
            else { throw MacServError("“\(word)” isn't a permission MacServ uses.") }
        }
        guard !permissions.isEmpty else { throw MacServError("“\(text)” gives no permissions.") }
        self.kind = kind
        name = principal[1]
        self.permissions = permissions
        self.flags = flags
    }

    func uuid() throws -> uuid_t {
        var id: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        let result = withUnsafeMutableBytes(of: &id) { bytes in
            let pointer = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return kind == .user ? membershipUserUUID(name, pointer) : membershipGroupUUID(name, pointer)
        }
        guard result == 0 else { throw MacServError("There's no \(kind.rawValue) called “\(name)”.") }
        return id
    }
}

/// Adds and removes access entries on a folder and everything in it, through descriptors: the
/// folder gets the entries themselves, and what's inside gets them as inherited entries, as new
/// files will. Only real folders, and files with no other name (a hard link could be a file
/// elsewhere), on the folder's own disk, are changed.
enum AccessTree {
    static func apply(adding: [AccessEntry], removing: [AccessEntry], to path: String) throws {
        let root = try SafeFiles.openDirectory(path)
        defer { close(root) }
        try apply(adding: adding, removing: removing, toOpen: root)
    }

    /// The same, for a folder that's already open.
    static func apply(adding: [AccessEntry], removing: [AccessEntry], toOpen root: Int32) throws {
        var info = stat()
        guard fstat(root, &info) == 0 else { throw SafeFiles.error("look at a folder") }
        let add = try adding.map { ($0, try $0.uuid()) }
        // An account or group that doesn't exist (such as Apache's group before Apache is set
        // up) has no entries to take away.
        let remove = removing.compactMap { entry in (try? entry.uuid()).map { (entry, $0) } }
        try update(root, adding: add, removing: remove, inherited: false)
        try walk(root, device: info.st_dev, adding: add, removing: remove)
    }

    private static func walk(_ directory: Int32, device: dev_t, adding: [(AccessEntry, uuid_t)], removing: [(AccessEntry, uuid_t)]) throws {
        for name in try SafeFiles.entries(of: directory) {
            // A file kept only in the cloud (iCloud Drive, OneDrive) would be downloaded by
            // opening it, so it's left; it gets the entries when it's next saved here.
            var before = stat()
            if fstatat(directory, name, &before, AT_SYMLINK_NOFOLLOW) == 0, before.st_flags & UInt32(SF_DATALESS) != 0 { continue }
            let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                // Out of descriptors would quietly leave the rest unchanged: say so instead.
                if errno == EMFILE || errno == ENFILE { throw SafeFiles.error("open everything in the folder (it's very deep)") }
                continue   // a link, or something that can't be opened
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == device else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                try update(fd, adding: adding, removing: removing, inherited: true)
                try walk(fd, device: device, adding: adding, removing: removing)
            case S_IFREG where info.st_nlink == 1:
                try update(fd, adding: adding, removing: removing, inherited: true)
            default:
                continue
            }
        }
    }

    /// Removes matching entries (and any for the entries being added, so running it again adds
    /// no duplicates), then adds the new ones.
    private static func update(_ fd: Int32, adding: [(AccessEntry, uuid_t)], removing: [(AccessEntry, uuid_t)], inherited: Bool) throws {
        var acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) ?? acl_init(1)
        guard acl != nil else { throw SafeFiles.error("read access entries") }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var changed = false
        for (entry, id) in removing + adding {
            while let found = find(entry, id, in: acl) {
                acl_delete_entry(acl, found)
                changed = true
            }
        }
        for (entry, var id) in adding {
            var new: acl_entry_t?
            // In the order chmod +a keeps: a folder's own entries before inherited ones (so
            // they're checked first); an inherited one at the end, after other inherited ones.
            let position = inherited ? Int32(ACL_LAST_ENTRY.rawValue) : firstInheritedIndex(acl)
            guard acl_create_entry_np(&acl, &new, position) == 0, let new else { throw SafeFiles.error("make an access entry") }
            acl_set_tag_type(new, ACL_EXTENDED_ALLOW)
            _ = withUnsafeMutableBytes(of: &id) { acl_set_qualifier(new, $0.baseAddress) }
            var permissions: acl_permset_t?
            acl_get_permset(new, &permissions)
            acl_clear_perms(permissions)
            for permission in entry.permissions { acl_add_perm(permissions, permission) }
            acl_set_permset(new, permissions)
            var flags: acl_flagset_t?
            acl_get_flagset_np(UnsafeMutableRawPointer(new), &flags)
            acl_clear_flags_np(flags)
            for flag in entry.flags { acl_add_flag_np(flags, flag) }
            if inherited { acl_add_flag_np(flags, ACL_ENTRY_INHERITED) }
            acl_set_flagset_np(UnsafeMutableRawPointer(new), flags)
            changed = true
        }
        if changed, acl_set_fd_np(fd, acl, ACL_TYPE_EXTENDED) != 0 { throw SafeFiles.error("set access entries") }
    }

    /// Where the first inherited entry is (so a folder's own entry goes just before it), or the end.
    private static func firstInheritedIndex(_ acl: acl_t?) -> Int32 {
        var entry: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        var index: Int32 = 0
        while acl_get_entry(acl, which, &entry) == 0, let current = entry {
            which = ACL_NEXT_ENTRY.rawValue
            var flags: acl_flagset_t?
            acl_get_flagset_np(UnsafeMutableRawPointer(current), &flags)
            if acl_get_flag_np(flags, ACL_ENTRY_INHERITED) == 1 { return index }
            index += 1
        }
        return Int32(ACL_LAST_ENTRY.rawValue)
    }

    /// An allow entry for the same user or group with exactly the same permissions.
    private static func find(_ entry: AccessEntry, _ id: uuid_t, in acl: acl_t?) -> acl_entry_t? {
        var current: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, which, &current) == 0, let candidate = current {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(candidate, &tag) == 0, tag == ACL_EXTENDED_ALLOW,
                  let qualifier = acl_get_qualifier(candidate) else { continue }
            var wanted = id
            let same = withUnsafeBytes(of: &wanted) { memcmp($0.baseAddress, qualifier, 16) == 0 }
            acl_free(qualifier)
            guard same else { continue }
            var permissions: acl_permset_t?
            acl_get_permset(candidate, &permissions)
            let wantedSet = Set(entry.permissions.map(\.rawValue))
            let matches = AccessEntry.allPermissions.allSatisfy { permission in
                (acl_get_perm_np(permissions, permission) == 1) == wantedSet.contains(permission.rawValue)
            }
            if matches { return candidate }
        }
        return nil
    }
}
