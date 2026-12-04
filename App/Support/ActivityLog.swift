import Foundation
import Observation

/// A running record of what MacServ has done, shown in the Activity pane.
@MainActor @Observable
final class ActivityLog {
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let source: String
        let text: String
        let isError: Bool
    }

    private static let maximumEntries = 5_000
    private(set) var entries: [Entry] = []

    func add(_ source: String, _ text: String, isError: Bool = false) {
        entries.append(Entry(source: source, text: text, isError: isError))
        if entries.count > Self.maximumEntries {
            entries.removeFirst(entries.count - Self.maximumEntries)
        }
    }

    func clear() {
        entries.removeAll()
    }
}
