#if SYSTEM_SERVICES
import Foundation
import Observation

/// The Mac's local accounts and groups: reading with `dscl`, changes through the helper.
@MainActor @Observable
final class DirectoryStore {
    private(set) var users: [LocalUser] = []
    private(set) var groups: [LocalGroup] = []
    /// Accounts MacServ made (members of its hidden group): it may change and delete these.
    private(set) var managedUsers: Set<String> = []
    /// Accounts that can use SMB (asked of the helper; nil until known).
    private(set) var smbUsers: Set<String>?
    private(set) var isWorking = false
    private(set) var lastError: String?

    private let helper: HelperClient
    private let activity: ActivityLog

    init(helper: HelperClient, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
    }

    /// Groups worth showing: people's groups and the usual shared ones, not macOS's own.
    var visibleGroups: [LocalGroup] {
        groups.filter { group in
            !group.name.hasPrefix("_") && !group.name.hasPrefix("com.apple.") && group.name != DirectorySpec.managedUsersGroup
                && (group.gid >= 500 || ["staff", "admin", "everyone"].contains(group.name))
        }
    }

    func groups(of user: LocalUser) -> [String] {
        visibleGroups.filter { $0.members.contains(user.shortName) }.map(\.name)
    }

    func refresh() async {
        if let result = try? await ProcessRunner.run("/usr/bin/dscl", ["-plist", ".", "-readall", "/Users", "RecordName", "RealName", "UniqueID", "UserShell"],
                                                     timeout: .seconds(15)), result.exitCode == 0 {
            users = DirectoryListing.users(Data(result.stdout.utf8))
        }
        if let result = try? await ProcessRunner.run("/usr/bin/dscl", ["-plist", ".", "-readall", "/Groups", "RecordName", "RealName", "PrimaryGroupID", "GroupMembership", "Comment"],
                                                     timeout: .seconds(15)), result.exitCode == 0 {
            groups = DirectoryListing.groups(Data(result.stdout.utf8))
        }
        managedUsers = Set(groups.first { $0.name == DirectorySpec.managedUsersGroup }?.members ?? [])
        if helper.isReady, let names = try? await helper.smbAccounts(users.map(\.shortName)) {
            smbUsers = Set(names)
        }
    }

    func createAccount(_ spec: NewAccountSpec, password: String, groups: [String]) async -> Bool {
        await perform("Creating the account \(spec.shortName)") {
            try spec.validate()
            try DirectorySpec.validate(password: password)
            try await self.helper.createSharingAccount(spec, password: password)
            for name in groups {
                guard let group = self.groups.first(where: { $0.name == name }), group.isManaged else { continue }
                try await self.helper.setGroupMembers(name, members: group.members + [spec.shortName])
            }
        }
    }

    func setPassword(_ user: LocalUser, password: String) async -> Bool {
        await perform("Setting \(user.shortName)'s password") {
            try DirectorySpec.validate(password: password)
            try await self.helper.setSharingAccountPassword(user.shortName, password: password)
        }
    }

    func enableSMB(_ user: LocalUser, password: String) async -> Bool {
        await perform("Letting \(user.shortName) use File Sharing (SMB)") {
            try await self.helper.enableSMB(user.shortName, password: password)
        }
    }

    func delete(_ user: LocalUser) async {
        await perform("Deleting the account \(user.shortName)") {
            try await self.helper.deleteSharingAccount(user.shortName)
        }
    }

    func createGroup(_ spec: NewAccountSpec, members: [String]) async -> Bool {
        await perform("Creating the group \(spec.shortName)") {
            try spec.validate()
            try await self.helper.createGroup(spec)
            if !members.isEmpty { try await self.helper.setGroupMembers(spec.shortName, members: members) }
        }
    }

    func setMembers(_ group: LocalGroup, members: [String]) async -> Bool {
        await perform("Changing who's in \(group.name)") {
            try await self.helper.setGroupMembers(group.name, members: members)
        }
    }

    func delete(_ group: LocalGroup) async {
        await perform("Deleting the group \(group.name)") {
            try await self.helper.deleteGroup(group.name)
        }
    }

    @discardableResult
    private func perform(_ title: String, _ body: @escaping () async throws -> Void) async -> Bool {
        isWorking = true
        lastError = nil
        activity.add("Users", "\(title)…")
        var succeeded = true
        do {
            try await body()
            activity.add("Users", "\(title) — done.")
        } catch {
            succeeded = false
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("Users", lastError!, isError: true)
        }
        isWorking = false
        await refresh()
        return succeeded
    }
}
#endif
