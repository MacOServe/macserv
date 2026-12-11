import Foundation
import Testing

struct PHPSettingsTests {
    @Test func versionIDs() {
        #expect(PHPVersionID.isValid("php"))
        #expect(PHPVersionID.isValid("php@8.4"))
        for bad in ["php@8", "php@8.4; rm", "PHP", "php@../x", "node", "php@8.4\n"] {
            #expect(!PHPVersionID.isValid(bad), "\(bad)")
        }
        #expect(PHPVersionID.slug("php@8.4") == "php84")
        #expect(PHPVersionID.title("php", fullVersion: "8.6.0") == "PHP 8.6 (current)")
        #expect(PHPVersionID.title("php@8.3", fullVersion: "8.3.37") == "PHP 8.3")
        #expect(PHPPaths.socket(for: "php@8.4") == "/Library/Application Support/MacServ/php/php84/_www/fpm.sock")
        // Unix sockets have a 104-byte path limit.
        #expect(PHPPaths.socket(for: "php@10.10").utf8.count < 104)
    }

    @Test func validation() throws {
        try PHPSettings().validate()

        var settings = PHPSettings()
        settings.versions = []
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.versions = [PHPVersionSettings(formula: "php@8.4"), PHPVersionSettings(formula: "php@8.4")]
        #expect(throws: MacServError.self) { try settings.validate() }

        var version = PHPVersionSettings()
        version.timezone = "Mars/Olympus"
        #expect(throws: MacServError.self) { try version.validate() }
        version = PHPVersionSettings()
        version.extensions = ["evil\nextension=/tmp/x"]
        #expect(throws: MacServError.self) { try version.validate() }
        version = PHPVersionSettings()
        version.memoryLimitMB = 0
        #expect(throws: MacServError.self) { try version.validate() }
    }

    @Test func rendersPoolAndExtensions() {
        var version = PHPVersionSettings(formula: "php@8.4")
        version.memoryLimitMB = 512
        version.opcache = false
        version.timezone = "Europe/London"
        version.extensions = ["redis", "xdebug"]
        let paths = PHPPaths.standard(formula: "php@8.4", homebrewPrefix: "/opt/homebrew")
        let text = PHPConfigRenderer.fpmConfig(version, paths: paths, account: "_www")
        #expect(text.contains(#"listen = "/Library/Application Support/MacServ/php/php84/_www/fpm.sock""#))
        #expect(text.contains(#"pid = "/Library/Application Support/MacServ/php/php84/_www/php-fpm.pid""#))
        // It runs as its account already: nothing only root could do.
        #expect(!text.contains("user =") && !text.contains("group =") && !text.contains("listen.owner"))
        #expect(text.contains("php_value[memory_limit] = 512M"))
        #expect(text.contains("php_admin_flag[opcache.enable] = off"))
        #expect(text.contains(#"php_admin_value[date.timezone] = "Europe/London""#))
        #expect(text.contains("error_log = /dev/stderr"))
        let ini = PHPConfigRenderer.extensionsIni(version)
        #expect(ini.contains("\nextension=redis\n"))
        #expect(ini.contains("\nzend_extension=xdebug\n"))
        #expect(PHPConfigRenderer.environment(paths: paths)["PHP_INI_SCAN_DIR"] == ":/Library/Application Support/MacServ/php/php84/conf.d")
    }

    @Test func oldSettingsLoad() throws {
        let settings = try JSONDecoder().decode(PHPSettings.self, from: Data(#"{"versions": [{"formula": "php@8.3"}]}"#.utf8))
        #expect(settings.versions.first?.formula == "php@8.3")
        #expect(settings.versions.first?.memoryLimitMB == 256)
        // Websites saved before PHP existed have no PHP.
        let site = try JSONDecoder().decode(WebSite.self, from: Data(#"{"domainName": "a.example.com"}"#.utf8))
        #expect(site.phpVersion.isEmpty)
    }

    @Test func websitesHandPHPToTheirVersion() {
        var site = WebSite()
        site.domainName = "a.example.com"
        site.documentRoot = "/Users/Shared/a"
        #expect(!site.requiredModules(processingModel: .event).contains("proxy_fcgi"))
        site.phpVersion = "php@8.4"
        #expect(site.requiredModules(processingModel: .event).isSuperset(of: ["proxy", "proxy_fcgi"]))
        let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")
        let text = ApacheConfigRenderer.renderSite(site, paths: paths)
        #expect(text.contains(#"SetHandler "proxy:unix:/Library/Application Support/MacServ/php/php84/_www/fpm.sock|fcgi://localhost""#))

        site.phpVersion = "php@8.4 evil"
        #expect(throws: MacServError.self) { try site.validate(userNames: []) }
    }

    /// The generated pool, checked by the installed PHP-FPM (with paths moved somewhere writable).
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/php/sbin/php-fpm")))
    func installedPHPFPMAcceptsConfig() async throws {
        let directory = "/tmp/macserv-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory + "/conf.d", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        var paths = PHPPaths.standard(formula: "php", homebrewPrefix: "/opt/homebrew")
        paths.directory = directory
        paths.logsDirectory = directory
        var version = PHPVersionSettings()
        version.displayErrors = true
        version.opcache = false
        try FileManager.default.createDirectory(atPath: paths.runDirectory(account: "_www"), withIntermediateDirectories: true)
        try Data(PHPConfigRenderer.fpmConfig(version, paths: paths, account: "_www").utf8).write(to: URL(fileURLWithPath: paths.fpmConfig))
        try Data(PHPConfigRenderer.extensionsIni(version).utf8).write(to: URL(fileURLWithPath: paths.extensionsIni))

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
}
