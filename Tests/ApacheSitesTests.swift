import Foundation
import Testing

private func site(_ name: String = "www.example.com", port: Int = 80, address: String = "") -> WebSite {
    var site = WebSite()
    site.domainName = name
    site.port = port
    site.address = address
    site.documentRoot = "/Users/Shared/Sites/\(name)"
    return site
}

private let testPaths = ApachePaths(
    serverRoot: "/opt/homebrew/opt/httpd",
    mimeTypes: "/opt/homebrew/etc/httpd/mime.types",
    originalConfig: "/opt/homebrew/etc/httpd/original/httpd.conf",
    configDirectory: "/Library/Application Support/MacServ/apache",
    logsDirectory: "/Library/Logs/MacServ"
)

struct WebSiteValidationTests {
    @Test func acceptsATypicalSite() throws {
        var s = site()
        s.serverAliases = ["example.com", "*.example.com"]
        s.aliases = [.init(urlPath: "/images", folder: "/Users/Shared/Images")]
        s.redirects = [.init(urlPath: "/old", target: "https://example.org/new", permanent: true)]
        s.realms = [{ var r = WebSite.Realm(); r.browse = .selectedUsers; r.browseUsers = ["alice"]; return r }()]
        try s.validate(userNames: ["alice"])
    }

    @Test func rejectsInjectionAndBadValues() {
        var s = site("bad name")
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }

        s = site(); s.serverAliases = ["example.com\nInclude /etc/passwd"]
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }

        s = site(); s.aliases = [.init(urlPath: "/x\" evil", folder: "/tmp")]
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }

        s = site(); s.redirects = [.init(urlPath: "/old", target: "javascript:alert(1)")]
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }

        s = site(); s.realms = [{ var r = WebSite.Realm(); r.name = "Quote\"d"; return r }()]
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }

        s = site(); s.notFoundPage = "/../etc/passwd"
        #expect(throws: MacServError.self) { try s.validate(userNames: []) }
    }

    @Test func realmsMustReferToExistingUsers() {
        var s = site()
        s.realms = [{ var r = WebSite.Realm(); r.browse = .selectedUsers; r.browseUsers = ["ghost"]; return r }()]
        #expect(throws: MacServError.self) { try s.validate(userNames: ["alice"]) }
    }

    @Test func settingsRejectDuplicateSitesAndClashWithDefaultName() {
        var settings = ApacheSettings()
        settings.sites = [site(), site()]
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.sites = [site(), site(port: 8080)]
        #expect(throws: Never.self) { try settings.validate() }

        settings.sites = [site(settings.serverName)]
        #expect(throws: MacServError.self) { try settings.validate() }
    }

    @Test func sitesSwitchOnTheModulesTheyNeed() {
        var settings = ApacheSettings()
        var s = site()
        s.webDAV = true
        s.cgiExecution = true
        s.realms = [WebSite.Realm()]
        settings.sites = [s]
        settings.enabledModules = ApacheSettings.requiredModules
        let modules = settings.effectiveModules
        for name in ["dav", "dav_fs", "cgid", "auth_basic", "authn_file", "authz_user"] {
            #expect(modules.contains(name), "\(name)")
        }
        settings.processingModel = .prefork
        #expect(settings.effectiveModules.contains("cgi"))

        settings.sites[0].isEnabled = false
        #expect(!settings.effectiveModules.contains("dav"))
    }
}

struct ApacheSitesRendererTests {
    @Test func listenCoversSitePortsWithoutDuplicates() {
        var settings = ApacheSettings()
        settings.listen = [.init(port: 80)]
        settings.sites = [site("a.example.com"), site("b.example.com", port: 8080), site("c.example.com", address: "127.0.0.1")]
        // 127.0.0.1:80 is already covered by "Listen 80".
        #expect(ApacheConfigRenderer.listenDirectives(settings) == ["80", "8080"])
    }

    /// Names ending in .localhost resolve to ::1 first, so a "this Mac only" website must listen there too.
    @Test func thisMacOnlyListensOnIPv6Too() {
        var settings = ApacheSettings()
        settings.listen = []
        settings.sites = [site("a.localhost", port: 8080, address: "127.0.0.1")]
        #expect(ApacheConfigRenderer.listenDirectives(settings) == ["127.0.0.1:8080", "[::1]:8080"])
        #expect(settings.sites[0].virtualHostAddress == "127.0.0.1:8080 [::1]:8080")
        #expect(site("b.example.com", address: "10.0.0.5").virtualHostAddress == "10.0.0.5:80")
    }

    @Test func defaultSiteComesFirstForEachSiteAddress() {
        var settings = ApacheSettings()
        settings.sites = [site("a.example.com"), site("b.example.com"), site("c.example.com", port: 8080)]
        #expect(ApacheConfigRenderer.defaultVirtualHostAddresses(settings) == ["*:80", "*:8080"])
        let text = ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: [])
        let defaultHost = text.range(of: "<VirtualHost *:80>\n    ServerName localhost\n    Include \"\(testPaths.defaultSiteConfig)\"")
        let include = text.range(of: "IncludeOptional \"\(testPaths.sitesDirectory)/*.conf\"")
        #expect(defaultHost != nil && include != nil && defaultHost!.lowerBound < include!.lowerBound)
    }

    /// A realm on the default website covering "/" used to ask for a password on every website,
    /// because the default website's settings were also the main server's, which they inherit.
    @Test func defaultWebsiteIsOnlyEverAVirtualHost() {
        var settings = ApacheSettings()
        settings.defaultSite.realms = [WebSite.Realm()]
        for sites in [[], [site("a.example.com", port: 8080)]] {
            settings.sites = sites
            let text = ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: [])
            let include = "Include \"\(testPaths.defaultSiteConfig)\""
            // Only ever inside a <VirtualHost>, indented.
            #expect(!text.contains("\n" + include))
            #expect(text.contains("<VirtualHost *:80>\n    ServerName localhost\n    " + include))
            #expect(text.contains("<VirtualHost *:8080>") == !sites.isEmpty)
        }
        settings.sites = []
        settings.listen = [.init(address: "", port: 80), .init(address: "192.168.1.2", port: 80), .init(address: "192.168.1.2", port: 81)]
        #expect(ApacheConfigRenderer.defaultVirtualHostAddresses(settings) == ["*:80", "192.168.1.2:81"])
    }

    @Test func localNetworkOnlyNarrowsEverythingElse() {
        var s = site()
        #expect(!ApacheConfigRenderer.renderSite(s, paths: testPaths).contains("Require ip"))
        s.localNetworkOnly = true
        s.realms = [WebSite.Realm()]
        let text = ApacheConfigRenderer.renderSite(s, paths: testPaths)
        let rule = text.range(of: "AuthMerging And\n        Require ip 127.0.0.0/8 ::1 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16")
        // After the realms, so it narrows them rather than being replaced by them.
        let realm = text.range(of: "AuthName")
        #expect(rule != nil && realm != nil && realm!.lowerBound < rule!.lowerBound)
    }

    @Test func rendersSiteFeatures() {
        var s = site()
        s.serverAliases = ["example.com"]
        s.folderListing = true
        s.webDAV = true
        s.cgiExecution = true
        s.notFoundPage = "/404.html"
        s.aliases = [.init(urlPath: "/images", folder: "/Users/Shared/Images")]
        s.redirects = [.init(urlPath: "/old", target: "https://example.org/", permanent: false)]
        let text = ApacheConfigRenderer.renderSite(s, paths: testPaths)
        #expect(text.contains("<VirtualHost *:80>"))
        #expect(text.contains("ServerAlias example.com"))
        #expect(text.contains("Options FollowSymLinks Indexes ExecCGI"))
        #expect(text.contains("Dav On"))
        // WebDAV clients must see the folder itself, not its index page.
        #expect(text.contains("DirectoryIndex disabled"))
        #expect(!ApacheConfigRenderer.renderSite(site(), paths: testPaths).contains("DirectoryIndex disabled"))
        #expect(text.contains("ErrorDocument 404 /404.html"))
        #expect(text.contains(#"Alias "/images" "/Users/Shared/Images""#))
        #expect(text.contains(#"Redirect temp "/old" "https://example.org/""#))
        #expect(text.contains("apache-www.example.com-access.log"))
    }

    @Test func realmSeparatesBrowsingFromAuthoring() {
        var realm = WebSite.Realm()
        realm.name = "Team"
        realm.urlPath = "/team"
        realm.browse = .selectedUsers
        realm.browseUsers = ["bob"]
        realm.author = .selectedUsers
        realm.authorUsers = ["alice"]
        let lines = ApacheConfigRenderer.renderRealm(realm, usersFile: "/x/users")
        #expect(lines.contains("        Require user alice bob"))   // authors can browse too
        #expect(lines.contains("        Require user alice"))
        #expect(lines.contains("    <LimitExcept \(ApacheConfigRenderer.browseMethods)>"))

        realm.browse = .everyone
        realm.author = .nobody
        let open = ApacheConfigRenderer.renderRealm(realm, usersFile: "/x/users")
        #expect(open.contains("        Require all granted"))
        #expect(open.contains("        Require all denied"))
    }

    /// Several websites using every feature, checked by the real Apache when it's installed.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/httpd/bin/httpd")))
    func installedApacheAcceptsSites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-sites-\(UUID().uuidString)").path
        for folder in ["www", "a", "b", "images", "run"] {
            try FileManager.default.createDirectory(atPath: "\(directory)/\(folder)", withIntermediateDirectories: true)
        }
        var paths = ApachePaths.homebrew(prefix: "/opt/homebrew")
        paths.configDirectory = directory
        paths.logsDirectory = directory

        var settings = ApacheSettings()
        settings.documentRoot = "\(directory)/www"
        // The default website can use every website feature too.
        settings.defaultSite.webDAV = true
        settings.defaultSite.serverAliases = ["www.localhost"]
        settings.defaultSite.aliases = [.init(urlPath: "/shared", folder: "\(directory)/images")]
        settings.defaultSite.realms = [{ var r = WebSite.Realm(); r.urlPath = "/private"; return r }()]
        settings.webUsers = [WebUser(name: "alice", passwordHash: "$2y$10$abcdefghijklmnopqrstuuMNOPQRSTUVWXYZ0123456789abcdefgh")]
        var a = site("a.example.com")
        a.documentRoot = "\(directory)/a"
        a.serverAliases = ["*.a.example.com"]
        a.webDAV = true
        a.folderListing = true
        a.cgiExecution = true
        a.serverSideIncludes = true
        a.allowOverrides = true
        a.notFoundPage = "/404.html"
        a.aliases = [.init(urlPath: "/images", folder: "\(directory)/images")]
        a.redirects = [.init(urlPath: "/old", target: "https://example.org/", permanent: true)]
        a.realms = [{ var r = WebSite.Realm(); r.browse = .everyone; r.author = .selectedUsers; r.authorUsers = ["alice"]; return r }()]
        a.localNetworkOnly = true
        var b = site("b.example.com", port: 8081, address: "127.0.0.1")
        b.documentRoot = "\(directory)/b"
        b.phpVersion = "php@8.4"
        settings.defaultSite.phpVersion = "php"
        b.accessLog = false
        b.errorLog = false
        settings.sites = [a, b]
        try settings.validate()

        let order = ApacheModuleCatalog.loadOrder(fromConfig: (try? String(contentsOfFile: paths.originalConfig, encoding: .utf8)) ?? "")
        for model in ApacheSettings.ProcessingModel.allCases {
            settings.processingModel = model
            try Data(ApacheConfigRenderer.render(settings, paths: paths, moduleOrder: order, group: "_www").utf8)
                .write(to: URL(fileURLWithPath: paths.mainConfig))
            try Data(ApacheConfigRenderer.renderDefaultSite(settings.defaultSite, paths: paths).utf8)
                .write(to: URL(fileURLWithPath: paths.defaultSiteConfig))
            try FileManager.default.createDirectory(atPath: paths.sitesDirectory, withIntermediateDirectories: true)
            for (path, text) in ApacheConfigRenderer.siteFiles(settings, paths: paths) {
                try Data(text.utf8).write(to: URL(fileURLWithPath: path))
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: paths.httpd)
            process.arguments = ["-t", "-f", paths.mainConfig]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(model): \(output)")
        }
    }
}

struct WebUserTests {
    @Test func deletingAUserTakesThemOutOfEveryRealm() throws {
        var settings = ApacheSettings()
        settings.webUsers = [
            WebUser(name: "tester", passwordHash: "$2y$10$x"),
            WebUser(name: "alice", passwordHash: "$2y$10$y"),
        ]
        var realm = WebSite.Realm()
        realm.browse = .selectedUsers
        realm.browseUsers = ["tester", "alice"]
        realm.author = .selectedUsers
        realm.authorUsers = ["tester"]
        settings.defaultSite.realms = [realm]
        var other = WebSite()
        other.domainName = "a.example.com"
        other.realms = [realm]
        settings.sites = [other]
        #expect(settings.realmCount(forUser: "tester") == 2)

        settings.removeWebUser(named: "tester")
        #expect(settings.webUsers.map(\.name) == ["alice"])
        #expect(settings.realmCount(forUser: "tester") == 0)
        #expect(settings.defaultSite.realms[0].browseUsers == ["alice"])
        #expect(settings.defaultSite.realms[0].authorUsers.isEmpty)
        try settings.defaultSite.validate(userNames: ["alice"])
    }

    @Test func unusedRealmListsDontBlockSaving() throws {
        var site = WebSite()
        site.domainName = "a.example.com"
        var realm = WebSite.Realm()
        realm.browse = .anyUser
        realm.browseUsers = ["ghost"]   // left over from when it was "Selected users"
        realm.author = .nobody
        realm.authorUsers = ["ghost"]
        site.realms = [realm]
        try site.validate(userNames: [])
        #expect(!ApacheConfigRenderer.renderRealm(realm, usersFile: "/x").joined().contains("ghost"))
    }
}

struct AddressEditTests {
    @Test func addressesLeadToTheirWebsite() {
        var settings = ApacheSettings()
        var a = WebSite()
        a.domainName = "test.example"
        a.serverAliases = ["www.test.example"]
        a.https = true
        a.certificateID = UUID()
        var b = WebSite()
        b.domainName = "other.example"
        b.port = 8080
        settings.sites = [a, b]
        #expect(settings.websiteID(for: URL(string: "http://test.example/")!) == a.id)
        #expect(settings.websiteID(for: URL(string: "https://www.test.example/")!) == a.id)
        #expect(settings.websiteID(for: URL(string: "http://other.example:8080/")!) == b.id)
        // Wrong port, unknown names and localhost belong to the default website.
        #expect(settings.websiteID(for: URL(string: "http://other.example/")!) == settings.defaultSite.id)
        #expect(settings.websiteID(for: URL(string: "http://localhost/")!) == settings.defaultSite.id)
        #expect(settings.websiteID(for: URL(string: "https://localhost/")!) == settings.defaultSite.id)
    }
}

/// Apache runs as _www unless a specific address needs a port only root may bind there.
struct ApacheWithoutRootTests {
    @Test func runsAsWwwOnEveryAddress() {
        var settings = ApacheSettings()
        settings.listen = [.init(port: 80), .init(address: "127.0.0.1", port: 8080)]
        settings.sites = [site("a.example.com"), site("b.example.com", port: 8081, address: "192.168.1.10")]
        #expect(ApacheConfigRenderer.rootListens(settings).isEmpty)
        #expect(!ApacheConfigRenderer.needsRoot(settings))
        let text = ApacheConfigRenderer.render(settings, paths: .homebrew(prefix: "/opt/homebrew"), moduleOrder: [])
        #expect(!text.contains("\nUser _www"))
        #expect(text.contains("DefaultRuntimeDir"))
    }

    @Test func specificAddressOnLowPortNeedsRoot() {
        var settings = ApacheSettings()
        settings.listen = [.init(port: 8080)]
        settings.sites = [site("a.example.com", address: "192.168.1.10")]
        #expect(ApacheConfigRenderer.rootListens(settings) == ["192.168.1.10:80"])
        let text = ApacheConfigRenderer.render(settings, paths: .homebrew(prefix: "/opt/homebrew"), moduleOrder: [])
        #expect(text.contains("User _www"))
        #expect(text.contains("Group \(SiteAccounts.apacheGroup)"))

        settings.listen = [.init(address: "::1", port: 443)]
        settings.sites = []
        #expect(ApacheConfigRenderer.rootListens(settings) == ["[::1]:443"])
    }

    @Test func specificAddressCoveredByEveryAddressDoesNot() {
        // Listen 80 on every address makes 192.168.1.10:80 redundant, so it isn't bound on its own.
        var settings = ApacheSettings()
        settings.listen = [.init(port: 80)]
        settings.sites = [site("a.example.com", address: "192.168.1.10")]
        #expect(ApacheConfigRenderer.rootListens(settings).isEmpty)
    }

    @Test func logFilesAreMacServLogs() throws {
        var settings = ApacheSettings()
        var quiet = site("quiet.example.com")
        quiet.accessLog = false
        quiet.errorLog = false
        settings.sites = [site("a.example.com"), quiet]
        let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")
        let files = ApacheConfigRenderer.logFiles(settings, paths: paths)
        #expect(files.contains(paths.errorLog))
        #expect(files.contains(paths.siteAccessLog(settings.sites[0])))
        #expect(!files.contains(paths.siteAccessLog(quiet)))
        #expect(Set(files).count == files.count)
        // The helper accepts every one of them.
        var spec = DaemonSpec(label: "com.macserv.service.web", programArguments: ["/opt/homebrew/opt/httpd/bin/httpd"])
        spec.userName = "_www"
        spec.logFiles = files
        try spec.validate()
    }
}

struct ApacheSiteHeadersTests {
    @Test func corsAndCachingBecomeHeaders() {
        var site = WebSite()
        site.domainName = "api.localhost"
        let plain = ApacheConfigRenderer.siteContent(site, paths: testPaths).joined(separator: "\n")
        #expect(!plain.contains("Access-Control") && !plain.contains("Cache-Control"))

        site.cors = true
        site.browserCache = .never
        let text = ApacheConfigRenderer.siteContent(site, paths: testPaths).joined(separator: "\n")
        #expect(text.contains("Header always set Access-Control-Allow-Origin \"*\""))
        #expect(text.contains("Header always set Cache-Control \"no-store\""))
        #expect(text.contains("<IfModule headers_module>"))

        site.cors = false
        site.browserCache = .day
        #expect(ApacheConfigRenderer.siteContent(site, paths: testPaths).joined(separator: "\n").contains("max-age=86400"))
    }

    @Test func oldWebsitesDecodeWithoutTheNewOptions() throws {
        let site = try JSONDecoder().decode(WebSite.self, from: Data(#"{"domainName": "a.example.com"}"#.utf8))
        #expect(!site.cors && site.browserCache == .normal)
    }
}
