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
        #expect(text.contains("http://:8080 {\n\troot * \"/a\"\n\tfile_server browse\n}"))
        #expect(text.contains("http://b.local:8081 {\n\troot * \"/b\"\n\tfile_server\n}"))
        #expect(!text.contains("8082"))
    }

    @Test func aWebsiteForThisMacOnlyIsBoundToIt() {
        var local = site("/a", port: 8080)
        local.address = "127.0.0.1"
        #expect(CaddyfileRenderer.render(sites: [local]).contains("http://:8080 {\n\tbind 127.0.0.1\n\troot * \"/a\""))
        local.address = "1.2.3.4\n}\nevil"   // anything but an address is ignored
        #expect(!CaddyfileRenderer.render(sites: [local]).contains("bind"))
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
