import Foundation

/// The app profiles MacServ knows: the ones it comes with, ones from the profiles repository
/// (if this edition allows them), and your own. When two have the same id, yours wins, then the
/// included one: a profile from the repository only adds apps, it never changes one MacServ has.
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
    /// The last copy of the profiles repository.
    static var communityDirectory: String {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/CommunityProfiles").path
    }

    init() { reload() }

    func reload() {
        var found: [String: Entry] = [:]
        var problems: [String] = []
        // Lowest priority first: later ones replace earlier ones with the same id.
        var sources: [(String?, AppDefinition.Source)] = []
        if Edition.communityProfiles { sources.append((Self.communityDirectory, .community)) }
        sources += [(Self.includedDirectory, .included), (Self.myDirectory, .mine)]
        for (directory, source) in sources {
            guard let directory, let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }
            for file in files.sorted() where file.hasSuffix(".yaml") || file.hasSuffix(".yml") {
                let path = directory + "/" + file
                do {
                    let text = try String(contentsOfFile: path, encoding: .utf8)
                    guard text.utf8.count <= 64_000 else { throw MacServError("\(file) is too big for an app profile.") }
                    let profile = try AppProfile.decode(text)
                    // A community profile can't replace an app that's included.
                    if source == .community, found[profile.id] != nil { continue }
                    found[profile.id] = Entry(profile: profile, source: source, file: path)
                } catch {
                    problems.append("\(file): \(error.localizedDescription)")
                }
            }
        }
        // Community profiles were read first: an included one with the same id replaces it.
        lock.lock()
        entries = found
        self.problems = problems
        lock.unlock()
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
    /// keeps its profiles folder. Returns how many it has.
    func updateCommunityProfiles() async throws -> Int {
        guard Edition.communityProfiles, let url = Links.profilesArchive else { throw MacServError("Community app profiles aren't available in this edition.") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-profiles-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let download = try await ProcessRunner.run("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--max-time", "60", "--max-filesize", "20000000",
                                                                     "-o", scratch + "/profiles.tar.gz", url], timeout: .seconds(70))
        guard download.exitCode == 0 else { throw MacServError("Couldn't download the app profiles: \(download.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        // Only the profiles folder, and only YAML files in it.
        let unpack = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", scratch + "/profiles.tar.gz", "-C", scratch, "--strip-components=1",
                                                                   "--include=*/profiles/*.yaml"], timeout: .seconds(60))
        guard unpack.exitCode == 0 else { throw MacServError("Couldn't unpack the app profiles.") }
        let unpacked = scratch + "/profiles"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: unpacked)) ?? []).filter { $0.hasSuffix(".yaml") }
        let manager = FileManager.default
        try? manager.removeItem(atPath: Self.communityDirectory)
        try manager.createDirectory(atPath: Self.communityDirectory, withIntermediateDirectories: true)
        for file in files {
            let source = unpacked + "/" + file
            var info = stat()
            // Ordinary files only (no links out of the folder).
            guard lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            try manager.copyItem(atPath: source, toPath: Self.communityDirectory + "/" + file)
        }
        reload()
        return files.count
    }
}
