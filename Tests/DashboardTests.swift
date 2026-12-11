#if DASHBOARD
import Foundation
import Testing

struct DashboardTests {
    @Test func suggestedAddressIsTheMacsBonjourName() {
        #expect(DashboardPaths.suggestedDomain(macName: "Studio Mac") == "studio-mac.local")
        #expect(DashboardPaths.suggestedDomain(macName: "Nat's  MacBook Pro") == "nat-s-macbook-pro.local")
        #expect(DashboardPaths.suggestedDomain(macName: "—") == "this-mac.local")
        #expect(throws: Never.self) { try DashboardSettings.validate(domain: "studio-mac.local", port: 80) }
        #expect(throws: (any Error).self) { try DashboardSettings.validate(domain: "bad name", port: 80) }
        #expect(throws: (any Error).self) { try DashboardSettings.validate(domain: "ok.local", port: 0) }
        #expect(throws: (any Error).self) { try DashboardSettings.validate(title: "two\nlines") }
    }

    /// A Mac's Bonjour name can differ from its computer name ("Studio-Mac-2" when another device
    /// already has "Studio-Mac"), and only the Bonjour name is found by other devices.
    @Test func suggestedAddressFollowsTheBonjourNameNotTheComputerName() {
        #expect(DashboardPaths.suggestedDomain(macName: "Nathan’s Mac Air M5", localHostName: "Nathans-Mac-Air-M5-2") == "nathans-mac-air-m5-2.local")
        #expect(DashboardPaths.suggestedDomain(macName: "Studio Mac", localHostName: nil) == "studio-mac.local")
        #expect(DashboardPaths.suggestedDomain(macName: "Studio Mac", localHostName: "") == "studio-mac.local")
        #expect(DashboardPaths.bonjourDomain(localHostName: " Studio-Mac ") == "studio-mac.local")
    }

    @Test func aLocalAddressThatIsntTheBonjourNameIsCorrected() {
        let name = "Nathans-Mac-Air-M5-2"
        #expect(DashboardPaths.bonjourCorrection(for: "nathan-s-mac-air-m5.local", localHostName: name) == "nathans-mac-air-m5-2.local")
        #expect(DashboardPaths.bonjourCorrection(for: " Nathan-S-Mac-Air-M5.LOCAL ", localHostName: name) == "nathans-mac-air-m5-2.local")
        // Already right, or not a .local address (the person's own DNS or hosts file), or no Bonjour name known.
        #expect(DashboardPaths.bonjourCorrection(for: "NATHANS-mac-air-m5-2.local", localHostName: name) == nil)
        #expect(DashboardPaths.bonjourCorrection(for: "dash.home.example.com", localHostName: name) == nil)
        #expect(DashboardPaths.bonjourCorrection(for: "anything.local", localHostName: nil) == nil)
    }

    @Test func tileColoursAreStable() {
        let colour = DashboardContent.colour(for: "nextcloud")
        #expect(colour == DashboardContent.colour(for: "nextcloud"))
        #expect((0..<DashboardContent.colourCount).contains(colour))
    }

    @Test func checksRefuseUnsafeValues() {
        let good = DashboardChecks.Page(id: "a1", host: "cloud.example.com", port: 20000, path: "/api/health")
        #expect(throws: Never.self) { try DashboardChecks(pages: [good]).validate() }
        var outside = good
        outside.address = "example.com"
        #expect(throws: (any Error).self) { try DashboardChecks(pages: [outside]).validate() }
        var quote = good
        quote.path = "/'$(reboot)'"
        #expect(throws: (any Error).self) { try DashboardChecks(pages: [quote]).validate() }
        var host = good
        host.host = "a b"
        #expect(throws: (any Error).self) { try DashboardChecks(pages: [host]).validate() }
        var port = good
        port.port = 0
        #expect(throws: (any Error).self) { try DashboardChecks(pages: [port]).validate() }
        let label = DashboardChecks.Service(id: "apache", labels: ["com.apple.something"])
        #expect(throws: (any Error).self) { try DashboardChecks(services: [label]).validate() }
    }

    /// Websites are asked for as visitors reach them: over HTTPS when they have it (not the
    /// redirect to it), and on the address they're bound to.
    @Test func websiteChecksFollowHTTPSAndAddress() {
        var site = WebSite()
        site.domainName = "www.example.com"
        var page = DashboardChecks.Page.site(id: "w", site)
        #expect(page.url == "http://www.example.com:80/" && page.resolve == "www.example.com:80:127.0.0.1")
        site.https = true
        site.redirectToHTTPS = true
        site.address = "192.168.1.20"
        page = .site(id: "w", site, path: "wp-login.php")
        #expect(page.url == "https://www.example.com:443/wp-login.php" && page.resolve == "www.example.com:443:192.168.1.20")
        site.address = "fd00::20"
        #expect(DashboardChecks.Page.site(id: "w", site).resolve == "www.example.com:443:[fd00::20]")
        site.address = "0.0.0.0"
        #expect(DashboardChecks.Page.site(id: "w", site).address == "127.0.0.1")
    }

    /// Runs the real script (writing to a temporary folder) and reads what it wrote.
    @Test func statusScriptWritesValidJSON() async throws {
        let checks = DashboardChecks(
            services: [.init(id: "nothing", labels: [MSConstants.managedLabelPrefix + "no-such-job"])],
            pages: [.init(id: "closed", host: "closed.example.com", port: 1), .init(id: "tls", https: true, host: "tls.example.com", port: 1)])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dashboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("status.json").path
        let script = try DashboardRenderer.statusScript(checks).replacingOccurrences(of: DashboardPaths.status, with: output)
        let scriptPath = folder.appendingPathComponent("status.sh").path
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)

        let result = try await ProcessRunner.run("/bin/sh", [scriptPath], timeout: .seconds(30))
        #expect(result.exitCode == 0, "\(result.stderr)")
        let data = try Data(contentsOf: URL(fileURLWithPath: output))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["services"] as? [String: String]) == ["nothing": "stopped"])
        #expect((json["tiles"] as? [String: String]) == ["closed": "down", "tls": "down"])
        #expect(((json["memory"] as? [String: Any])?["total"] as? Int ?? 0) > 0)
        #expect(((json["disk"] as? [String: Any])?["free"] as? Int ?? 0) > 0)
        #expect((json["load"] as? [Double])?.count == 3)
        // The real start-up time: after 2020, and not in the future.
        let boot = json["boot"] as? Int ?? 0
        #expect(boot > 1_577_836_800 && boot <= Int(Date().timeIntervalSince1970), "boot = \(boot)")
    }

    @Test func pageUsesNoOutsideResourcesOrMarkupFromData() {
        let page = DashboardRenderer.page(), script = DashboardRenderer.script()
        #expect(script.contains("macserv.json") && script.contains("live/status.json"))
        #expect(!script.contains("innerHTML") && !page.contains("innerHTML"))
        // One script, its own file beside the page; nothing from elsewhere and nothing inline.
        #expect(page.components(separatedBy: "src=").count == 2 && page.contains(#"<script src="dashboard.js"></script>"#))
        #expect(!page.contains("<link") && !page.contains("<script>"))
        #expect(page.contains("script-src 'self';"))
    }

    @Test func contentRoundTrips() throws {
        var content = DashboardContent(title: "Studio")
        content.tiles = [.init(id: "x", name: "Nextcloud", url: "https://cloud.example.com/", group: .apps, kind: "Container", colour: 3)]
        content.alerts = [.init(level: "warning", title: "Disk", message: "Low")]
        let decoded = try JSONDecoder().decode(DashboardContent.self, from: content.json())
        #expect(decoded == content)
    }
}
#endif
