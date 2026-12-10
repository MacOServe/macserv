import Foundation

/// Per-service settings, stored as JSON in ~/Library/Application Support/MacServ.
/// These are MacServ's source of truth; the services' real config files are generated from them.
enum SettingsFile {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacServ", isDirectory: true)
    }

    static func load<T: Decodable>(_ type: T.Type, name: String) -> T? {
        let url = directory.appendingPathComponent("\(name).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Set once MacServ has removed itself, so nothing writes its settings again before it quits.
    /// Only ever set once, from false to true, on the main actor.
    nonisolated(unsafe) static var isFrozen = false

    static func save<T: Encodable>(_ value: T, name: String) throws {
        if isFrozen { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
    }
}
