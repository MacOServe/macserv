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

    @Test func rootJobsOnlyGetHarmlessEnvironment() throws {
        var spec = spec()
        spec.environment = ["PHP_INI_SCAN_DIR": ":/Library/Application Support/MacServ/php"]
        try spec.validate()
        for key in ["PATH", "HOME", "BASH_ENV", "PERL5OPT", "NODE_OPTIONS", "LD_PRELOAD", "PYTHONPATH"] {
            spec.environment = [key: "/tmp/x"]
            #expect(throws: MacServError.self) { try spec.validate() }
        }
        // A job running as a service account may have its own HOME and PATH, but still nothing
        // that loads other code.
        spec.userName = "_ms1a2b3c4d"
        spec.environment = ["HOME": "/Library/MacServ/apps/x", "PATH": "/usr/bin:/bin"]
        try spec.validate()
        spec.environment = ["RUBYOPT": "-r/tmp/x"]
        #expect(throws: MacServError.self) { try spec.validate() }
    }

    @Test func rejectsPrivilegedGroups() throws {
        var spec = spec()
        spec.userName = "_www"
        for group in ["wheel", "admin", "staff"] {
            spec.groupName = group
            #expect(throws: MacServError.self) { try spec.validate() }
        }
        spec.groupName = "_www"
        try spec.validate()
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
    @Test(arguments: [
        "/etc/passwd.log",
        "/Library/Logs/MacServ/../x.log",
        "/Library/Logs/MacServ/sub/x.log",
        "/Library/Logs/MacServ/x.txt",
        "/Library/Logs/MacServ/.hidden.log",
        "relative.log",
    ])
    func rejectsOtherLogFiles(path: String) {
        var spec = DaemonSpec(label: "com.macserv.service.web", programArguments: ["/opt/homebrew/opt/httpd/bin/httpd"])
        spec.logFiles = [path]
        #expect(throws: MacServError.self) { try spec.validate() }
    }

    @Test func onlyCertificateKeysAreShared() {
        let root = MSConstants.rootConfigDirectory + "/certificates"
        #expect(PathPolicy.isCertificateKey("\(root)/fallback/key.pem"))
        #expect(PathPolicy.isCertificateKey("\(root)/3B9E2F71-6C4D-4A85-B0E7-91D2C5A8F346/key.pem"))
        for path in ["\(root)/fallback/cert.pem", "\(root)/../apache/key.pem", "\(root)/a/b/key.pem",
                     "\(root)/key.pem", "/etc/key.pem", "\(root)/./key.pem", "\(root)/x/key.pem/"] {
            #expect(!PathPolicy.isCertificateKey(path), "\(path)")
        }
    }

    @Test func onlyServiceAccountsGetFiles() throws {
        for name in ["_www", "_mysql", "_postgres", "_ms1a2b3c4d"] {
            try PathPolicy.checkOwner(name)
            try PathPolicy.checkGroup(name)
        }
        try PathPolicy.checkGroup("admin")
        for name in ["root", "admin", "wheel", "nathan", "_ms1a2b3c4", "_sshd"] {
            #expect(throws: MacServError.self) { try PathPolicy.checkOwner(name) }
        }
        for name in ["wheel", "staff", "_sshd"] {
            #expect(throws: MacServError.self) { try PathPolicy.checkGroup(name) }
        }
    }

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
