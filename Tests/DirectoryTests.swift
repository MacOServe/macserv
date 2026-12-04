import Foundation
import Testing

struct DirectoryTests {
    @Test func validatesNames() throws {
        try DirectorySpec.validate(shortName: "alex")
        try DirectorySpec.validate(shortName: "design-team")
        for bad in ["", "Alex", "1alex", "root", "admin", "com.macserv.users", "a b", String(repeating: "a", count: 32), "alex;rm"] {
            #expect(throws: MacServError.self, "\(bad)") { try DirectorySpec.validate(shortName: bad) }
        }
        try DirectorySpec.validate(fullName: "Alex Morgan")
        #expect(throws: MacServError.self) { try DirectorySpec.validate(fullName: "") }
        #expect(throws: MacServError.self) { try DirectorySpec.validate(fullName: "a\nb") }
        #expect(throws: MacServError.self) { try DirectorySpec.validate(password: "short") }
        try DirectorySpec.validate(password: "long enough password")
    }

    /// Reads this Mac's real accounts, the way the app does.
    @Test func readsRealAccounts() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dscl")
        process.arguments = ["-plist", ".", "-readall", "/Users", "RecordName", "RealName", "UniqueID", "UserShell"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let users = DirectoryListing.users(data)
        #expect(users.contains { $0.shortName == NSUserName() })
        #expect(!users.contains { $0.shortName.hasPrefix("_") || $0.uid < 500 })
    }

    @Test func parsesGroups() {
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><array>
            <dict><key>dsAttrTypeStandard:RecordName</key><array><string>design</string></array>
                  <key>dsAttrTypeStandard:RealName</key><array><string>Design Team</string></array>
                  <key>dsAttrTypeStandard:PrimaryGroupID</key><array><string>502</string></array>
                  <key>dsAttrTypeStandard:GroupMembership</key><array><string>alex</string><string>sam</string></array>
                  <key>dsAttrTypeStandard:Comment</key><array><string>Managed by MacServ</string></array></dict>
            <dict><key>dsAttrTypeStandard:RecordName</key><array><string>staff</string></array>
                  <key>dsAttrTypeStandard:PrimaryGroupID</key><array><string>20</string></array></dict>
            </array></plist>
            """
        let groups = DirectoryListing.groups(Data(plist.utf8))
        #expect(groups.map(\.name) == ["design", "staff"])
        #expect(groups[0].isManaged && groups[0].members == ["alex", "sam"] && groups[0].fullName == "Design Team")
        #expect(!groups[1].isManaged && groups[1].members.isEmpty)
    }
}
