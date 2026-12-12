#if !SYSTEM_SERVICES
import Foundation

/// Backs a website's folder up as a zip, named for the folder and the time. Uses macOS's own `ditto`, so the
/// zip opens anywhere (Finder's Archive Utility included) and keeps what a folder keeps (names, dates, links).
enum SiteBackup {
    /// The file name: "My Site 2026-12-12 1530.zip". Anything that isn't plain in the folder's name is dropped.
    static func fileName(for folder: String, at date: Date = Date(), in zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let plain = folder.filter { $0 != "/" && $0 != ":" && !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return "\(plain.isEmpty ? "Website" : plain) \(formatter.string(from: date)).zip"
    }

    /// Writes the zip into `destination` and returns it. Never overwrites: a second backup in the same minute is numbered.
    static func make(of folder: URL, into destination: URL, at date: Date = Date()) async throws -> URL {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw MacServError("The website's folder isn't there any more.")
        }
        let name = fileName(for: folder.lastPathComponent, at: date)
        var target = destination.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = destination.appendingPathComponent(name.replacingOccurrences(of: ".zip", with: " \(number).zip"))
            number += 1
        }
        let result = try await ProcessRunner.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, target.path], timeout: .seconds(600))
        guard result.exitCode == 0 else {
            try? FileManager.default.removeItem(at: target)
            let reason = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MacServError("The backup couldn't be made\(reason.isEmpty ? "." : ": \(reason)")")
        }
        return target
    }
}
#endif
