import Foundation

/// The app profiles MacServ knows: the ones it comes with, ones from the profiles repository
/// (if this edition allows them), and your own. When two have the same id, yours wins. Between
/// the one MacServ comes with and the repository's, the higher `version` wins (MacServ's on a
/// tie), so fixes reach people without a new MacServ, and MacServ's copy is the fallback.
final class ProfileCatalog: @unchecked Sendable {
    static let shared = ProfileCatalog()

    struct Entry: Sendable {
        let profile: AppProfile
        let source: AppDefinition.Source
        let file: String
    }

    /// Profiles that couldn't be read, with why (shown in Apps).
    private(set) var problems: [String] = []
    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    /// The profiles that come with MacServ, in its bundle (the app's, or the tests').
    static var includedDirectory: String? { Bundle(for: ProfileCatalog.self).resourceURL?.appendingPathComponent("Profiles").path }
    /// Your own: imported from docker-compose.yml, or written by hand.
    static var myDirectory: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/Profiles").path
    }
    /// The last copy of the profiles repository. Kept with MacServ's settings, not in Caches,
    /// because installed apps depend on it and macOS may empty Caches.
    static var communityDirectory: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/CommunityProfiles").path
    }
    /// Where earlier versions kept it.
    static var oldCommunityDirectory: String {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/CommunityProfiles").path
    }

    init() { reload() }

    /// When the profiles repository was last downloaded.
    static var lastFetched: Date? {
        (try? FileManager.default.attributesOfItem(atPath: communityDirectory))?[.modificationDate] as? Date
    }

    func reload() {
        let manager = FileManager.default
        if !manager.fileExists(atPath: Self.communityDirectory), manager.fileExists(atPath: Self.oldCommunityDirectory) {
            try? manager.createDirectory(atPath: (Self.communityDirectory as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? manager.moveItem(atPath: Self.oldCommunityDirectory, toPath: Self.communityDirectory)
        }
        var problems: [String] = []
        func read(_ directory: String?, _ source: AppDefinition.Source) -> [Entry] {
            guard let directory, let files = try? manager.contentsOfDirectory(atPath: directory) else { return [] }
            return files.sorted().filter { $0.hasSuffix(".yaml") || $0.hasSuffix(".yml") }.compactMap { file in
                let path = directory + "/" + file
                do {
                    let text = try String(contentsOfFile: path, encoding: .utf8)
                    guard text.utf8.count <= 64_000 else { throw MacServError("\(file) is too big for an app profile.") }
                    return Entry(profile: try AppProfile.decode(text), source: source, file: path)
                } catch {
                    problems.append("\(file): \(error.localizedDescription)")
                    return nil
                }
            }
        }
        let community = Edition.communityProfiles ? read(Self.communityDirectory, .community) : []
        let (found, refused) = Self.choose(included: read(Self.includedDirectory, .included), community: community,
                                           mine: read(Self.myDirectory, .mine))
        lock.lock()
        entries = found
        self.problems = problems + refused
        lock.unlock()
    }

    /// Which profile is used for each app: yours; otherwise the one MacServ comes with, unless
    /// the repository's is a higher version (it's then marked `.updated`). A repository profile
    /// can't add a step built into MacServ (`after_start`) that MacServ's own profile of that
    /// app doesn't have. Returns the choice, and why any repository profiles were refused.
    static func choose(included: [Entry], community: [Entry], mine: [Entry]) -> ([String: Entry], [String]) {
        var found: [String: Entry] = [:]
        var refused: [String] = []
        for entry in included { found[entry.profile.id] = entry }
        for entry in community {
            let id = entry.profile.id
            let file = (entry.file as NSString).lastPathComponent
            if let shipped = found[id] {
                guard entry.profile.container.afterStart == shipped.profile.container.afterStart else {
                    refused.append("\(file): it changes a step built into MacServ, so MacServ's own \(shipped.profile.name) is used.")
                    continue
                }
                if (entry.profile.version ?? 1) > (shipped.profile.version ?? 1) {
                    found[id] = Entry(profile: entry.profile, source: .updated, file: entry.file)
                }
            } else {
                guard entry.profile.container.afterStart == nil else {
                    refused.append("\(file): only MacServ's own profiles can use after_start.")
                    continue
                }
                found[id] = entry
            }
        }
        for entry in mine { found[entry.profile.id] = entry }
        return (found, refused)
    }

    var all: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.filter { Edition.allows($0.profile.id) }.sorted { $0.profile.name.localizedCaseInsensitiveCompare($1.profile.name) == .orderedAscending }
    }

    func entry(_ id: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id].flatMap { Edition.allows($0.profile.id) ? $0 : nil }
    }

    /// Saves a profile of your own (checked first), replacing any of yours with the same id.
    func save(_ profile: AppProfile) throws -> String {
        try profile.validate()
        try FileManager.default.createDirectory(atPath: Self.myDirectory, withIntermediateDirectories: true)
        let path = Self.myDirectory + "/\(profile.id).yaml"
        try Data(profile.encoded().utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        reload()
        return path
    }

    /// Downloads the profiles repository's newest profiles (a tarball of its main branch) and
    /// keeps its profiles folder. Returns how many it has. Two at once share one download.
    func updateCommunityProfiles() async throws -> Int {
        let task = lock.withLock {
            if let running = updating { return running }
            let task = Task { try await Self.download() }
            updating = task
            return task
        }
        defer { lock.withLock { if updating == task { updating = nil } } }
        let count = try await task.value
        reload()
        return count
    }

    private var updating: Task<Int, Error>?

    /// The download itself. The new profiles are put together in a folder beside the old ones
    /// and swapped in at the end. Nothing changes if none could be read; and a profile that's
    /// now in a form this MacServ can't read (a newer schema) keeps the copy you had, so apps
    /// that only exist in the repository keep working.
    private static func download() async throws -> Int {
        guard Edition.communityProfiles, let url = Links.profilesArchive else { throw MacServError("Community app profiles aren't available in this edition.") }
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("macserv-profiles-\(UUID().uuidString.prefix(6))").path
        try manager.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(atPath: scratch) }
        let download = try await ProcessRunner.run("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--max-time", "60", "--max-filesize", "20000000",
                                                                     "-o", scratch + "/profiles.tar.gz", url], timeout: .seconds(70))
        guard download.exitCode == 0 else { throw MacServError("Couldn't download the app profiles: \(download.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        // Only the profiles folder, and only YAML files in it.
        let unpack = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", scratch + "/profiles.tar.gz", "-C", scratch, "--strip-components=1",
                                                                   "--include=*/profiles/*.yaml"], timeout: .seconds(60))
        guard unpack.exitCode == 0 else { throw MacServError("Couldn't unpack the app profiles.") }
        let unpacked = scratch + "/profiles"
        let files = ((try? manager.contentsOfDirectory(atPath: unpacked)) ?? []).filter { $0.hasSuffix(".yaml") }

        let staging = communityDirectory + ".new"
        try? manager.removeItem(atPath: staging)
        try manager.createDirectory(atPath: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(atPath: staging) }
        var readable = 0
        for file in files {
            let source = unpacked + "/" + file
            var info = stat()
            // Ordinary files only (no links out of the folder).
            guard lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if isReadable(source) {
                try manager.copyItem(atPath: source, toPath: staging + "/" + file)
                readable += 1
            } else if manager.fileExists(atPath: communityDirectory + "/" + file) {
                try? manager.copyItem(atPath: communityDirectory + "/" + file, toPath: staging + "/" + file)
            }
        }
        guard readable > 0 else {
            throw MacServError("The profiles repository had no app profiles this version of MacServ can read, so the ones you have are kept.")
        }
        let old = communityDirectory + ".old"
        try? manager.removeItem(atPath: old)
        if manager.fileExists(atPath: communityDirectory) { try manager.moveItem(atPath: communityDirectory, toPath: old) }
        do {
            try manager.moveItem(atPath: staging, toPath: communityDirectory)
        } catch {
            try? manager.moveItem(atPath: old, toPath: communityDirectory)
            throw error
        }
        try? manager.removeItem(atPath: old)
        return readable
    }

    /// A profile file this version of MacServ can use.
    static func isReadable(_ path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), text.utf8.count <= 64_000 else { return false }
        return (try? AppProfile.decode(text)) != nil
    }

    /// Downloads the repository's profiles if they're more than a day old, or if an installed
    /// app's profile is missing (an app that moved to the repository, or a first run). Quietly
    /// does nothing if it can't: MacServ's own profiles still work.
    func refreshIfDue(installedAppIDs: [String]) async {
        guard Edition.communityProfiles else { return }
        let missing = installedAppIDs.contains { AppDefinition.named($0) == nil }
        if !missing, let last = Self.lastFetched, Date().timeIntervalSince(last) < 86_400 { return }
        _ = try? await updateCommunityProfiles()
    }
}
