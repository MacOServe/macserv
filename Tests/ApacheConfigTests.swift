import Foundation
import Testing

struct ApacheSettingsTests {
    @Test func defaultsAreValid() throws {
        try ApacheSettings().validate()
    }

    @Test func rejectsInjectionThroughTextFields() {
        var settings = ApacheSettings()
        settings.serverName = "example.com\nLoadModule evil_module /tmp/evil.so"
        #expect(throws: MacServError.self) { try settings.validate() }

        settings = ApacheSettings()
        settings.documentRoot = "/Library/Web\"Server"
        #expect(throws: MacServError.self) { try settings.validate() }

        settings = ApacheSettings()
        settings.serverAdmin = "me@example.com\" evil"
        #expect(throws: MacServError.self) { try settings.validate() }

        settings = ApacheSettings()
        settings.defaultSite.directoryIndex = ["index.html", "x\ny"]
        #expect(throws: MacServError.self) { try settings.validate() }
    }

    @Test func rejectsBadPortsAndDuplicates() {
        var settings = ApacheSettings()
        settings.listen = [.init(port: 0)]
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.listen = [.init(port: 80), .init(port: 80)]
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.listen = [.init(address: "not-an-ip", port: 80)]
        #expect(throws: MacServError.self) { try settings.validate() }

        settings.listen = [.init(address: "127.0.0.1", port: 80), .init(address: "::1", port: 80)]
        #expect(throws: Never.self) { try settings.validate() }
    }

    @Test func requiredModulesCantBeTurnedOff() {
        var settings = ApacheSettings()
        settings.enabledModules.remove("authz_core")
        #expect(throws: MacServError.self) { try settings.validate() }
    }

    @Test func oldSettingsFilesStillLoad() throws {
        // Stage 1 kept the default website's settings as separate fields.
        let json = #"{"serverName": "www.example.com", "documentRoot": "/Users/Shared/Web", "allowFolderListing": true, "listen": [{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "address": "", "port": 8080}]}"#
        let settings = try JSONDecoder().decode(ApacheSettings.self, from: Data(json.utf8))
        #expect(settings.serverName == "www.example.com")
        #expect(settings.defaultSite.documentRoot == "/Users/Shared/Web")
        #expect(settings.defaultSite.folderListing)

        // …and the new format round-trips.
        let reloaded = try JSONDecoder().decode(ApacheSettings.self, from: JSONEncoder().encode(settings))
        #expect(reloaded == settings)
        #expect(settings.listen.map(\.port) == [8080])
        #expect(settings.maxSimultaneousConnections == ApacheSettings().maxSimultaneousConnections)
    }
}

struct ApacheConfigRendererTests {
    private let paths = ApachePaths(
        serverRoot: "/opt/homebrew/opt/httpd",
        mimeTypes: "/opt/homebrew/etc/httpd/mime.types",
        originalConfig: "/opt/homebrew/etc/httpd/original/httpd.conf",
        configDirectory: "/Library/Application Support/MacServ/apache",
        logsDirectory: "/Library/Logs/MacServ"
    )

    @Test func rendersListenAndProcessingModelFirst() {
        var settings = ApacheSettings()
        settings.listen = [.init(port: 80), .init(address: "::1", port: 8080)]
        let text = ApacheConfigRenderer.render(settings, paths: paths, moduleOrder: [])
        #expect(text.contains("Listen 80\n"))
        #expect(text.contains("Listen [::1]:8080\n"))
        let firstModule = text.split(separator: "\n").first { $0.hasPrefix("LoadModule") }
        #expect(firstModule == #"LoadModule mpm_event_module "/opt/homebrew/opt/httpd/lib/httpd/modules/mod_mpm_event.so""#)
    }

    @Test func modulesFollowTheSampleConfigOrder() {
        let order = ApacheModuleCatalog.loadOrder(fromConfig: """
            #LoadModule mpm_event_module lib/httpd/modules/mod_mpm_event.so
            LoadModule proxy_module lib/httpd/modules/mod_proxy.so
            #LoadModule lbmethod_byrequests_module lib/httpd/modules/mod_lbmethod_byrequests.so
            LoadModule unixd_module lib/httpd/modules/mod_unixd.so
            """)
        #expect(order == ["proxy", "lbmethod_byrequests", "unixd"])
        let ordered = ApacheConfigRenderer.orderedModules(["unixd", "lbmethod_byrequests", "proxy", "zzz_extra"], order: order)
        #expect(ordered == ["proxy", "lbmethod_byrequests", "unixd", "zzz_extra"])
    }

    @Test func sizesThreadedProcessLimits() {
        var settings = ApacheSettings()
        settings.maxSimultaneousConnections = 500
        #expect(ApacheConfigRenderer.processLimits(settings).contains("ServerLimit 20"))
        #expect(ApacheConfigRenderer.processLimits(settings).contains("MaxRequestWorkers 500"))

        settings.maxSimultaneousConnections = 30
        #expect(ApacheConfigRenderer.processLimits(settings).contains("MaxRequestWorkers 50"))

        settings.maxSimultaneousConnections = 10
        #expect(ApacheConfigRenderer.processLimits(settings) == ["StartServers 1", "ServerLimit 1", "ThreadsPerChild 10", "MaxRequestWorkers 10"])
    }

    /// Feeds the generated configuration to the real Apache's syntax check, when Homebrew's httpd is installed.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/httpd/bin/httpd")))
    func installedApacheAcceptsGeneratedConfig() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-apache-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory + "/www", withIntermediateDirectories: true)

        var testPaths = ApachePaths.homebrew(prefix: "/opt/homebrew")
        testPaths.configDirectory = directory
        testPaths.logsDirectory = directory
        try FileManager.default.createDirectory(atPath: testPaths.runDirectory, withIntermediateDirectories: true)
        let available = ApacheModuleCatalog.available(inDirectory: testPaths.modulesDirectory)
        let order = ApacheModuleCatalog.loadOrder(
            fromConfig: (try? String(contentsOfFile: testPaths.originalConfig, encoding: .utf8)) ?? ""
        )

        for model in ApacheSettings.ProcessingModel.allCases {
            var settings = ApacheSettings()
            settings.documentRoot = directory + "/www"
            settings.processingModel = model
            // Turn on every module too, to check the load order copes with dependencies.
            for modules in [ApacheSettings.defaultModules, Set(available)] {
                settings.enabledModules = modules
                if model != .prefork { settings.enabledModules.remove("cgi") }
                let text = ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: order, group: "_www")
                try Data(text.utf8).write(to: URL(fileURLWithPath: testPaths.mainConfig))
                try Data(ApacheConfigRenderer.renderDefaultSite(settings.defaultSite, paths: testPaths).utf8)
                    .write(to: URL(fileURLWithPath: testPaths.defaultSiteConfig))

                let process = Process()
                process.executableURL = URL(fileURLWithPath: testPaths.httpd)
                process.arguments = ["-t", "-f", testPaths.mainConfig]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                #expect(process.terminationStatus == 0, "\(model) with \(modules.count) modules: \(output)")
            }
        }
    }
}
