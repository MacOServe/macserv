import Foundation
import Testing

struct FileSharingSpecTests {
    @Test func validatesShares() throws {
        var spec = ShareSpec(name: "Projects", path: "/Users/Shared/Projects", guestAccess: true, timeMachine: true)
        try spec.validate()
        #expect(spec.addArguments() == ["-a", "/Users/Shared/Projects", "-S", "Projects", "-n", "Projects", "-s", "001",
                                        "-g", "001", "-R", "0", "-E", "0"])
        spec.readOnly = true
        spec.encrypted = true
        #expect(spec.editArguments() == ["-e", "Projects", "-s", "001", "-g", "001", "-R", "1", "-E", "1"])

        for bad in ["", "a/b", "x\"y", " leading", String(repeating: "x", count: 81), "two\nlines"] {
            #expect(throws: MacServError.self, "\(bad)") { try ShareSpec.validate(name: bad) }
        }
        for bad in ["/System/Library", "/etc", "/Users/../etc", "relative", "/private/var/db"] {
            #expect(throws: MacServError.self, "\(bad)") { try ShareSpec.validate(path: bad) }
        }
        try ShareSpec.validate(path: "/Volumes/Backup/TimeMachine")
    }

    @Test func validatesServerSettings() throws {
        try SMBServerSettings(netBIOSName: "MACSERVER", workgroup: "WORKGROUP", serverDescription: "Office server").validate()
        #expect(throws: MacServError.self) { try SMBServerSettings(netBIOSName: "WAY-TOO-LONG-NAME-HERE", workgroup: "W").validate() }
        #expect(throws: MacServError.self) { try SMBServerSettings(netBIOSName: "A B", workgroup: "W").validate() }
        #expect(throws: MacServError.self) { try SMBServerSettings(netBIOSName: "A", workgroup: "W", serverDescription: "x\ny").validate() }
    }

    @Test func accessEntries() throws {
        let bob = ShareAccess(kind: .user, name: "bob", level: .readWrite)
        try bob.validate()
        #expect(bob.entry(for: .readOnly) == "user:bob allow \(ShareAccess.readOnlyPermissions)")
        #expect(bob.entry(for: .none) == nil)
        #expect(throws: MacServError.self) { try ShareAccess(kind: .user, name: "root", level: .readOnly).validate() }
        #expect(throws: MacServError.self) { try ShareAccess(kind: .group, name: "wheel", level: .readOnly).validate() }
        #expect(throws: MacServError.self) { try ShareAccess(kind: .user, name: "bob allow everything", level: .readOnly).validate() }

        let parsed = ShareAccess.parse(lsOutput: """
            drwxr-xr-x+ 3 me  staff  96 Dec  2 16:30 /Users/Shared/Projects
             0: group:staff allow list,add_file,search,delete,add_subdirectory,delete_child,readattr,writeattr,file_inherit,directory_inherit
             1: user:bob allow list,search,readattr,readextattr,readsecurity,file_inherit,directory_inherit
             2: user:eve deny delete
            """)
        #expect(parsed == [ShareAccess(kind: .group, name: "staff", level: .readWrite), ShareAccess(kind: .user, name: "bob", level: .readOnly)])
    }

    @Test func parsesShareList() {
        let json = #"{"Alex Doe’s Public Folder":{"path":"\/Users\/alex\/Public","smb_guest_access":1,"smb_name":"Alex Doe’s Public Folder","smb_read_only":0,"smb_sealed":0,"smb_shared":1},"Old":{"path":"\/Users\/x","smb_shared":0}}"#
        let shares = ShareInfo.parseList(Data(json.utf8))
        #expect(shares.map(\.name) == ["Alex Doe’s Public Folder"])
        #expect(shares.first?.guestAccess == true && shares.first?.readOnly == false)
    }

    /// The helper's ACL steps (as root on a share); here as you on your own scratch folder.
    /// Running them twice must leave one entry, not two.
    @Test func accessRoundTripOnARealFolder() throws {
        // The real path: /var is a link to /private/var, and the helper's walk refuses links.
        let temporary = try #require(realpath(NSTemporaryDirectory(), nil))
        defer { free(temporary) }
        let folder = (String(cString: temporary) as NSString).appendingPathComponent("macserv-acl-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(atPath: folder + "/sub", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/sub/file.txt"))
        defer { try? FileManager.default.removeItem(atPath: folder) }

        func run(_ executable: String, _ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return output
        }
        // The same steps as FileSharingService.setShareAccess.
        func apply(_ access: ShareAccess) throws {
            let removing = try [ShareAccess.Level.readOnly, .readWrite].compactMap(access.entry(for:)).map(AccessEntry.init)
            let adding = try access.entry(for: access.level).map { [try AccessEntry($0)] } ?? []
            try AccessTree.apply(adding: adding, removing: removing, to: folder)
        }
        func current(_ path: String) throws -> [ShareAccess] { ShareAccess.parse(lsOutput: try run("/bin/ls", ["-lde", path])) }

        // An entry MacServ didn't make must survive everything below.
        _ = try run("/bin/chmod", ["+a", "group:everyone deny delete", folder])

        var staff = ShareAccess(kind: .group, name: "staff", level: .readWrite)
        try apply(staff)
        try apply(staff)
        #expect(try current(folder).contains(staff))
        #expect(try run("/bin/ls", ["-lde", folder]).components(separatedBy: "group:staff").count == 2)
        #expect(try run("/bin/ls", ["-lde", folder + "/sub/file.txt"]).contains("group:staff inherited allow"))

        staff.level = .readOnly
        try apply(staff)
        #expect(try current(folder).first { $0.name == "staff" }?.level == .readOnly)
        #expect(try current(folder + "/sub").first { $0.name == "staff" }?.level == .readOnly)

        staff.level = .none
        try apply(staff)
        #expect(try current(folder).isEmpty)
        #expect(try !run("/bin/ls", ["-lde", folder + "/sub/file.txt"]).contains("group:staff"))
        #expect(try run("/bin/ls", ["-lde", folder]).contains("group:everyone deny delete"))
    }
}
