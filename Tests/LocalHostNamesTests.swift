#if TEST_ADDRESSES
import Foundation
import Testing

struct LocalHostNamesTests {
    private let original = """
        ##
        # Host Database
        ##
        127.0.0.1\tlocalhost
        255.255.255.255\tbroadcasthost
        ::1             localhost
        10.0.0.5 nas.home   # mine

        """

    @Test func addsReplacesAndRemovesOnlyItsBlock() {
        let added = LocalHostNames.render(hosts: original, names: ["Blog.test", "shop.test", "blog.test"])
        #expect(added.hasPrefix(original))
        #expect(added.contains("127.0.0.1\tblog.test\n::1\tblog.test\n127.0.0.1\tshop.test\n"))
        #expect(LocalHostNames.names(inHosts: added) == ["blog.test", "shop.test"])

        let replaced = LocalHostNames.render(hosts: added, names: ["wiki.test"])
        #expect(LocalHostNames.names(inHosts: replaced) == ["wiki.test"])
        #expect(!replaced.contains("blog.test"))
        #expect(replaced.contains("10.0.0.5 nas.home   # mine"))

        // Removing every name gives back the original file.
        #expect(LocalHostNames.render(hosts: replaced, names: []) == original)
        // Lines someone adds after the block are kept.
        let edited = added + "192.168.1.9 printer.home\n"
        #expect(LocalHostNames.render(hosts: edited, names: []).contains("192.168.1.9 printer.home"))
    }

    @Test func acceptsOnlyTestNames() throws {
        try LocalHostNames.validate("blog.test")
        try LocalHostNames.validate("my-site.example.com")
        try LocalHostNames.validate("nextcloud.home.localhost")
        for bad in ["localhost", "blog", "blog.local", "x..test", "-a.test", "a b.test", "a.test\n1.2.3.4 evil", "*.test"] {
            #expect(throws: (any Error).self, "\(bad)") { try LocalHostNames.validate(bad) }
        }
    }

    @Test func wordPressTestAddresses() throws {
        var request = WordPressRequest()
        request.domain = "blog.test"
        request.title = "Test"
        request.adminEmail = "admin@example.com"
        request.adminPassword = "a-long-password"
        request.folder = WordPressRequest.defaultFolder(for: request.domain)
        request.testOnThisMac = true
        try request.validate()
        request.domain = "blog.local"
        #expect(throws: (any Error).self) { try request.validate() }

        // Apps installed before the option existed still load.
        let old = try JSONDecoder().decode([InstalledApp].self, from: Data(#"[{"id":"\#(UUID().uuidString)","appID":"wordpress","name":"Blog","domain":"blog.example.com","folder":"/x","database":"","databaseUser":"","url":"","adminURL":"","installedVersion":"6","installedAt":0}]"#.utf8))
        #expect(old.first?.testOnThisMac == nil)
    }
}
#endif
