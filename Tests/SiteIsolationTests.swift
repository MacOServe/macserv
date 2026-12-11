import Foundation
import Testing

struct SiteIsolationTests {
    private func phpSite(_ folder: String = "/Users/Shared/Sites/blog") -> WebSite {
        var site = WebSite()
        site.domainName = "blog.example.com"
        site.documentRoot = folder
        site.phpVersion = "php"
        site.phpIsolated = true
        return site
    }

    @Test func accountsAndFolders() throws {
        let id = try #require(UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000"))
        #expect(SiteAccounts.name(for: id) == "_ms1a2b3c4d")
        try SiteAccounts.validate(name: "_ms1a2b3c4d")
        for bad in ["_ms1a2b", "root", "_ms1a2b3c4d; rm", "_MS1A2B3C4D"] {
            #expect(throws: MacServError.self, "\(bad)") { try SiteAccounts.validate(name: bad) }
        }
        try SiteAccounts.validate(folder: "/Users/Shared/Sites/blog")
        try SiteAccounts.validate(folder: "/opt/homebrew/var/www/blog")
        for bad in ["/Users/Shared", "/Users/alex", "/Library/WebServer", "/etc", "/Users/../etc"] {
            #expect(throws: MacServError.self, "\(bad)") { try SiteAccounts.validate(folder: bad) }
        }
        #expect(throws: MacServError.self) { try self.phpSite("/Library/WebServer/Documents").validate(userNames: []) }
        try phpSite().validate(userNames: [])
    }

    @Test func apacheUsesTheWebsitesOwnSocket() {
        let site = phpSite()
        let text = ApacheConfigRenderer.siteContent(site, paths: ApachePaths.homebrew(prefix: "/opt/homebrew")).joined(separator: "\n")
        #expect(text.contains("/Library/Application Support/MacServ/php/php/\(site.phpAccount)/fpm.sock|fcgi://localhost"))
        var shared = site
        shared.phpIsolated = false
        #expect(ApacheConfigRenderer.siteContent(shared, paths: ApachePaths.homebrew(prefix: "/opt/homebrew")).joined().contains("php/php/_www/fpm.sock"))

        var settings = ApacheSettings()
        settings.sites = [site, shared]
        #expect(settings.sitePools == [PHPSitePool(siteID: site.id, formula: "php", account: site.phpAccount)])
    }

    @Test func rendersPools() {
        let site = phpSite()
        let pool = PHPSitePool(siteID: site.id, formula: "php", account: site.phpAccount)
        let paths = PHPPaths.standard(formula: "php", homebrewPrefix: "/opt/homebrew")
        // One PHP-FPM per account: the shared one and the website's, each with one pool.
        #expect(PHPConfigRenderer.accounts(sitePools: [pool]) == ["_www", site.phpAccount])
        let shared = PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, account: "_www")
        let own = PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, account: site.phpAccount)
        #expect(shared.contains("[www]\n") && !shared.contains(pool.name))
        #expect(own.contains("[\(pool.name)]\n") && !own.contains("[www]"))
        #expect(own.contains(#"listen = "\#(PHPPaths.siteSocket(formula: "php", siteID: site.id))""#))
        #expect(paths.fpmConfig(account: site.phpAccount) == "/Library/Application Support/MacServ/php/php/php-fpm-\(site.phpAccount).conf")
        // Each gets the version's php.ini settings.
        #expect(own.contains("php_value[memory_limit] = 256M") && shared.contains("php_value[memory_limit] = 256M"))
        // launchd runs each as its account.
        #expect(PHPPaths.jobLabel(formula: "php@8.4", account: site.phpAccount) == "com.macserv.service.php84-\(site.phpAccount.dropFirst())-fpm")
        #expect(PHPPaths.jobLabel(formula: "php@8.4", account: "_www") == "com.macserv.service.php84-fpm")
        // Unix sockets have a 104-byte path limit.
        #expect(PHPPaths.siteSocket(formula: "php@10.10", siteID: site.id).utf8.count < 104)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/php/sbin/php-fpm")))
    func installedPHPFPMAcceptsSitePools() throws {
        let directory = "/tmp/macserv-pools-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: directory + "/conf.d", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        var paths = PHPPaths.standard(formula: "php", homebrewPrefix: "/opt/homebrew")
        paths.directory = directory
        paths.logsDirectory = directory
        // php-fpm -t checks each pool's account and same-named group exist, as website accounts have.
        let pools = [PHPSitePool(siteID: UUID(), formula: "php", account: "nobody"),
                     PHPSitePool(siteID: UUID(), formula: "php", account: "_www")]
        let account = pools[0].account
        try FileManager.default.createDirectory(atPath: paths.runDirectory(account: account), withIntermediateDirectories: true)
        try Data(PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, account: account).utf8).write(to: URL(fileURLWithPath: paths.fpmConfig(account: account)))
        try Data(PHPConfigRenderer.extensionsIni(PHPVersionSettings()).utf8).write(to: URL(fileURLWithPath: paths.extensionsIni))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: paths.phpFPM)
        process.arguments = ["-t", "--fpm-config", paths.fpmConfig(account: account)]
        process.environment = PHPConfigRenderer.environment(paths: paths)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
    }

    /// PHP-FPM started as an ordinary account (as launchd now starts it) with the generated
    /// configuration opens its socket with the right mode, with no root rights at all.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/php/sbin/php-fpm")),
          .timeLimit(.minutes(1)))
    func phpFPMRunsWithoutRoot() async throws {
        let directory = "/tmp/msfpm-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: directory + "/conf.d", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        var paths = PHPPaths.standard(formula: "php", homebrewPrefix: "/opt/homebrew")
        paths.directory = directory
        paths.logsDirectory = directory
        let account = "_www"
        try FileManager.default.createDirectory(atPath: paths.runDirectory(account: account), withIntermediateDirectories: true)
        try Data(PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, account: account).utf8).write(to: URL(fileURLWithPath: paths.fpmConfig))
        try Data(PHPConfigRenderer.extensionsIni(PHPVersionSettings()).utf8).write(to: URL(fileURLWithPath: paths.extensionsIni))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: paths.phpFPM)
        process.arguments = ["--nodaemonize", "--fpm-config", paths.fpmConfig]
        process.environment = PHPConfigRenderer.environment(paths: paths)
        // A file rather than a pipe, so nothing blocks waiting for it.
        let log = directory + "/output.log"
        FileManager.default.createFile(atPath: log, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: log))
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        var socketMode: Int?
        for _ in 0..<50 where socketMode == nil {
            try await Task.sleep(for: .milliseconds(100))
            socketMode = (try? FileManager.default.attributesOfItem(atPath: paths.socket(account: account)))?[.posixPermissions] as? Int
        }
        let running = process.isRunning
        let wrotePid = FileManager.default.fileExists(atPath: paths.pidFile(account: account))
        process.terminate()
        for _ in 0..<50 where process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        let output = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        #expect(running, "\(output)")
        #expect(socketMode == 0o660, "\(output)")
        #expect(wrotePid, "\(output)")
        // Its own messages go to standard error, which launchd sends to the job's log.
        #expect(output.contains("ready to handle connections") || output.isEmpty || output.contains("NOTICE"), "\(output)")
    }

    /// Apache's workers have Apache's group, which the shared PHP (also _www) doesn't, so only
    /// Apache can use websites' sockets and read their folders.
    @Test func apacheWorkersUseApachesGroup() {
        var settings = ApacheSettings()
        // Run as _www by launchd: the group is the job's.
        #expect(!ApacheConfigRenderer.render(settings, paths: .homebrew(prefix: "/opt/homebrew"), moduleOrder: []).contains("\nGroup "))
        // Root, for one address on a low port: the workers switch to _www and Apache's group.
        settings.listen = [.init(address: "127.0.0.1", port: 80)]
        let text = ApacheConfigRenderer.render(settings, paths: .homebrew(prefix: "/opt/homebrew"), moduleOrder: [])
        #expect(text.contains("User _www\n"))
        #expect(text.contains("Group \(SiteAccounts.apacheGroup)\n"))
        #expect(SiteAccounts.apacheGroup.hasPrefix("_ms"))
    }
}
