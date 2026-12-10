import Foundation
import Testing

struct ProcessTableTests {
    @Test func addsUpAProcessTree() {
        // 100 = Apache's root master; 101-102 its _www workers; 103 a grandchild; 200 unrelated.
        let table = ProcessTable.parse("""
              100     1   10240   0.5
              101   100   20480   1,5
              102   100   20480   2.0
              103   101    1024   0.0
              200     1  999999  50.0
            junk line
            """)
        let usage = table.usage(of: [100])
        #expect(usage.processes == 4)
        #expect(abs(usage.cpu - 4.0) < 0.001)
        #expect(abs(usage.memoryMB - (10240.0 + 20480 + 20480 + 1024) / 1024) < 0.001)
        #expect(table.usage(of: [999]).processes == 0)
    }
}

struct ApacheStatusTests {
    private let text = """
        ServerUptimeSeconds: 61
        Total Accesses: 120
        Total kBytes: 300
        Uptime: 61
        BusyWorkers: 3
        IdleWorkers: 72
        """

    @Test func parsesAndComputesRates() throws {
        let earlier = try #require(ApacheStatusReport.parse(text))
        #expect(earlier.busyWorkers == 3)
        #expect(earlier.idleWorkers == 72)
        var later = earlier
        later.totalAccesses = 170
        later.totalKilobytes = 400
        later.uptime = 71
        let rates = try #require(later.rates(since: earlier, seconds: 10))
        #expect(rates.requests == 5)
        #expect(rates.kilobytes == 10)

        // Apache restarted: its counters went back to zero, so there's no rate for this gap.
        var restarted = earlier
        restarted.totalAccesses = 2
        restarted.uptime = 1
        #expect(restarted.rates(since: earlier, seconds: 5) == nil)
        #expect(ApacheStatusReport.parse("<html>Forbidden</html>") == nil)
    }
}

struct AlertRuleTests {
    private func service(_ states: [DaemonStatus.State], conflicts: [String] = [], outdated: [String] = []) -> MonitorSnapshot.Service {
        .init(name: "Web", jobStates: states, conflicts: conflicts, outdatedPackages: outdated)
    }

    @Test func crashedServicesButNotDeliberatelyStoppedOnes() {
        var snapshot = MonitorSnapshot()
        snapshot.services = [service([.running])]
        #expect(AlertRules.evaluate(snapshot).isEmpty)
        snapshot.services = [service([.stopped])]
        #expect(AlertRules.evaluate(snapshot).isEmpty)
        snapshot.services = [service([.loaded])]
        #expect(AlertRules.evaluate(snapshot).first?.title == "Web isn't running")
        #expect(AlertRules.evaluate(snapshot).first?.severity == .critical)
        snapshot.services = [service([.running, .loaded])]
        #expect(AlertRules.evaluate(snapshot).first?.title == "Part of Web isn't running")
    }

    @Test func certificatesDiskAndOrder() {
        var snapshot = MonitorSnapshot()
        let unused = UUID(), expiring = UUID(), stuck = UUID(), fine = UUID()
        snapshot.certificates = [
            .init(id: unused, name: "Old", daysLeft: 3, renewsItself: false, inUse: false),       // not in use: ignored
            .init(id: expiring, name: "Shop", daysLeft: 10, renewsItself: false, inUse: true),
            .init(id: stuck, name: "LE", daysLeft: 15, renewsItself: true, inUse: false),
            .init(id: fine, name: "LE2", daysLeft: 45, renewsItself: true, inUse: true),
        ]
        snapshot.services = [service([.running], outdated: ["httpd"])]
        snapshot.freeDiskBytes = 2_000_000_000
        snapshot.totalDiskBytes = 500_000_000_000
        let alerts = AlertRules.evaluate(snapshot)
        let ids = Set(alerts.map(\.id))
        #expect(ids.contains("cert-expiring-\(expiring)"))
        #expect(ids.contains("cert-renewal-\(stuck)"))
        #expect(!ids.contains { $0.hasSuffix(unused.uuidString) || $0.hasSuffix(fine.uuidString) })
        #expect(ids.contains("disk-low"))
        #expect(alerts.last?.severity == .info)            // updates come last
        #expect(alerts.first?.severity == .warning)

        snapshot.freeDiskBytes = 200_000_000_000
        #expect(!AlertRules.evaluate(snapshot).contains { $0.id == "disk-low" })
    }
}

struct MonitoringConfigTests {
    @Test func versionsOrderNumerically() {
        #expect(VersionOrder.isOlder("2.4.9", than: "2.4.10"))
        #expect(VersionOrder.isOlder("8.4.27", than: "8.4.27_1"))
        #expect(VersionOrder.previous(["2.4.70", "2.4.71", "2.4.9"], before: "2.4.71") == "2.4.70")
        #expect(VersionOrder.previous(["2.4.71"], before: "2.4.71") == nil)
    }

    @Test func statusPageSkipsRealmsAndRedirects() {
        var site = WebSite()
        site.domainName = "localhost"
        site.realms = [WebSite.Realm()]
        let text = ApacheConfigRenderer.renderDefaultSite(site, paths: ApachePaths.homebrew(prefix: "/opt/homebrew"))
        let realm = text.range(of: #"<Location "/">"#)
        let status = text.range(of: #"<Location "/macserv-status">"#)
        #expect(realm != nil && status != nil && realm!.lowerBound < status!.lowerBound)
        #expect(text.contains("Require local"))
        #expect(ApacheConfigRenderer.redirectLines(httpsPort: 443).contains("RewriteCond %{REQUEST_URI} !^/macserv-status$"))

        var settings = ApacheSettings()
        settings.enabledModules = ApacheSettings.requiredModules
        #expect(settings.effectiveModules.isSuperset(of: ["status", "authz_host"]))
    }
}

struct StartupReadinessTests {
    @Test func readsTheSettings() {
        #expect(StartupReadiness.autoLoginUser(in: ["autoLoginUser": "sam"]) == "sam")
        #expect(StartupReadiness.autoLoginUser(in: ["autoLoginUser": ""]) == nil)
        #expect(StartupReadiness.autoLoginUser(in: nil) == nil)
        #expect(StartupReadiness.blocksAutoLogin(["com.apple.login.mcx.DisableAutoLoginClient": true]))
        #expect(StartupReadiness.blocksAutoLogin(["DisableAutoLoginClient": true]))
        #expect(!StartupReadiness.blocksAutoLogin(["DisableAutoLoginClient": false]))
        #expect(StartupReadiness.fileVaultOn("FileVault is On.\n"))
        #expect(StartupReadiness.fileVaultOn("FileVault is On.\nEncryption in progress: Percent completed = 40\n"))
        #expect(!StartupReadiness.fileVaultOn("FileVault is Off.\n"))
        #expect(StartupReadiness.autoRestart("System-wide power settings:\n autorestart          1\n sleep 0\n") == true)
        #expect(StartupReadiness.autoRestart(" autorestart          0\n") == false)
        #expect(StartupReadiness.autoRestart(" sleep 1\n womp 1\n") == nil)
    }

    @Test func saysWhatsInTheWay() {
        var ready = StartupReadiness(autoLoginUser: "sam", opensAtLogin: true)
        #expect(ready.containersComeBack(for: "sam"))
        #expect(ready.problems(for: "sam").isEmpty)
        #expect(!ready.containersComeBack(for: "alex"))
        #expect(ready.problems(for: "alex") == ["Automatic login is set to sam, not alex."])
        ready.fileVaultOn = true
        ready.opensAtLogin = false
        #expect(!ready.containersComeBack(for: "sam"))
        #expect(ready.problems(for: "sam").count == 2)
        #expect(ready.problems(for: "sam")[0].contains("FileVault"))
        ready.autoLoginBlockedByProfile = true
        #expect(ready.problems(for: "sam")[0].contains("profile"))
    }

    @Test func alertsOnlyWhenContainersWouldStayDown() {
        var snapshot = MonitorSnapshot()
        snapshot.userName = "sam"
        snapshot.readiness = StartupReadiness(autoLoginUser: nil, opensAtLogin: true)
        #expect(!AlertRules.evaluate(snapshot).contains { $0.id == "startup-containers" })
        snapshot.containersToKeepRunning = 2
        let alert = AlertRules.evaluate(snapshot).first { $0.id == "startup-containers" }
        #expect(alert?.severity == .warning)
        #expect(alert?.message.contains("Automatic login is off.") == true)
        snapshot.readiness?.autoLoginUser = "sam"
        #expect(!AlertRules.evaluate(snapshot).contains { $0.id == "startup-containers" })

        #expect(!AlertRules.evaluate(snapshot).contains { $0.id == "startup-power" })
        snapshot.readiness?.restartsAfterPowerFailure = false
        #expect(AlertRules.evaluate(snapshot).contains { $0.id == "startup-power" })
        snapshot.readiness?.restartsAfterPowerFailure = true
        #expect(!AlertRules.evaluate(snapshot).contains { $0.id == "startup-power" })
    }
}

struct UnfinishedSetupTests {
    @Test func remindsUntilDone() {
        var snapshot = MonitorSnapshot()
        #expect(!AlertRules.evaluate(snapshot).contains { $0.id.hasPrefix("setup-") })
        snapshot.unfinishedSetups = [UnfinishedSetup(name: "Calendars", steps: "Finish Baïkal's installer.")]
        let alert = AlertRules.evaluate(snapshot).first { $0.id == "setup-Calendars" }
        #expect(alert?.title == "Finish setting up Calendars")
        #expect(alert?.message == "Finish Baïkal's installer. Then click Done beside it in Apps.")
    }

    @Test func oldInstallsCountAsSetUp() throws {
        let old = try JSONDecoder().decode(InstalledApp.self, from: Data(#"{"id":"6F0E0C67-55A7-4C55-9E36-1E2B6E1D5C11","appID":"kanboard","name":"Tasks","domain":"t.example.com","folder":"","database":"","databaseUser":"","url":"https://t.example.com","adminURL":"","installedVersion":"","installedAt":0}"#.utf8))
        #expect(old.setupPending == nil)
    }
}
