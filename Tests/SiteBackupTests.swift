#if !SYSTEM_SERVICES
import Foundation
import Testing

struct SiteBackupTests {
    @Test func theNameHasTheFolderAndTheTime() {
        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let name = SiteBackup.fileName(for: "My Site", at: date, in: TimeZone(identifier: "UTC")!)
        #expect(name.hasPrefix("My Site 2026-12-"))
        #expect(name.hasSuffix(".zip"))
        #expect(SiteBackup.fileName(for: "a/b:c\nd", at: date, in: TimeZone(identifier: "UTC")!).hasPrefix("abcd 2026"))
        #expect(SiteBackup.fileName(for: "", at: date).hasPrefix("Website "))
    }

    @Test func aFolderIsZippedAndANewBackupNeverOverwritesAnOlderOne() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("backup-test-\(UUID().uuidString)")
        let site = base.appendingPathComponent("site"), out = base.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: site.appendingPathComponent("css"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("<h1>hi</h1>".utf8).write(to: site.appendingPathComponent("index.html"))
        try Data("body{}".utf8).write(to: site.appendingPathComponent("css/a.css"))
        let date = Date()
        let first = try await SiteBackup.make(of: site, into: out, at: date)
        let second = try await SiteBackup.make(of: site, into: out, at: date)
        #expect(first != second)
        let listing = try await ProcessRunner.run("/usr/bin/unzip", ["-l", first.path])
        #expect(listing.stdout.contains("site/index.html"))
        #expect(listing.stdout.contains("site/css/a.css"))
    }

    @Test func aMissingFolderIsReported() async {
        await #expect(throws: Error.self) {
            _ = try await SiteBackup.make(of: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), into: FileManager.default.temporaryDirectory)
        }
    }
}
#endif
