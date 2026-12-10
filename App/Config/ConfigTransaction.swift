import Foundation

struct ConfigFile: Sendable {
    let path: String
    let contents: Data
    var permissions: Int = 0o644
    /// Group that may read the file (for example "_www"); nil leaves the default.
    var group: String? = nil
}

/// Where configuration files are read from and written to.
protocol ConfigStore: Sendable {
    func read(_ path: String) async -> Data?
    func write(_ data: Data, to path: String, permissions: Int, group: String?) async throws
    func remove(_ path: String) async throws
}

extension ConfigStore {
    /// True if something is at the path, even if it can't be read.
    func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || errno != ENOENT
    }
}

/// Files the app can write itself (for example under /opt/homebrew).
struct LocalConfigStore: ConfigStore {
    func read(_ path: String) async -> Data? {
        FileManager.default.contents(atPath: path)
    }

    func write(_ data: Data, to path: String, permissions: Int, group: String?) async throws {
        let manager = FileManager.default
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
    }

    func remove(_ path: String) async throws {
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }
}

/// Writes (and removes) a set of configuration files, checks the result, and puts the old files
/// back if the check fails.
///
/// This is how every service changes its configuration: MacServ owns the files it generates,
/// and a bad change never stays on disk.
enum ConfigTransaction {
    private struct Backup {
        let path: String
        let previous: Data?
        /// It was there before, even if it couldn't be read (so it's never deleted by rollback).
        let existed: Bool
        let permissions: Int
        let group: String?
    }

    /// `validate` runs off the caller's actor, so it must be `@Sendable` (capture values, not actor state).
    /// Returns true if any file was written or removed (false if everything was already up to date).
    @discardableResult
    static func apply(
        _ files: [ConfigFile],
        removing pathsToRemove: [String] = [],
        store: any ConfigStore = LocalConfigStore(),
        validate: @Sendable () async throws -> Void
    ) async throws -> Bool {
        var backups: [Backup] = []
        do {
            for file in files {
                let previous = await store.read(file.path)
                if previous == file.contents { continue }
                backups.append(Backup(path: file.path, previous: previous, existed: previous != nil || store.exists(file.path),
                                      permissions: file.permissions, group: file.group))
                try await store.write(file.contents, to: file.path, permissions: file.permissions, group: file.group)
            }
            for path in pathsToRemove {
                guard let previous = await store.read(path) else { continue }
                backups.append(Backup(path: path, previous: previous, existed: true, permissions: 0o644, group: nil))
                try await store.remove(path)
            }
            try await validate()
            return !backups.isEmpty
        } catch {
            await restore(backups, store: store)
            let restored = backups.isEmpty ? "" : "\n\nThe previous configuration has been restored."
            throw MacServError("\(error.localizedDescription)\(restored)")
        }
    }

    private static func restore(_ backups: [Backup], store: any ConfigStore) async {
        for backup in backups.reversed() {
            if let previous = backup.previous {
                try? await store.write(previous, to: backup.path, permissions: backup.permissions, group: backup.group)
            } else if !backup.existed {
                try? await store.remove(backup.path)
            }
        }
    }
}

extension ConfigTransaction {
    /// Whether an upgrade (or a rollback) applies the service's configuration: not for a service
    /// that isn't set up yet and isn't running, where it could only fail and undo a good upgrade.
    nonisolated static func configuresAfterUpgrade(isSetUp: Bool, wasRunning: Bool) -> Bool {
        isSetUp || wasRunning
    }
}
