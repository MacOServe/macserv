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
        #expect(text.contains("/Library/Application Support/MacServ/php/php/\(site.phpAccount).sock|fcgi://localhost"))
        var shared = site
        shared.phpIsolated = false
        #expect(ApacheConfigRenderer.siteContent(shared, paths: ApachePaths.homebrew(prefix: "/opt/homebrew")).joined().contains("php/php/fpm.sock"))

        var settings = ApacheSettings()
        settings.sites = [site, shared]
        #expect(settings.sitePools == [PHPSitePool(siteID: site.id, formula: "php", account: site.phpAccount)])
    }

    @Test func rendersPools() {
        let site = phpSite()
        let pool = PHPSitePool(siteID: site.id, formula: "php", account: site.phpAccount)
        let paths = PHPPaths.standard(formula: "php", homebrewPrefix: "/opt/homebrew")
        let text = PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, sitePools: [pool])
        #expect(text.contains("[www]\nuser = _www"))
        #expect(text.contains("[\(pool.name)]\nuser = \(site.phpAccount)\ngroup = \(site.phpAccount)"))
        #expect(text.contains(#"listen = "\#(PHPPaths.siteSocket(formula: "php", siteID: site.id))""#))
        // Only Apache's workers (and the website itself) may use a website's socket: not the
        // shared PHP, which runs as _www.
        #expect(text.contains("listen.owner = _www\nlisten.group = _www"))
        #expect(text.contains("listen.owner = \(site.phpAccount)\nlisten.group = \(SiteAccounts.apacheGroup)\nlisten.mode = 0660"))
        #expect(text.components(separatedBy: "listen.group = _www").count == 2)
        // Every pool gets the version's php.ini settings.
        #expect(text.components(separatedBy: "php_value[memory_limit] = 256M").count == 3)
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
        // Apache's group doesn't exist on every Mac that runs the tests; _www does.
        try Data(PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: paths, sitePools: pools, apacheGroup: "_www").utf8)
            .write(to: URL(fileURLWithPath: paths.fpmConfig))
        try Data(PHPConfigRenderer.extensionsIni(PHPVersionSettings()).utf8).write(to: URL(fileURLWithPath: paths.extensionsIni))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: paths.phpFPM)
        process.arguments = ["-t", "--fpm-config", paths.fpmConfig]
        process.environment = PHPConfigRenderer.environment(paths: paths)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
    }

    @Test func apacheWorkersUseApachesGroup() {
        let text = ApacheConfigRenderer.render(ApacheSettings(), paths: .homebrew(prefix: "/opt/homebrew"), moduleOrder: [])
        #expect(text.contains("User _www\n"))
        #expect(text.contains("Group \(SiteAccounts.apacheGroup)\n"))
        #expect(SiteAccounts.apacheGroup.hasPrefix("_ms"))
    }
}
