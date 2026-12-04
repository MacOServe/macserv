import Foundation
import Testing

struct ConfigTransactionTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
    private func read(_ name: String) -> String? {
        FileManager.default.contents(atPath: path(name)).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func writesFilesWhenValidationPasses() async throws {
        try await ConfigTransaction.apply([
            ConfigFile(path: path("a.conf"), contents: Data("one".utf8)),
            ConfigFile(path: path("sub/b.conf"), contents: Data("two".utf8)),
        ]) {}
        #expect(read("a.conf") == "one")
        #expect(read("sub/b.conf") == "two")
    }

    @Test func rollsBackWhenValidationFails() async throws {
        try Data("original".utf8).write(to: URL(fileURLWithPath: path("existing.conf")))

        await #expect(throws: MacServError.self) {
            try await ConfigTransaction.apply([
                ConfigFile(path: path("existing.conf"), contents: Data("broken".utf8)),
                ConfigFile(path: path("new.conf"), contents: Data("new".utf8)),
            ]) {
                throw MacServError("Syntax error on line 3")
            }
        }
        #expect(read("existing.conf") == "original")
        #expect(read("new.conf") == nil)
    }

    @Test func removedFilesComeBackWhenValidationFails() async throws {
        try Data("old site".utf8).write(to: URL(fileURLWithPath: path("old-site.conf")))

        await #expect(throws: MacServError.self) {
            try await ConfigTransaction.apply([], removing: [path("old-site.conf")]) {
                throw MacServError("Syntax error")
            }
        }
        #expect(read("old-site.conf") == "old site")

        try await ConfigTransaction.apply([], removing: [path("old-site.conf")]) {}
        #expect(read("old-site.conf") == nil)
    }
}

struct HomebrewInfoTests {
    @Test func parsesInstalledAndMissingFormulae() throws {
        let json = """
            {"formulae": [
              {"name": "httpd", "desc": "Apache HTTP server", "versions": {"stable": "2.4.65"},
               "installed": [{"version": "2.4.64"}], "outdated": true},
              {"name": "darkhttpd", "desc": "Small static webserver", "versions": {"stable": "1.17"},
               "installed": [], "outdated": false}
            ], "casks": []}
            """
        let formulae = try HomebrewInfo.parse(Data(json.utf8))
        #expect(formulae.count == 2)
        #expect(formulae[0] == HomebrewFormula(name: "httpd", summary: "Apache HTTP server",
                                               installedVersion: "2.4.64", latestVersion: "2.4.65", isOutdated: true))
        #expect(formulae[1].isInstalled == false)
    }
}
