#if !SYSTEM_SERVICES
import Foundation
import Testing

struct CaddyfileTests {
    private func site(_ root: String, port: Int, domain: String = "", listing: Bool = false, on: Bool = true) -> WebSite {
        var site = WebSite()
        site.documentRoot = root
        site.port = port
        site.domainName = domain
        site.folderListing = listing
        site.isEnabled = on
        return site
    }

    @Test func noSitesIsJustTheGlobalOptions() {
        #expect(CaddyfileRenderer.render(sites: []) == "{\n\tadmin off\n\tauto_https off\n}\n")
    }

    @Test func eachEnabledSiteGetsItsOwnBlock() {
        let text = CaddyfileRenderer.render(sites: [site("/a", port: 8080, listing: true), site("/b", port: 8081, domain: "b.local"), site("/c", port: 8082, on: false)])
        #expect(text.contains("http://:8080 {\n\tencode zstd gzip\n\troot * \"/a\"\n\tfile_server browse\n}"))
        #expect(text.contains("http://b.local:8081 {\n\tencode zstd gzip\n\troot * \"/b\"\n\tfile_server\n}"))
        #expect(!text.contains("8082"))
    }

    @Test func aWebsiteForThisMacOnlyIsBoundToIt() {
        var local = site("/a", port: 8080)
        local.address = "127.0.0.1"
        #expect(CaddyfileRenderer.render(sites: [local]).contains("http://:8080 {\n\tbind 127.0.0.1 ::1\n\tencode zstd gzip\n\troot * \"/a\""))
        local.address = "1.2.3.4\n}\nevil"   // anything but an address is ignored
        #expect(!CaddyfileRenderer.render(sites: [local]).contains("bind"))
    }

    @Test func anHTTPSWebsiteGetsAnInternalCertificate() {
        var secure = site("/a", port: 8443)
        secure.https = true
        secure.address = "127.0.0.1"
        let text = CaddyfileRenderer.render(sites: [secure], localName: "studio.local")
        #expect(text.contains("skip_install_trust"))
        #expect(!text.contains("auto_https off"))
        #expect(text.contains("https://localhost:8443, https://127.0.0.1:8443 {\n\tbind 127.0.0.1 ::1\n\ttls internal"))
        #expect(!text.contains("studio.local"))   // only for a website shared on the network
        secure.address = ""
        #expect(CaddyfileRenderer.render(sites: [secure], localName: "studio.local").contains("https://studio.local:8443"))
        #expect(!CaddyfileRenderer.render(sites: [secure], localName: "x\n}").contains("x\n}"))
    }

    @Test func aProxyWebsiteForwardsAndHasNoFolder() {
        var proxy = WebSite()
        proxy.port = 8081
        proxy.proxyTarget = "http://localhost:3000"
        let text = CaddyfileRenderer.render(sites: [proxy])
        #expect(text.contains("http://:8081 {\n\tencode zstd gzip\n\treverse_proxy http://localhost:3000\n}"))
        #expect(!text.contains("root *"))
    }

    @Test func proxyTargetsAreTidiedAndCheckedAndNothingElseGetsThrough() {
        #expect(CaddyfileRenderer.normalizedTarget("3000") == "http://localhost:3000")
        #expect(CaddyfileRenderer.normalizedTarget(" localhost:5173 ") == "http://localhost:5173")
        #expect(CaddyfileRenderer.normalizedTarget("https://example.com") == "https://example.com")
        #expect(CaddyfileRenderer.normalizedTarget("http://127.0.0.1:99999") == nil)
        #expect(CaddyfileRenderer.normalizedTarget("ftp://x") == nil)
        #expect(CaddyfileRenderer.normalizedTarget("http://a/b?c") == nil)
        #expect(CaddyfileRenderer.normalizedTarget("localhost\n}\nevil") == nil)
        #expect(CaddyfileRenderer.normalizedTarget("") == nil)
        var bad = WebSite()
        bad.proxyTarget = "x y {"
        #expect(CaddyfileRenderer.render(sites: [bad]).contains("503"))
    }

    private let goodHash = "$2a$14$" + String(repeating: "a", count: 53)

    @Test func aWebsiteWithAPasswordAsksForIt() {
        let protected = site("/a", port: 8080)
        let text = CaddyfileRenderer.render(sites: [protected], logins: [protected.id: SiteLogin(user: "ann", hash: goodHash)])
        #expect(text.contains("basic_auth {\n\t\tann \(goodHash)\n\t}\n\tencode zstd gzip\n\troot *"))
    }

    @Test func aDamagedLoginNeverLeavesTheWebsiteOpenOrInjectsAnything() {
        let protected = site("/a", port: 8080)
        for login in [SiteLogin(user: "ann\n}", hash: goodHash), SiteLogin(user: "ann", hash: "plain secret"), SiteLogin(user: "", hash: goodHash)] {
            let text = CaddyfileRenderer.render(sites: [protected], logins: [protected.id: login])
            #expect(text.contains("503"))
            #expect(!text.contains("file_server"))
            #expect(!text.contains("basic_auth"))
        }
    }

    @Test func aHostNameIsUsedAndCheckedBeforeItReachesTheFile() {
        let named = site("/a", port: 8080, domain: "myapp.localhost")
        #expect(CaddyfileRenderer.render(sites: [named]).contains("http://myapp.localhost:8080 {"))
        var secure = named
        secure.https = true
        #expect(CaddyfileRenderer.render(sites: [secure]).contains("https://localhost:8080, https://127.0.0.1:8080, https://myapp.localhost:8080 {"))
        let bad = site("/a", port: 8080, domain: "x.test {\n\tevil")
        #expect(CaddyfileRenderer.render(sites: [bad]).contains("http://:8080 {"))
        #expect(!CaddyfileRenderer.render(sites: [bad]).contains("evil"))
    }

    @Test func redirectsAndANotFoundPageAreWritten() {
        var page = site("/a", port: 8080)
        page.notFoundPage = "404.html"
        var redirect = WebSite.Redirect()
        redirect.urlPath = "/old/*"
        redirect.target = "https://example.com/new"
        redirect.permanent = false
        page.redirects = [redirect]
        let text = CaddyfileRenderer.render(sites: [page])
        #expect(text.contains("redir \"/old/*\" \"https://example.com/new\" temporary"))
        #expect(text.contains("handle_errors {\n\t\t@missing expression {err.status_code} == 404\n\t\trewrite @missing \"/404.html\"\n\t\tfile_server\n\t}"))
        #expect(text.contains("redir") && text.range(of: "redir")!.lowerBound < text.range(of: "file_server\n")!.lowerBound)
    }

    @Test func badRedirectsAndPagesAreLeftOutRatherThanWritten() {
        var page = site("/a", port: 8080)
        page.notFoundPage = "../../secret"
        for (from, to) in [("/x y", "/z"), ("/x", "javascript:alert(1)"), ("/x", "//evil.com"), ("/x", "/z\n}"), ("x", "/z")] {
            var redirect = WebSite.Redirect()
            redirect.urlPath = from
            redirect.target = to
            page.redirects = [redirect]
            let text = CaddyfileRenderer.render(sites: [page])
            #expect(!text.contains("redir"))
            #expect(!text.contains("handle_errors"))
        }
    }

    @Test func siteOptionsBecomeCompressionHeadersAndALog() {
        let one = site("/a", port: 8080)
        var options = SiteOptions()
        options.cors = true
        options.cache = .never
        options.accessLog = true
        let text = CaddyfileRenderer.render(sites: [one], options: [one.id: options], accessLogPath: { _ in "/logs/access-8080.log" })
        #expect(text.contains("encode zstd gzip"))
        #expect(text.contains("respond @preflight 204"))
        #expect(text.contains("header Access-Control-Allow-Origin \"*\""))
        #expect(text.contains("header Cache-Control \"no-store\""))
        #expect(text.contains("output file \"/logs/access-8080.log\" {"))
        // Nothing asked for, nothing but compression.
        let plain = CaddyfileRenderer.render(sites: [one])
        #expect(plain.contains("encode zstd gzip"))
        #expect(!plain.contains("Access-Control") && !plain.contains("Cache-Control") && !plain.contains("log {"))
    }

    @Test func optionsReadBackAndFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(SiteOptions.self, from: Data("{\"cors\":true}".utf8))
        #expect(decoded.cors && decoded.compress && decoded.cache == .normal && !decoded.accessLog)
        #expect(SiteOptions() == (try JSONDecoder().decode(SiteOptions.self, from: Data("{}".utf8))))
    }

    @Test func withoutHTTPSAutomaticHTTPSStaysOff() {
        let text = CaddyfileRenderer.render(sites: [site("/a", port: 8080)])
        #expect(text.contains("auto_https off"))
        #expect(!text.contains("tls internal"))
    }

    @Test func aPHPWebsiteUsesPHPServer() {
        var php = site("/a", port: 8080)
        php.phpVersion = "built-in"
        php.folderListing = true   // not available with PHP: php_server rejects "browse"
        let text = CaddyfileRenderer.render(sites: [php], temporaryDirectory: "/t m")
        #expect(text.contains("\n\troot * \"/a\"\n\tphp_server\n}"))
        #expect(text.contains("frankenphp {\n\t\tphp_ini opcache.lockfile_path \"/t m\"\n"))
        // A website without PHP doesn't need (or get) the PHP block.
        #expect(!CaddyfileRenderer.render(sites: [site("/b", port: 8081)]).contains("frankenphp"))
    }

    @Test func quotesAndNewlinesInFolderNamesCantBreakOut() {
        let text = CaddyfileRenderer.render(sites: [site("/a\"b\\c\n}\nevil", port: 8080)])
        #expect(text.contains("root * \"/a\\\"b\\\\c}evil\""))
        #expect(!text.contains("\n}\nevil"))
    }

    @Test func aSharedPortIsFoundOnlyAmongEnabledSites() {
        #expect(CaddyfileRenderer.duplicatePort(in: [site("/a", port: 8080), site("/b", port: 8080)]) == 8080)
        #expect(CaddyfileRenderer.duplicatePort(in: [site("/a", port: 8080), site("/b", port: 8080, on: false)]) == nil)
    }
}
#endif
