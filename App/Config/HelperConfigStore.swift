import Foundation

/// Root-owned configuration under MacServ's folders, written through the helper. Most files are
/// world-readable, so they're read directly; files restricted to a group (such as ones holding
/// a password) are read back through the helper, so a failed change restores them too.
struct HelperConfigStore: ConfigStore {
    let helper: any ServiceHost

    func read(_ path: String) async -> Data? {
        if let data = FileManager.default.contents(atPath: path) { return data }
        var info = stat()
        guard lstat(path, &info) == 0 || errno != ENOENT else { return nil }
        return try? await helper.readConfigFile(path)
    }

    func write(_ data: Data, to path: String, permissions: Int, group: String?) async throws {
        try await helper.writeFile(path, contents: data, mode: permissions, group: group)
    }

    func remove(_ path: String) async throws {
        try await helper.removeFile(path)
    }
}
