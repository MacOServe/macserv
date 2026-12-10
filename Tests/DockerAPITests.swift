import Foundation
import Testing

struct DockerAPITests {
    @Test func launchAgent() throws {
        let agent = DockerAPI.agent(socktainer: "/opt/homebrew/opt/socktainer/bin/socktainer", home: "/Users/sam")
        #expect(agent["Label"] as? String == "com.macserv.socktainer")
        #expect(agent["ProgramArguments"] as? [String] == ["/opt/homebrew/opt/socktainer/bin/socktainer", "--volume-sync", "fsync"])
        #expect(agent["KeepAlive"] as? Bool == true && agent["RunAtLoad"] as? Bool == true)
        #expect(agent["StandardErrorPath"] as? String == "/Users/sam/Library/Logs/MacServ/socktainer.log")
        #expect(DockerAPI.socketPath(home: "/Users/sam") == "/Users/sam/.socktainer/container.sock")
        #expect(DockerAPI.agentPath(home: "/Users/sam") == "/Users/sam/Library/LaunchAgents/com.macserv.socktainer.plist")

        // launchd's own checker accepts it.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("socktainer-\(UUID().uuidString).plist").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: URL(fileURLWithPath: path))
        let lint = Process()
        lint.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        lint.arguments = ["-lint", path]
        try lint.run()
        lint.waitUntilExit()
        #expect(lint.terminationStatus == 0)
    }

    /// The real socktainer accepts the options MacServ starts it with.
    @Test func socktainerAcceptsTheOptions() throws {
        let socktainer = "/opt/homebrew/opt/socktainer/bin/socktainer"
        guard FileManager.default.isExecutableFile(atPath: socktainer) else { print("SKIP: no socktainer"); return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: socktainer)
        process.arguments = ["--volume-sync", "fsync", "--help"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
        #expect(output.contains("--volume-sync"))
    }
}
