import Foundation
import Testing

struct MigrationTests {
    static let passphrase = "correct horse battery"

    /// A folder of its own for each test, removed afterwards.
    final class Scratch {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("migration-\(UUID().uuidString)")
        init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
        func file(_ name: String, _ data: Data? = nil) -> URL {
            let file = url.appendingPathComponent(name)
            if let data { try? data.write(to: file) }
            return file
        }
    }

    static func encrypted(_ plain: Data, in scratch: Scratch, chunkSize: Int = 64) throws -> URL {
        let input = scratch.file("plain", plain), output = scratch.file("export")
        try ExportCrypto.encrypt(input, to: output, passphrase: passphrase, iterations: 1000, chunkSize: chunkSize)
        return output
    }

    static func decrypt(_ file: URL, in scratch: Scratch, passphrase: String = passphrase) throws -> Data {
        let output = scratch.file("decrypted-\(UUID().uuidString)")
        try ExportCrypto.decrypt(file, to: output, passphrase: passphrase)
        return try Data(contentsOf: output)
    }

    @Test(arguments: [0, 1, 63, 64, 65, 640, 1000])
    func roundTrip(size: Int) throws {
        let scratch = Scratch()
        let plain = Data((0..<size).map { UInt8($0 % 251) })
        let file = try Self.encrypted(plain, in: scratch)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.prefix(8) == Data("MSEXPORT".utf8))
        // Encrypted: the plain bytes don't appear.
        if size >= 64 { #expect(bytes.range(of: plain.prefix(32)) == nil) }
        let back = try Self.decrypt(file, in: scratch)
        #expect(back == plain)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func wrongPassphrase() throws {
        let scratch = Scratch()
        let file = try Self.encrypted(Data(repeating: 7, count: 300), in: scratch)
        #expect(throws: MacServError.self) { _ = try Self.decrypt(file, in: scratch, passphrase: "not the passphrase") }
        // Nothing half-decrypted is left behind.
        let left = try FileManager.default.contentsOfDirectory(atPath: scratch.url.path).filter { $0.hasPrefix("decrypted") }
        #expect(left.isEmpty)
    }

    @Test func tamperingIsCaught() throws {
        let scratch = Scratch()
        let original = try Data(contentsOf: try Self.encrypted(Data(repeating: 1, count: 300), in: scratch))
        let header = 8 + 1 + 4 + 4 + 16 + 8
        let record = 5 + 64 + 16

        // A changed byte in the second chunk.
        var changed = original
        changed[header + record + 10] ^= 0xFF
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("changed", changed), in: scratch) }

        // Cut short: the last chunk removed.
        let cut = original.prefix(original.count - (5 + 300 % 64 + 16))
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("cut", cut), in: scratch) }

        // Two chunks swapped.
        var swapped = original
        let first = original[header ..< header + record], second = original[header + record ..< header + 2 * record]
        swapped.replaceSubrange(header ..< header + 2 * record, with: second + first)
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("swapped", swapped), in: scratch) }

        // Extra data after the end.
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("extra", original + Data([0])), in: scratch) }

        // A changed header (fewer iterations).
        var weaker = original
        weaker[12] ^= 0x01
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("weaker", weaker), in: scratch) }

        // Not an export at all.
        #expect(throws: MacServError.self) { _ = try Self.decrypt(scratch.file("other", Data("hello".utf8)), in: scratch) }
    }

    @Test func shortPassphraseRefused() {
        let scratch = Scratch()
        #expect(throws: MacServError.self) {
            try ExportCrypto.encrypt(scratch.file("a", Data([1])), to: scratch.file("b"), passphrase: "short", iterations: 1000)
        }
    }

    @Test func foldersToExport() {
        var site = WebSite(), nested = WebSite(), standard = WebSite()
        site.documentRoot = "/Users/Shared/Sites/www.example.com/"
        nested.documentRoot = "/Users/Shared/Sites/www.example.com/blog"
        standard.documentRoot = ApacheSettings.defaultDocumentRoot
        var app = InstalledApp()
        app.folder = "/Users/Shared/Apps/photos.example.com"
        app.dataFolder = "/Users/Shared/Apps/photos.example.com"
        let folders = MigrationPlan.folders(sites: [site, nested, standard], apps: [app], defaultDocumentRoot: ApacheSettings.defaultDocumentRoot)
        let paths = folders.map(\.path), archives = folders.map(\.archive)
        #expect(paths == ["/Users/Shared/Apps/photos.example.com", "/Users/Shared/Sites/www.example.com"])
        #expect(archives == ["folders/0.tar", "folders/1.tar"])
    }

    @Test func webSettingsForImport() {
        var settings = ApacheSettings()
        var secure = WebSite(), protected = WebSite(), plain = WebSite()
        secure.domainName = "www.example.com"
        secure.https = true
        secure.certificateID = UUID()
        secure.redirectToHTTPS = true
        protected.domainName = "private.example.com"
        #if SIGN_IN
        protected.signIn = SignInRule()
        #endif
        plain.domainName = "plain.example.com"
        settings.sites = [secure, protected, plain]
        let prepared = MigrationPlan.prepareWeb(settings)
        #expect(prepared.needHTTPS == ["www.example.com"])
        let sites = prepared.settings.sites
        #expect(sites[0].https == false && sites[0].certificateID == nil && sites[0].redirectToHTTPS == false)
        #if SIGN_IN
        #expect(prepared.switchedOff == ["private.example.com"])
        #expect(sites[1].signIn == nil && sites[1].isEnabled == false)
        #endif
        #expect(sites[2] == plain)
    }

    @Test func rules() {
        #expect(MigrationPlan.refusal(sites: [], apps: [], containers: []) == nil)
        #expect(MigrationPlan.refusal(sites: [WebSite()], apps: [], containers: []) != nil)
        #expect(MigrationPlan.canRestore(folder: "/x", contents: nil))
        #expect(MigrationPlan.canRestore(folder: "/x", contents: [".DS_Store"]))
        #expect(!MigrationPlan.canRestore(folder: "/x", contents: ["index.html"]))
        #expect(MigrationPlan.isSafeMember("2026-12-11-030000"))
        #expect(!MigrationPlan.isSafeMember("../etc"))
        #expect(!MigrationPlan.isSafeMember("/etc/passwd"))
        #expect(!MigrationPlan.isSafeMember("a//b"))
        let date = ISO8601DateFormatter().date(from: "2026-12-11T10:00:00Z")!
        let name = MigrationPlan.fileName(macName: "Studio/Mac", date: date)
        #expect(name == "MacServ export 2026-12-11 StudioMac.macserv-export")
        // Every settings file is either imported, imported later, or left out with a reason.
        let known = MigrationPlan.importedSettings.union(MigrationPlan.laterSettings).union(MigrationPlan.leftOut.keys)
        #expect(known.isSuperset(of: ["apache", "php", "mariadb", "postgresql", "valkey", "mail", "container-defaults",
                                      "containers", "apps", "tasks", "backups", "certificates", "dashboard", "signin", "power-schedule"]))
    }

    @Test func manifestRoundTrip() throws {
        var manifest = ExportManifest()
        manifest.services = ["apache"]
        manifest.shares = [.init(spec: ShareSpec(name: "Office", path: "/Users/Shared/Office"), access: [ShareAccess(kind: .user, name: "sam", level: .readWrite)])]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(ExportManifest.self, from: encoder.encode(manifest))
        #expect(back.services == manifest.services && back.shares == manifest.shares)
    }
}
