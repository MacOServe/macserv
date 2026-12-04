import Foundation
import Testing

private func run(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return output
}

struct BuiltInTests {
    @Test func parsesContentCacheStatus() throws {
        let status = try #require(ContentCacheStatus.parse(Data(#"{"name":"status","result":{"Activated":true,"Active":true,"CacheUsed":1500000000,"CacheFree":592201214976,"CacheLimit":50000000000,"CacheStatus":"OK"}}"#.utf8)))
        #expect(status.activated && status.active)
        #expect(status.used == 1_500_000_000 && status.limit == 50_000_000_000)
        // This Mac's real status parses too.
        #expect(ContentCacheStatus.parse(Data(try run("/usr/bin/AssetCacheManagerUtil", ["-j", "status"]).utf8)) != nil)
    }

    @Test func printers() throws {
        #expect(PrinterNames.parse(lpstat: "printer Office_Laser is idle.  enabled since Thu\nprinter Colour is idle.\nno system default destination") == ["Office_Laser", "Colour"])
        try PrinterNames.validate("Office_Laser")
        #expect(throws: MacServError.self) { try PrinterNames.validate("x; rm -rf /") }
        for name in PrinterNames.parse(lpstat: try run("/usr/bin/lpstat", ["-p"])) { try PrinterNames.validate(name) }
    }

    @Test func onlyKnownServices() {
        #expect(BuiltInService(rawValue: "remoteLogin")?.launchdJob?.label == "com.openssh.sshd")
        #expect(BuiltInService(rawValue: "com.apple.something") == nil)
    }
}
