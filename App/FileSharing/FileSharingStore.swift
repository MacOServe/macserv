#if SYSTEM_SERVICES
import Foundation
import Observation

/// File Sharing with macOS's own SMB server (what macOS Server's File Sharing used). Reading
/// needs no special rights; changes go through the helper.
@MainActor @Observable
final class FileSharingStore {
    private(set) var isEnabled = false
    private(set) var shares: [ShareInfo] = []
    /// Access entries per share path (from the folder's ACL).
    private(set) var access: [String: [ShareAccess]] = [:]
    private(set) var timeMachine: Set<String> = []
    private(set) var server = SMBServerSettings()
    private(set) var users: [String] = []
    private(set) var groups: [String] = []
    private(set) var isWorking = false
    private(set) var lastError: String?

    private let helper: HelperClient
    private let activity: ActivityLog

    static let preferencesFile = "/Library/Preferences/SystemConfiguration/com.apple.smb.server.plist"

    init(helper: HelperClient, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
    }

    /// The name other Macs use: smb://<this>.local.
    var localHostName: String {
        Host.current().localizedName.map { $0.replacingOccurrences(of: " ", with: "-") } ?? "this-mac"
    }

    func address(for share: ShareInfo) -> String {
        let encoded = share.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? share.name
        return "smb://\(ProcessInfo.processInfo.hostName)/\(encoded)"
    }

    // MARK: - Reading

    func refresh() async {
        let loaded = try? await ProcessRunner.run("/bin/launchctl", ["print", "system/com.apple.smbd"], timeout: .seconds(5))
        isEnabled = loaded?.exitCode == 0
        if let list = try? await ProcessRunner.run("/usr/sbin/sharing", ["-l", "-f", "json"], timeout: .seconds(10)), list.exitCode == 0 {
            shares = ShareInfo.parseList(Data(list.stdout.utf8))
        }
        var accessByPath: [String: [ShareAccess]] = [:]
        var markers = Set<String>()
        for share in shares {
            if let result = try? await ProcessRunner.run("/bin/ls", ["-lde", share.path], timeout: .seconds(5)), result.exitCode == 0 {
                accessByPath[share.path] = ShareAccess.parse(lsOutput: result.stdout)
            }
            if FileManager.default.fileExists(atPath: "\(share.path)/\(ShareSpec.timeMachineMarker)") { markers.insert(share.path) }
        }
        access = accessByPath
        timeMachine = markers
        if let data = FileManager.default.contents(atPath: Self.preferencesFile),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            server = SMBServerSettings(netBIOSName: plist["NetBIOSName"] as? String ?? "",
                                       workgroup: plist["Workgroup"] as? String ?? "WORKGROUP",
                                       serverDescription: plist["ServerDescription"] as? String ?? "")
        }
        users = await Self.directoryNames("/Users", idKey: "UniqueID") { name, id in id >= 500 && !name.hasPrefix("_") }
        groups = await Self.directoryNames("/Groups", idKey: "PrimaryGroupID") { name, id in
            !name.hasPrefix("_") && !name.hasPrefix("com.apple.") && name != DirectorySpec.managedUsersGroup && (id >= 500 || ["staff", "admin", "everyone"].contains(name))
        }
    }

    /// Local accounts or groups from `dscl . -list`.
    private static func directoryNames(_ path: String, idKey: String, include: (String, Int) -> Bool) async -> [String] {
        guard let result = try? await ProcessRunner.run("/usr/bin/dscl", [".", "-list", path, idKey], timeout: .seconds(10)),
              result.exitCode == 0 else { return [] }
        return result.stdout.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let id = Int(parts[parts.count - 1]) else { return nil }
            let name = String(parts[0])
            return include(name, id) ? name : nil
        }
        .sorted()
    }

    // MARK: - Changes

    func setEnabled(_ on: Bool) async {
        await perform(on ? "Turning File Sharing on" : "Turning File Sharing off") {
            try await self.helper.setFileSharing(enabled: on)
        }
    }

    func saveServer(_ settings: SMBServerSettings) async -> Bool {
        await perform("Saving the SMB server settings") {
            try settings.validate()
            try await self.helper.setSMBServerSettings(settings)
        }
    }

    /// Saves a share, then applies any access changes to its folder.
    func save(_ spec: ShareSpec, access newAccess: [ShareAccess]) async -> Bool {
        await perform("Saving the share \(spec.name)") {
            try spec.validate()
            // Moved to another folder: take MacServ's access off the old one first (while it's
            // still shared, which the helper requires), so it doesn't stay reachable.
            if let original = spec.originalName, let oldPath = self.shares.first(where: { $0.name == original })?.path, oldPath != spec.path {
                for entry in self.access[oldPath] ?? [] {
                    var removed = entry
                    removed.level = .none
                    try await self.helper.setShareAccess(path: oldPath, access: removed)
                }
            }
            try await self.helper.saveShare(spec)
            let old = self.access[spec.path] ?? []
            for entry in newAccess where !old.contains(entry) {
                try await self.helper.setShareAccess(path: spec.path, access: entry)
            }
            // Anyone removed from the list loses the access MacServ gave them.
            for entry in old where !newAccess.contains(where: { $0.kind == entry.kind && $0.name == entry.name }) {
                var removed = entry
                removed.level = .none
                try await self.helper.setShareAccess(path: spec.path, access: removed)
            }
        }
    }

    func remove(_ share: ShareInfo) async {
        await perform("Stopping sharing \(share.name)") {
            try await self.helper.removeShare(share.name)
        }
    }

    @discardableResult
    private func perform(_ title: String, _ body: @escaping () async throws -> Void) async -> Bool {
        isWorking = true
        lastError = nil
        activity.add("File Sharing", "\(title)…")
        var succeeded = true
        do {
            try await body()
            activity.add("File Sharing", "\(title) — done.")
        } catch {
            succeeded = false
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("File Sharing", lastError!, isError: true)
        }
        isWorking = false
        await refresh()
        return succeeded
    }
}
#endif
