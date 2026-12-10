import Foundation
import OpenDirectory

/// Accounts and groups in the Mac's local directory, through OpenDirectory (so passwords are
/// never command-line arguments). MacServ may only change or delete accounts and groups it
/// made; turning on SMB for any other account needs that account's own password.
extension HelperService {
    func createSharingAccount(specJSON: Data, password: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let spec = try JSONDecoder().decode(NewAccountSpec.self, from: specJSON)
            try spec.validate()
            let password = String(decoding: password, as: UTF8.self)
            try DirectorySpec.validate(password: password)
            guard getpwnam(spec.shortName) == nil, getgrnam(spec.shortName) == nil else {
                throw MacServError("There's already an account or group called \(spec.shortName).")
            }
            let node = try Self.localNode()
            let uid = Self.nextFreeID { getpwuid(uid_t($0)) == nil }
            let record = try node.createRecord(withRecordType: kODRecordTypeUsers, name: spec.shortName, attributes: [
                kODAttributeTypeUniqueID: [String(uid)],
                kODAttributeTypePrimaryGroupID: ["20"],
                kODAttributeTypeUserShell: [DirectorySpec.sharingShell],
                kODAttributeTypeNFSHomeDirectory: [DirectorySpec.sharingHome],
                kODAttributeTypeFullName: [spec.fullName],
            ])
            do {
                // SMB needs an extra password hash; it's made when the password is set.
                try Tool.check("/usr/bin/pwpolicy", ["-u", spec.shortName, "-sethashtypes", "SMB-NT", "on"])
                try record.changePassword(nil, toPassword: password)
                let marker = try Self.managedUsersGroup(node)
                try marker.addMemberRecord(record)
            } catch {
                try? record.delete()
                throw error
            }
        })
    }

    func setSharingAccountPassword(shortName: String, password: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DirectorySpec.validate(shortName: shortName)
            let password = String(decoding: password, as: UTF8.self)
            try DirectorySpec.validate(password: password)
            let node = try Self.localNode()
            let record = try Self.managedAccount(shortName, node: node)
            try Tool.check("/usr/bin/pwpolicy", ["-u", shortName, "-sethashtypes", "SMB-NT", "on"])
            try record.changePassword(nil, toPassword: password)
        })
    }

    func deleteSharingAccount(shortName: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DirectorySpec.validate(shortName: shortName)
            let node = try Self.localNode()
            let record = try Self.managedAccount(shortName, node: node)
            // Take them out of every group first, so no group lists a missing account.
            let groups = try node.query(attribute: kODAttributeTypeGroupMembership, value: shortName, type: kODRecordTypeGroups)
            for group in groups { try? group.removeMemberRecord(record) }
            try Self.delete(record, what: "the account \(shortName)")
        })
    }

    /// Lets an existing account use SMB. Setting the password to itself (checked against the
    /// current one by macOS) creates the extra hash SMB needs.
    func enableSMB(shortName: String, password: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DirectorySpec.validate(shortName: shortName)
            guard let entry = getpwnam(shortName), entry.pointee.pw_uid >= 500 else {
                throw MacServError("\(shortName) isn't a person's account.")
            }
            let password = String(decoding: password, as: UTF8.self)
            let node = try Self.localNode()
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: shortName, attributes: nil)
            do {
                try record.verifyPassword(password)
            } catch {
                throw MacServError("That isn't \(shortName)'s password.")
            }
            try Tool.check("/usr/bin/pwpolicy", ["-u", shortName, "-sethashtypes", "SMB-NT", "on"])
            try record.changePassword(password, toPassword: password)
        })
    }

    /// Replies with a JSON list of the given accounts that can use SMB.
    func smbAccounts(namesJSON: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        do {
            let names = try JSONDecoder().decode([String].self, from: namesJSON)
            var enabled: [String] = []
            for name in names {
                guard (try? DirectorySpec.validate(shortName: name)) != nil || getpwnam(name) != nil else { continue }
                let result = Tool.run("/usr/bin/pwpolicy", ["-u", name, "-gethashtypes"])
                if result.status == 0, result.output.contains("SMB-NT") { enabled.append(name) }
            }
            reply(try JSONEncoder().encode(enabled), nil)
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    func createGroup(specJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let spec = try JSONDecoder().decode(NewAccountSpec.self, from: specJSON)
            try spec.validate()
            guard getgrnam(spec.shortName) == nil, getpwnam(spec.shortName) == nil else {
                throw MacServError("There's already an account or group called \(spec.shortName).")
            }
            let node = try Self.localNode()
            let gid = Self.nextFreeID { getgrgid(gid_t($0)) == nil }
            _ = try node.createRecord(withRecordType: kODRecordTypeGroups, name: spec.shortName, attributes: [
                kODAttributeTypePrimaryGroupID: [String(gid)],
                kODAttributeTypeFullName: [spec.fullName],
                kODAttributeTypeComment: [DirectorySpec.managedGroupComment],
            ])
        })
    }

    func deleteGroup(name: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DirectorySpec.validate(shortName: name)
            let node = try Self.localNode()
            try Self.delete(try Self.managedGroup(name, node: node), what: "the group \(name)")
        })
    }

    /// Makes a MacServ group's members exactly these accounts.
    func setGroupMembers(name: String, membersJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DirectorySpec.validate(shortName: name)
            let members = try JSONDecoder().decode([String].self, from: membersJSON)
            let node = try Self.localNode()
            let group = try Self.managedGroup(name, node: node)
            let current = Set((try? group.values(forAttribute: kODAttributeTypeGroupMembership)) as? [String] ?? [])
            for member in Set(members).subtracting(current) {
                guard let entry = getpwnam(member), entry.pointee.pw_uid >= 500 else {
                    throw MacServError("\(member) isn't a person's account.")
                }
                try group.addMemberRecord(try node.record(withRecordType: kODRecordTypeUsers, name: member, attributes: nil))
            }
            for member in current.subtracting(members) {
                if let record = try? node.record(withRecordType: kODRecordTypeUsers, name: member, attributes: nil) {
                    try group.removeMemberRecord(record)
                }
            }
        })
    }

    // MARK: -

    /// Deletes a directory record. macOS only lets a process delete accounts (and their groups)
    /// if it may administer the Mac's files, which a background helper can't be asked for; it
    /// comes with Full Disk Access for MacServ.
    static func delete(_ record: ODRecord, what: String) throws {
        do {
            try record.delete()
        } catch let error as NSError where error.domain == "com.apple.OpenDirectory" && error.code == 4001 {
            throw MacServError("macOS didn't let MacServ delete \(what). Give MacServ Full Disk Access in System Settings › Privacy & Security › Full Disk Access, then try again.")
        }
    }

    static func localNode() throws -> ODNode {
        try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes))
    }

    static func nextFreeID(from first: Int = DirectorySpec.firstID, isFree: (Int) -> Bool) -> Int {
        var id = first
        while !isFree(id) { id += 1 }
        return id
    }

    /// The hidden group listing the accounts MacServ made, created the first time.
    private static func managedUsersGroup(_ node: ODNode) throws -> ODRecord {
        if let group = try? node.record(withRecordType: kODRecordTypeGroups, name: DirectorySpec.managedUsersGroup, attributes: nil) {
            return group
        }
        let gid = nextFreeID { getgrgid(gid_t($0)) == nil }
        return try node.createRecord(withRecordType: kODRecordTypeGroups, name: DirectorySpec.managedUsersGroup, attributes: [
            kODAttributeTypePrimaryGroupID: [String(gid)],
            kODAttributeTypeFullName: ["MacServ sharing-only accounts"],
            kODAttributeTypeComment: [DirectorySpec.managedGroupComment],
        ])
    }

    /// An account MacServ made (a member of its group); anything else is refused.
    private static func managedAccount(_ shortName: String, node: ODNode) throws -> ODRecord {
        guard let marker = try? node.record(withRecordType: kODRecordTypeGroups, name: DirectorySpec.managedUsersGroup, attributes: nil),
              let members = (try? marker.values(forAttribute: kODAttributeTypeGroupMembership)) as? [String],
              members.contains(shortName) else {
            throw MacServError("MacServ only changes accounts it made; \(shortName) wasn't made by MacServ.")
        }
        return try node.record(withRecordType: kODRecordTypeUsers, name: shortName, attributes: nil)
    }

    private static func managedGroup(_ name: String, node: ODNode) throws -> ODRecord {
        let group = try node.record(withRecordType: kODRecordTypeGroups, name: name, attributes: nil)
        let comment = (try? group.values(forAttribute: kODAttributeTypeComment)) as? [String]
        guard comment?.first == DirectorySpec.managedGroupComment, name != DirectorySpec.managedUsersGroup else {
            throw MacServError("MacServ only changes groups it made; \(name) wasn't made by MacServ.")
        }
        return group
    }
}

private extension ODNode {
    /// Records of a type whose attribute exactly equals a value.
    func query(attribute: String, value: String, type: String) throws -> [ODRecord] {
        let query = try ODQuery(node: self, forRecordTypes: type, attribute: attribute,
                                matchType: ODMatchType(kODMatchEqualTo), queryValues: value,
                                returnAttributes: nil, maximumResults: 0)
        return (try query.resultsAllowingPartial(false) as? [ODRecord]) ?? []
    }
}
