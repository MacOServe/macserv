import Foundation
import OpenDirectory

/// Hidden accounts websites' PHP runs as, and the website folders they own. MacServ may only
/// change accounts in its own marker group, and folders in SiteAccounts.allowedFolderRoots.
extension HelperService {
    /// Creates the website's account and its group (same name and ID), unless it exists already.
    func createSiteAccount(name: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try SiteAccounts.validate(name: name)
            let node = try Self.localNode()
            let marker = try Self.siteAccountsGroup(node)
            let members = (try? marker.values(forAttribute: kODAttributeTypeGroupMembership)) as? [String] ?? []
            if getpwnam(name) != nil {
                guard members.contains(name) else { throw MacServError("\(name) exists but wasn't made by MacServ.") }
                return
            }
            guard getgrnam(name) == nil else { throw MacServError("There's already a group called \(name).") }
            // One free number for both the account and its group.
            let id = Self.nextFreeID(from: SiteAccounts.idRange.lowerBound) { getpwuid(uid_t($0)) == nil && getgrgid(gid_t($0)) == nil }
            guard SiteAccounts.idRange.contains(id) else { throw MacServError("MacServ has run out of website account numbers (400–499).") }
            let group = try node.createRecord(withRecordType: kODRecordTypeGroups, name: name, attributes: [
                kODAttributeTypePrimaryGroupID: [String(id)],
                kODAttributeTypeFullName: ["MacServ website"],
            ])
            do {
                let user = try node.createRecord(withRecordType: kODRecordTypeUsers, name: name, attributes: [
                    kODAttributeTypeUniqueID: [String(id)],
                    kODAttributeTypePrimaryGroupID: [String(id)],
                    kODAttributeTypeUserShell: [DirectorySpec.sharingShell],
                    kODAttributeTypeNFSHomeDirectory: [DirectorySpec.sharingHome],
                    kODAttributeTypeFullName: ["MacServ website"],
                    "dsAttrTypeNative:IsHidden": ["1"],
                ])
                do {
                    try marker.addMemberRecord(user)
                } catch {
                    try? user.delete()
                    throw error
                }
            } catch {
                try? group.delete()
                throw error
            }
        })
    }

    func deleteSiteAccount(name: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try SiteAccounts.validate(name: name)
            let node = try Self.localNode()
            let marker = try Self.siteAccountsGroup(node)
            let members = (try? marker.values(forAttribute: kODAttributeTypeGroupMembership)) as? [String] ?? []
            guard members.contains(name) else { throw MacServError("\(name) wasn't made by MacServ.") }
            if let user = try? node.record(withRecordType: kODRecordTypeUsers, name: name, attributes: nil) {
                try? marker.removeMemberRecord(user)
                try user.delete()
            }
            if let group = try? node.record(withRecordType: kODRecordTypeGroups, name: name, attributes: nil) {
                try group.delete()
            }
        })
    }

    /// Hands a folder to a website's or app's account: owned by it (mode 0750, so other accounts
    /// can't look in), still changeable by you (`admin`) and, for websites, readable by Apache
    /// (_www), through inherited access entries on the folder and everything in it.
    ///
    /// Only folders you own (or that the account already owns), never a whole disk. Ownership is
    /// changed through open file descriptors, never following links, and skips files with other
    /// names elsewhere (hard links), so nothing outside the folder can be handed over.
    func prepareSiteFolder(path: String, account: String, admin: String, webServerCanRead: Bool, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try SiteAccounts.validate(name: account)
            try SiteAccounts.validate(folder: path)
            try DirectorySpec.validate(shortName: admin)
            guard let adminEntry = getpwnam(admin), adminEntry.pointee.pw_uid >= 500 else {
                throw MacServError("\(admin) isn't a person's account.")
            }
            let adminID = adminEntry.pointee.pw_uid
            let node = try Self.localNode()
            let members = (try? Self.siteAccountsGroup(node).values(forAttribute: kODAttributeTypeGroupMembership)) as? [String] ?? []
            guard members.contains(account), let accountEntry = getpwnam(account) else { throw MacServError("\(account) isn't a MacServ website account.") }
            let accountID = accountEntry.pointee.pw_uid, accountGroup = accountEntry.pointee.pw_gid
            var current = ""
            for component in path.split(separator: "/") {
                current += "/\(component)"
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: current)) != nil {
                    throw MacServError("“\(path)” goes through a symbolic link; use the real folder.")
                }
            }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw MacServError("“\(path)” isn't a folder.") }
            defer { close(fd) }
            var info = stat(), parent = stat()
            guard fstat(fd, &info) == 0, stat((path as NSString).deletingLastPathComponent, &parent) == 0 else {
                throw MacServError("Couldn't look at “\(path)”.")
            }
            guard info.st_dev == parent.st_dev else { throw MacServError("“\(path)” is a whole disk; choose a folder on it.") }
            guard info.st_uid == adminID || info.st_uid == accountID else {
                throw MacServError("“\(path)” belongs to someone else. Use a folder of your own.")
            }
            try Self.handOver(fd, device: info.st_dev, owner: accountID, group: accountGroup)
            guard fchmod(fd, 0o750) == 0 else { throw MacServError("Couldn't set the permissions on “\(path)”.") }
            var entries = [SiteAccounts.adminEntry(admin)]
            if webServerCanRead { entries.insert(SiteAccounts.webServerReadEntry, at: 0) }
            // Take away an earlier Apache entry too, when Apache shouldn't read it now.
            for entry in [SiteAccounts.webServerReadEntry, SiteAccounts.adminEntry(admin)] {
                _ = Tool.run("/bin/chmod", ["-R", "-a", entry, path])   // so running this again doesn't add duplicates
            }
            for entry in entries {
                try Tool.check("/bin/chmod", ["+a", entry, path])
                // Folders, and files with no other name (hard links), on this disk only.
                _ = Tool.run("/usr/bin/find", [path, "-mindepth", "1", "-xdev", "(", "-type", "d", "-o", "(", "-type", "f", "-links", "1", ")", ")",
                                               "-exec", "/bin/chmod", "-h", "+ai", entry, "{}", "+"])
            }
        })
    }

    /// Changes the owner of the open folder and everything in it, through descriptors opened
    /// without following links. Skips other disks, hard-linked files and anything unusual.
    private static func handOver(_ directory: Int32, device: dev_t, owner: uid_t, group: gid_t) throws {
        guard fchown(directory, owner, group) == 0 else { throw MacServError("Couldn't change a folder's owner: \(String(cString: strerror(errno)))") }
        let listing = dup(directory)
        guard listing >= 0, let dir = fdopendir(listing) else { throw MacServError("Couldn't list a folder.") }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name == "." || name == ".." { continue }
            let child = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard child >= 0 else {
                // A symbolic link: change the link itself.
                if errno == ELOOP { _ = fchownat(directory, name, owner, group, AT_SYMLINK_NOFOLLOW) }
                continue
            }
            defer { close(child) }
            var info = stat()
            guard fstat(child, &info) == 0, info.st_dev == device else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: try handOver(child, device: device, owner: owner, group: group)
            case S_IFREG where info.st_nlink == 1: _ = fchown(child, owner, group)
            default: continue
            }
        }
    }

    /// The hidden group listing MacServ's website accounts, created the first time.
    private static func siteAccountsGroup(_ node: ODNode) throws -> ODRecord {
        if let group = try? node.record(withRecordType: kODRecordTypeGroups, name: SiteAccounts.managedGroup, attributes: nil) {
            return group
        }
        let gid = nextFreeID { getgrgid(gid_t($0)) == nil }
        return try node.createRecord(withRecordType: kODRecordTypeGroups, name: SiteAccounts.managedGroup, attributes: [
            kODAttributeTypePrimaryGroupID: [String(gid)],
            kODAttributeTypeFullName: ["MacServ website accounts"],
            kODAttributeTypeComment: [DirectorySpec.managedGroupComment],
        ])
    }
}
