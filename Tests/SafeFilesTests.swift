import Darwin
import Foundation
import Testing

/// The helper's link-proof file operations, tried as you on a temporary folder.
@Suite(.serialized)
struct SafeFilesTests {
    private func temporaryFolder() throws -> String {
        // The real path: /var is itself a link to /private/var, which the safe walk refuses.
        // (Foundation's resolvingSymlinksInPath maps /private/var back to /var, so use realpath.)
        let resolved = try #require(realpath(NSTemporaryDirectory(), nil))
        defer { free(resolved) }
        let path = (String(cString: resolved) as NSString)
            .appendingPathComponent("safefiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func acl(_ path: String) -> String {
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED), let text = acl_to_text(acl, nil) else { return "" }
        defer { acl_free(UnsafeMutableRawPointer(acl)); acl_free(text) }
        return String(cString: text)
    }

    @Test func walkingRefusesLinks() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/real", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/real")
        let fd = try SafeFiles.openDirectory(root + "/real")
        close(fd)
        #expect(throws: (any Error).self) { _ = try SafeFiles.openDirectory(root + "/link") }
        #expect(throws: (any Error).self) { _ = try SafeFiles.openDirectory(root + "/link/inside", create: true) }
        #expect(!FileManager.default.fileExists(atPath: root + "/real/inside"))
    }

    @Test func makeDirectorySetsOwnerAndModeButNotThroughLinks() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try SafeFiles.makeDirectory(root + "/a/b", mode: 0o750, owner: getuid(), group: getgid())
        let attributes = try FileManager.default.attributesOfItem(atPath: root + "/a/b")
        #expect((attributes[.posixPermissions] as? Int) == 0o750)
        // A link where the folder should be is refused, and its target isn't changed.
        try FileManager.default.createDirectory(atPath: root + "/target", withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/target")
        try FileManager.default.createSymbolicLink(atPath: root + "/a/c", withDestinationPath: root + "/target")
        #expect(throws: (any Error).self) { try SafeFiles.makeDirectory(root + "/a/c", mode: 0o700, owner: getuid(), group: getgid()) }
        #expect((try FileManager.default.attributesOfItem(atPath: root + "/target")[.posixPermissions] as? Int) == 0o755)
    }

    @Test func removeTreeDeletesLinksNotWhatTheyPointAt() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let outside = root + "/outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: outside + "/keep.txt"))
        let tree = root + "/tree"
        try FileManager.default.createDirectory(atPath: tree + "/deep/er", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: tree + "/deep/er/file"))
        try FileManager.default.createSymbolicLink(atPath: tree + "/deep/escape", withDestinationPath: outside)
        try SafeFiles.removeTree(tree)
        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(FileManager.default.fileExists(atPath: outside + "/keep.txt"))
        try SafeFiles.removeTree(tree)   // already gone: fine
    }

    @Test func parentMustBeRootOnly() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        // A folder you own isn't root's.
        #expect(throws: (any Error).self) { try SafeFiles.checkParentIsRootOnly(root + "/file") }
        try SafeFiles.checkParentIsRootOnly("/Library/whatever")
    }

    @Test func writesOnlyInRootOnlyFolders() throws {
        // A folder you own isn't root's alone, so the helper's writer refuses it (as it would a
        // folder a service's account owns).
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(throws: MacServError.self) { try SafeFiles.writeFile(Data("x".utf8), to: root + "/a.conf", mode: 0o644) }
        #expect(!FileManager.default.fileExists(atPath: root + "/a.conf"))
    }

    @Test func namesThatLookLikeOptionsAreRefused() {
        #expect(throws: MacServError.self) { try ShareSpec.validate(name: "-r") }
        #expect(throws: MacServError.self) { try PrinterNames.validate("-E") }
    }

    @Test func accessEntriesThatLetOthersWriteCount() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        func check() throws -> Bool {
            let fd = try SafeFiles.openDirectory(root)
            defer { close(fd) }
            return SafeFiles.aclLetsOthersWrite(fd)
        }
        #expect(try !check())
        _ = try run("/bin/chmod", ["+a", "group:everyone deny delete", root])
        #expect(try !check())   // a deny entry gives nothing
        _ = try run("/bin/chmod", ["+a", "user:_www allow add_file", root])
        #expect(try check())
    }

    /// Entries go where chmod +a puts them: the folder's own before inherited ones.
    @Test func accessEntriesKeepTheirOrder() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let tree = root + "/share"
        try FileManager.default.createDirectory(atPath: tree + "/sub", withIntermediateDirectories: true)
        _ = try run("/bin/chmod", ["+a", "group:everyone deny delete", tree])
        _ = try run("/bin/chmod", ["+ai", "group:everyone deny delete", tree])   // an inherited one too
        // The old _www entry: Apache's group doesn't exist on every Mac that runs the tests.
        // Removing an entry for a group that doesn't exist is skipped, not an error.
        try AccessTree.apply(adding: [try AccessEntry(SiteAccounts.legacyWebServerReadEntry)],
                             removing: [try AccessEntry("group:_msnosuch0 allow read")], to: tree)
        let lines = acl(tree).split(separator: "\n").map(String.init)
        let mine = try #require(lines.firstIndex { $0.contains("_www") && $0.contains("allow") })
        let inherited = try #require(lines.firstIndex { $0.contains("inherited") })
        #expect(mine < inherited, "\(lines)")
    }

    @Test func accessEntriesParse() throws {
        let entry = try AccessEntry(SiteAccounts.webServerReadEntry)
        #expect(entry.kind == .group && entry.name == SiteAccounts.apacheGroup && entry.flags.count == 2)
        let legacy = try AccessEntry(SiteAccounts.legacyWebServerReadEntry)
        #expect(legacy.kind == .user && legacy.name == "_www" && legacy.permissions == entry.permissions)
        #expect(throws: (any Error).self) { try AccessEntry("user:_www deny read") }
        #expect(throws: (any Error).self) { try AccessEntry("user:_www allow fly") }
        #expect(throws: (any Error).self) { try AccessEntry("user:-x allow read") }
        #expect(throws: (any Error).self) { try AccessEntry("user:_www allow file_inherit") }
        for level in [ShareAccess.Level.readOnly, .readWrite] {
            #expect(throws: Never.self) { try AccessEntry(ShareAccess(kind: .group, name: "staff", level: level).entry(for: level)!) }
        }
        #expect(throws: Never.self) { try AccessEntry(SiteAccounts.adminEntry("someone")) }
    }

    @Test func accessTreeSkipsLinksAndAddsNoDuplicates() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let outside = root + "/outside.txt"
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        let tree = root + "/share"
        try FileManager.default.createDirectory(atPath: tree + "/sub", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: tree + "/sub/file.txt"))
        try FileManager.default.createSymbolicLink(atPath: tree + "/link", withDestinationPath: outside)
        try FileManager.default.linkItem(atPath: outside, toPath: tree + "/hardlink")

        let entry = try AccessEntry("user:\(NSUserName()) allow \(ShareAccess.readOnlyPermissions)")
        try AccessTree.apply(adding: [entry], removing: [], to: tree)
        try AccessTree.apply(adding: [entry], removing: [], to: tree)
        let me = NSUserName()
        func count(_ path: String) -> Int { acl(path).components(separatedBy: ":\(me):").count - 1 }
        #expect(count(tree) == 1)
        #expect(count(tree + "/sub") == 1 && acl(tree + "/sub").contains("inherited"))
        #expect(count(tree + "/sub/file.txt") == 1)
        // Neither a link nor a hard link reaches the file outside.
        #expect(count(outside) == 0)

        try AccessTree.apply(adding: [], removing: [entry], to: tree)
        #expect(count(tree) == 0 && count(tree + "/sub/file.txt") == 0)
    }
}

struct FullDiskAccessMessageTests {
    /// The app recognises the helper's refusal by this text, so it must stay in the message.
    @Test func adviceNamesTheHelper() {
        #expect(MSConstants.fullDiskAccessAdvice.contains("MacServHelper"))
        #expect(MSConstants.fullDiskAccessAdvice.contains("Settings › Helper"))
    }
}
