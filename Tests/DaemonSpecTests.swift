import Foundation
import Testing

struct DaemonSpecTests {
    private func spec(_ program: String = "/opt/homebrew/opt/httpd/bin/httpd") -> DaemonSpec {
        DaemonSpec(label: "com.macserv.service.web", programArguments: [program, "-DFOREGROUND"])
    }

    @Test func acceptsHomebrewProgram() throws {
        try spec().validate()
    }

    @Test(arguments: [
        "com.apple.evil",
        "com.macserv.service.",
        "com.macserv.service.Web",
        "com.macserv.service.a..b",
        "com.macserv.service.x/../y",
        "com.macserv.helper",
    ])
    func rejectsBadLabels(label: String) {
        #expect(throws: MacServError.self) { try DaemonSpec.validate(label: label) }
    }

    @Test(arguments: [
        "relative/bin/tool",
        "/opt/homebrew/../../bin/sh",
        "/tmp/evil",
        "/Users/someone/bin/tool",
        "/opt/homebrew//bin/tool",
    ])
    func rejectsBadPrograms(program: String) {
        #expect(throws: MacServError.self) { try spec(program).validate() }
    }

    @Test func rejectsDyldEnvironment() {
        var spec = spec()
        spec.environment = ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]
        #expect(throws: MacServError.self) { try spec.validate() }
    }

    @Test func rejectsOddUserNames() {
        var spec = spec()
        spec.userName = "root; rm -rf /"
        #expect(throws: MacServError.self) { try spec.validate() }
    }

    @Test func plistHasLogsAndUser() throws {
        var spec = spec()
        spec.userName = "_www"
        let plist = try #require(
            PropertyListSerialization.propertyList(from: spec.plistData(), format: nil) as? [String: Any]
        )
        #expect(plist["Label"] as? String == "com.macserv.service.web")
        #expect(plist["StandardOutPath"] as? String == "/Library/Logs/MacServ/com.macserv.service.web.log")
        #expect(plist["UserName"] as? String == "_www")
        #expect(plist["ProgramArguments"] as? [String] == ["/opt/homebrew/opt/httpd/bin/httpd", "-DFOREGROUND"])
    }
}

struct PathPolicyTests {
    @Test func allowsFilesInsideTheConfigArea() throws {
        try PathPolicy.checkWritable("/Library/Application Support/MacServ/apache/site.conf")
    }

    @Test(arguments: [
        "/Library/Application Support/MacServ",
        "/Library/Application Support/MacServEvil/x.conf",
        "/Library/Application Support/MacServ/../../LaunchDaemons/x.plist",
        "/Library/Application Support/MacServ/./x.conf",
        "/etc/sudoers",
        "relative/path",
        "/Library/Application Support/MacServ/dir/",
    ])
    func rejectsOtherPaths(path: String) {
        #expect(throws: MacServError.self) { try PathPolicy.checkWritable(path) }
    }
}

struct DaemonStatusTests {
    @Test func parsesRunningService() {
        let output = """
            system/com.macserv.service.web = {
            \tactive count = 1
            \tpath = /Library/LaunchDaemons/com.macserv.service.web.plist
            \tstate = running
            \tenvironment = {
            \t\tstate = nested-value-to-ignore
            \t}
            \tpid = 4242
            \tlast exit code = (never exited)
            }
            """
        let status = DaemonStatus.parse(launchctlOutput: output, launchctlExitCode: 0, plistExists: true)
        #expect(status == DaemonStatus(state: .running, pid: 4242, lastExitStatus: "(never exited)"))
    }

    @Test func parsesCrashedService() {
        let output = "system/x = {\n\tstate = not running\n\tlast exit code = 1\n}"
        let status = DaemonStatus.parse(launchctlOutput: output, launchctlExitCode: 0, plistExists: true)
        #expect(status.state == .loaded)
        #expect(status.lastExitStatus == "1")
    }

    @Test func notLoaded() {
        #expect(DaemonStatus.parse(launchctlOutput: "", launchctlExitCode: 113, plistExists: true).state == .stopped)
        #expect(DaemonStatus.parse(launchctlOutput: "", launchctlExitCode: 113, plistExists: false).state == .notInstalled)
    }
}
