import Foundation
import Testing

struct CachingTests {
    private let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")

    @Test func defaultsCompressAndLetBrowsersCache() throws {
        // Settings saved before caching existed get the defaults.
        let settings = try JSONDecoder().decode(ApacheSettings.self, from: Data("{}".utf8))
        #expect(settings.caching.compression)
        #expect(settings.caching.browserCaching)
        #expect(!settings.caching.serverCache)
        #expect(settings.effectiveModules.isSuperset(of: ["filter", "deflate", "brotli", "expires"]))
        #expect(!settings.effectiveModules.contains("cache_disk"))
    }

    @Test func rendersEachPart() {
        var caching = CachingSettings()
        caching.browserLifetime = .month
        caching.serverCache = true
        caching.pageLifetime = .minute
        let text = ApacheConfigRenderer.cachingLines(caching, paths: paths).joined(separator: "\n")
        #expect(text.contains("AddOutputFilterByType BROTLI_COMPRESS;DEFLATE text/html"))
        #expect(!text.contains("image/jpeg text"))       // images aren't recompressed
        #expect(text.contains(#"ExpiresByType image/png "access plus 2592000 seconds""#))
        #expect(!text.contains("ExpiresByType text/html"))
        #expect(text.contains(#"CacheRoot "\#(paths.cacheDirectory)""#))
        #expect(text.contains("CacheQuickHandler off"))
        #expect(text.contains("CacheDefaultExpire 60"))
        #expect(text.contains(#"SetEnvIf Cookie "." no-cache"#))

        caching = CachingSettings()
        caching.compression = false
        caching.browserCaching = false
        #expect(ApacheConfigRenderer.cachingLines(caching, paths: paths).isEmpty)

        caching.serverCacheLimitMB = 1
        var settings = ApacheSettings()
        settings.caching = caching
        #expect(throws: MacServError.self) { try settings.validate() }
    }

    @Test func websitesCanOptOut() {
        var site = WebSite()
        site.domainName = "a.example.com"
        #expect(!ApacheConfigRenderer.siteContent(site, paths: paths).contains("    CacheDisable /"))
        site.useServerCache = false
        #expect(ApacheConfigRenderer.siteContent(site, paths: paths).contains("    CacheDisable /"))
    }

    /// Every caching option, with every processing model, checked by the real Apache.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/httpd/bin/httpd")))
    func installedApacheAcceptsCaching() throws {
        let folder = "/tmp/macserv-cache-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder + "/www", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var testPaths = paths
        testPaths.configDirectory = folder
        testPaths.logsDirectory = folder
        try FileManager.default.createDirectory(atPath: testPaths.runDirectory, withIntermediateDirectories: true)
        var settings = ApacheSettings()
        settings.defaultSite.documentRoot = folder + "/www"
        settings.defaultSite.useServerCache = false
        settings.caching.serverCache = true
        let order = ApacheModuleCatalog.loadOrder(fromConfig: (try? String(contentsOfFile: testPaths.originalConfig, encoding: .utf8)) ?? "")
        for model in ApacheSettings.ProcessingModel.allCases {
            settings.processingModel = model
            try Data(ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: order, group: "_www").utf8)
                .write(to: URL(fileURLWithPath: testPaths.mainConfig))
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
            #expect(process.terminationStatus == 0, "\(model): \(output)")
        }
    }
}
