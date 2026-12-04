import Foundation
import Testing

/// Runs a program and waits for it (tests only).
private func runTool(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) throws -> (code: Int32, stdout: String, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, stdout, stdout + stderr)
}

struct AppRecipesTests {
    @Test(.everyApp) func catalogAndRequests() throws {
        for id in ["wordpress", "nextcloud", "vaultwarden", "uptimekuma", "forgejo", "jellyfin", "paperless", "docmost", "openproject", "onlyoffice"] {
            #expect(AppDefinition.named(id)?.isAvailable == true, "\(id)")
        }
        let forgejo = try #require(AppDefinition.named("forgejo"))
        var request = AppRequest()
        request.appID = "forgejo"
        request.domain = "git.example.com"
        request.adminUser = "alice"
        request.adminEmail = "alice@example.com"
        try request.validate(forgejo)
        request.adminUser = "admin"   // reserved by Forgejo
        #expect(throws: (any Error).self) { try request.validate(forgejo) }
        request.adminUser = "alice"
        request.testOnThisMac = true
        request.domain = "git.local"   // Bonjour's names aren't allowed as test addresses
        #expect(throws: (any Error).self) { try request.validate(forgejo) }
        request.domain = "git.test"
        #if TEST_ADDRESSES
        try request.validate(forgejo)
        #else
        #expect(throws: (any Error).self) { try request.validate(forgejo) }
        #endif

        #expect(AppRequest.folder(for: "git.test") == "/Users/Shared/Apps/git.test")
    }

    /// Every app's controls config fits how it runs.
    @Test func controlsMatchEachKind() {
        for app in AppDefinition.catalog where app.isAvailable {
            #expect(app.controls.healthPath.hasPrefix("/"), "\(app.id)")
            switch app.kind {
            case .container:
                #expect(app.controls.updates == .containerImage && AppRecipes.containers[app.id] != nil, "\(app.id)")
            case .homebrewService:
                if case .homebrewFormula = app.controls.updates { continue }
                #if DNS_SERVER
                // AdGuard Home isn't in Homebrew: MacServ downloads and checks its releases itself.
                if app.controls.updates == .adGuardRelease { continue }
                #endif
                Issue.record("\(app.id) should update with Homebrew")
            case .macApp:
                if case .homebrewCask = app.controls.updates {} else { Issue.record("\(app.id) should update its cask") }
            case .nativePHP:
                // Updated in its own dashboard (WordPress) or by hand (MediaWiki); it's a website, so never stopped.
                var updatesItself = app.controls.updates == .ownDashboard
                if case .instructions = app.controls.updates { updatesItself = true }
                #expect(updatesItself && !app.controls.canStop, "\(app.id)")
            }
        }
    }

    @Test(.everyApp) func containerRecipes() throws {
        let recipe = try #require(AppRecipes.containers["vaultwarden"])
        var existing = ManagedContainer()
        existing.name = "vaultwarden"
        var port = ManagedContainer.Port()
        port.hostPort = 20_000
        existing.ports = [port]
        let container = AppRecipes.container(appID: "vaultwarden", recipe: recipe, siteURL: "https://vault.test", request: AppRequest(),
                                             others: [existing], excludingPorts: [20_001])
        #expect(container.name == "vaultwarden2")
        #expect(container.ports.first?.hostPort == 20_002 && container.ports.first?.containerPort == 80)
        #expect(container.ports.first?.access == .thisMac)
        #expect(container.mounts.first?.volumeName == "vaultwarden2-data" && container.mounts.first?.containerPath == "/data")
        #expect(container.environment.map(\.name) == ["DOMAIN"] && container.environment.first?.value == "https://vault.test")
        try container.validate(otherContainers: [existing])

        let kuma = AppRecipes.container(appID: "uptimekuma", recipe: try #require(AppRecipes.containers["uptimekuma"]), siteURL: "https://s.test", request: AppRequest(),
                                        others: [], excludingPorts: [])
        try kuma.validate(otherContainers: [])
        #expect(kuma.environment.isEmpty && kuma.ports.first?.containerPort == 3001)
    }

    @Test(.everyApp) func nextcloudContainer() throws {
        let recipe = try #require(AppRecipes.containers["nextcloud"])
        var request = AppRequest()
        request.domain = "cloud.test"
        request.adminUser = "alice"
        request.adminPassword = "a-long-password"
        let container = AppRecipes.container(appID: "nextcloud", recipe: recipe, siteURL: "https://cloud.test", request: request, others: [], excludingPorts: [])
        try container.validate(otherContainers: [])
        let environment = Dictionary(uniqueKeysWithValues: container.environment.map { ($0.name, $0.value) })
        #expect(environment["NEXTCLOUD_TRUSTED_DOMAINS"] == "cloud.test" && environment["OVERWRITEPROTOCOL"] == "https")
        #expect(environment["NEXTCLOUD_ADMIN_PASSWORD"] == "a-long-password")
        // The password is only for the first start.
        #expect(recipe.setupOnlyVariables.contains("NEXTCLOUD_ADMIN_PASSWORD") && recipe.ready?.path == "/status.php")
        #expect(container.mounts.first?.containerPath == "/var/www/html")
        let plain = AppRecipes.container(appID: "nextcloud", recipe: recipe, siteURL: "http://cloud.test", request: request, others: [], excludingPorts: [])
        #expect(plain.environment.first { $0.name == "OVERWRITEPROTOCOL" }?.value == "http")
    }

    /// Apps that use this Mac's PostgreSQL and Valkey reach them through the container network's gateway.
    @Test(.everyApp) func containersUsingMacServices() throws {
        var services = AppRecipes.ContainerServices()
        services.database = ("app_paperless", "pw123", 5432)
        services.valkey = ("vpw", 6379, 3)
        services.secrets = ["key": "k", "secret": "s"]
        var request = AppRequest()
        request.domain = "paper.test"
        request.adminUser = "alice"
        request.adminPassword = "a-long-password"

        let paperlessRecipe = try #require(AppRecipes.containers["paperless"])
        #expect(paperlessRecipe.needs == [.postgresql, .valkey] && paperlessRecipe.secrets == ["key"])
        let paperless = AppRecipes.container(appID: "paperless", recipe: paperlessRecipe, siteURL: "https://paper.test", request: request,
                                             others: [], excludingPorts: [], services: services)
        try paperless.validate(otherContainers: [])
        let p = Dictionary(uniqueKeysWithValues: paperless.environment.map { ($0.name, $0.value) })
        #expect(p["PAPERLESS_REDIS"] == "redis://:vpw@192.168.64.1:6379/3")
        #expect(p["PAPERLESS_DBHOST"] == "192.168.64.1" && p["PAPERLESS_DBNAME"] == "app_paperless" && p["PAPERLESS_DBUSER"] == "app_paperless")
        #expect(p["PAPERLESS_DBPASS"] == "pw123" && p["PAPERLESS_SECRET_KEY"] == "k" && p["PAPERLESS_URL"] == "https://paper.test")
        #expect(paperless.mounts.map(\.volumeName) == ["paperless-data", "paperless-media", "paperless-consume"])
        #expect(paperlessRecipe.setupOnlyVariables.allSatisfy { p[$0] != nil })

        let docmost = AppRecipes.container(appID: "docmost", recipe: try #require(AppRecipes.containers["docmost"]), siteURL: "https://docs.test",
                                           request: request, others: [], excludingPorts: [], services: services)
        let d = Dictionary(uniqueKeysWithValues: docmost.environment.map { ($0.name, $0.value) })
        #expect(d["DATABASE_URL"] == "postgresql://app_paperless:pw123@192.168.64.1:5432/app_paperless")
        #expect(d["REDIS_URL"] == "redis://:vpw@192.168.64.1:6379/3" && d["APP_SECRET"] == "s" && d["APP_URL"] == "https://docs.test")

        let openproject = AppRecipes.container(appID: "openproject", recipe: try #require(AppRecipes.containers["openproject"]), siteURL: "http://projects.test",
                                               request: request, others: [], excludingPorts: [], services: services)
        try openproject.validate(otherContainers: [])
        let o = Dictionary(uniqueKeysWithValues: openproject.environment.map { ($0.name, $0.value) })
        #expect(o["OPENPROJECT_HTTPS"] == "false" && o["OPENPROJECT_HOST__NAME"] == "paper.test" && o["OPENPROJECT_SEED_ADMIN_USER_PASSWORD"] == "a-long-password")
        #expect(openproject.memoryMB == 4096 && openproject.cpus == 4)

        let office = try #require(AppRecipes.containers["onlyoffice"])
        #expect(office.shownSecret == "jwt" && office.secrets.contains("jwt") && office.needs.isEmpty)
    }

    @Test func databasesAreNamedAfterContainers() {
        var existing = ManagedContainer()
        existing.name = "paperless"
        #expect(AppRecipes.containerName(appID: "paperless", others: []) == "paperless")
        #expect(AppRecipes.containerName(appID: "paperless", others: [existing]) == "paperless2")
        #expect(AppRecipes.databaseName(containerName: "paperless2") == "app_paperless2")
        #expect((try? PostgreSQLSQL.validate(name: AppRecipes.databaseName(containerName: "docmost"))) != nil)
    }

    @Test(.everyApp) func installStepsIncludeMacServices() throws {
        let titles = AppRecipes.stepTitles(for: try #require(AppDefinition.named("paperless")))
        #expect(titles.contains("Set up PostgreSQL and Valkey for it") && titles.count == 6)
        #expect(AppRecipes.stepTitles(for: try #require(AppDefinition.named("vaultwarden"))).count == 5)
    }

    @Test func forgejoPasswordParsing() {
        #expect(AppRecipes.forgejoGeneratedPassword("2026/12/03 info\ngenerated random password is '3nIAMYLAKEir'\nNew user 'alice' has been successfully created!") == "3nIAMYLAKEir")
        #expect(AppRecipes.forgejoGeneratedPassword("New user created") == nil)
    }

    /// Runs Homebrew's Forgejo, if installed, with the generated settings: set up, create an
    /// administrator, and answer on its port.
    @Test func installedForgejoAcceptsGeneratedConfig() async throws {
        let forgejo = ["/opt/homebrew/opt/forgejo/bin/forgejo", "/usr/local/opt/forgejo/bin/forgejo"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let forgejo else { return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-forgejo-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath().path
        defer { try? FileManager.default.removeItem(atPath: work) }
        try FileManager.default.createDirectory(atPath: "\(work)/custom/conf", withIntermediateDirectories: true)
        let port = AppRecipes.freePort(excluding: [])
        #expect(AppRecipes.isPortFree(port))
        // As the installer does: Forgejo's own secrets (it replaces JWT secrets that aren't valid keys).
        func secret(_ kind: String) throws -> String { try runTool(forgejo, ["generate", "secret", kind]).stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        let settings = AppRecipes.ForgejoSettings(domain: "git.test", rootURL: "https://git.test/", port: port, workPath: work, runUser: NSUserName(),
                                                  secretKey: try secret("SECRET_KEY"), internalToken: try secret("INTERNAL_TOKEN"),
                                                  jwtSecret: try secret("JWT_SECRET"), lfsJWTSecret: try secret("JWT_SECRET"))
        let config = "\(work)/custom/conf/app.ini"
        try Data(AppRecipes.forgejoConfig(settings).utf8).write(to: URL(fileURLWithPath: config))
        let migrate = try runTool(forgejo, ["migrate", "-c", config, "-w", work])
        #expect(migrate.code == 0, "\(migrate.output)")
        let admin = try runTool(forgejo, ["admin", "user", "create", "-c", config, "-w", work, "--admin", "--username", "alice",
                                          "--email", "alice@example.com", "--random-password", "--must-change-password"])
        #expect(AppRecipes.forgejoGeneratedPassword(admin.stdout) != nil, "\(admin.output)")

        let web = Process()
        web.executableURL = URL(fileURLWithPath: forgejo)
        web.arguments = ["web", "-c", config, "-w", work]
        web.standardOutput = FileHandle.nullDevice
        web.standardError = FileHandle.nullDevice
        try web.run()
        defer { web.terminate() }
        var answered = false
        for _ in 0..<60 where !answered {
            try await Task.sleep(for: .milliseconds(500))
            let result = try runTool("/usr/bin/curl", ["-s", "--max-time", "2", "http://127.0.0.1:\(port)/api/v1/version"])
            answered = result.stdout.contains("version")
        }
        #expect(answered)
        #expect(!AppRecipes.isPortFree(port))
        // It didn't need to write anything back into its settings.
        #expect(try String(contentsOfFile: config, encoding: .utf8) == AppRecipes.forgejoConfig(settings))
    }

    @Test func sftpgoConfigAndCurlUser() throws {
        let text = AppRecipes.sftpgoConfig(homebrewPrefix: "/opt/homebrew", workPath: "/Users/Shared/Apps/files.test", httpPort: 20_005)
        let config = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let httpd = try #require(config["httpd"] as? [String: Any])
        let binding = try #require((httpd["bindings"] as? [[String: Any]])?.first)
        #expect(binding["address"] as? String == "127.0.0.1" && binding["port"] as? Int == 20_005)
        #expect(httpd["templates_path"] as? String == "/opt/homebrew/opt/sftpgo/share/sftpgo/templates")
        let sftp = try #require(((config["sftpd"] as? [String: Any])?["bindings"] as? [[String: Any]])?.first)
        #expect(sftp["port"] as? Int == 2022 && sftp["address"] as? String == "")
        #expect((config["data_provider"] as? [String: Any])?["name"] as? String == "/Users/Shared/Apps/files.test/sftpgo.db")
        #expect(AppRecipes.curlConfigUser("al", #"p"w\x"#) == #"user = "al:p\"w\\x""# + "\n")
    }

    /// Runs Homebrew's SFTPGo, if installed, as the installer does: its database, a first run
    /// that makes the administrator, then a normal run that keeps it.
    @Test(.everyApp, .timeLimit(.minutes(2)))
    func installedSFTPGoMakesItsAdministrator() async throws {
        let sftpgo = "/opt/homebrew/opt/sftpgo/bin/sftpgo"
        guard FileManager.default.isExecutableFile(atPath: sftpgo) else { print("SKIP: SFTPGo isn't installed"); return }
        let work = "/private/tmp/ms-sftpgo-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: work + "/users", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let port = AppRecipes.freePort(excluding: [])
        let sftpPort = AppRecipes.freePort(excluding: [port])
        try Data(AppRecipes.sftpgoConfig(homebrewPrefix: "/opt/homebrew", workPath: work, httpPort: port, sftpPort: sftpPort).utf8)
            .write(to: URL(fileURLWithPath: work + "/sftpgo.json"))
        #expect(try runTool(sftpgo, ["initprovider", "--config-dir", work]).code == 0)

        func serve(_ extra: [String: String]) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: sftpgo)
            process.arguments = ["serve", "--config-dir", work, "--log-file-path", work + "/sftpgo.log"]
            process.environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        func signsIn(_ password: String) async throws -> Bool {
            for _ in 0..<40 {
                let result = try await ProcessRunner.run("/usr/bin/curl", ["-s", "--max-time", "3", "-K", "-", "http://127.0.0.1:\(port)/api/v2/token"],
                                                         input: Data(AppRecipes.curlConfigUser("boss", password).utf8), timeout: .seconds(10))
                if result.stdout.contains("access_token") { return true }
                if result.stdout.contains("Unauthorized") { return false }
                try await Task.sleep(for: .milliseconds(250))
            }
            return false
        }

        let first = try serve(["SFTPGO_DATA_PROVIDER__CREATE_DEFAULT_ADMIN": "true", "SFTPGO_DEFAULT_ADMIN_USERNAME": "boss",
                               "SFTPGO_DEFAULT_ADMIN_PASSWORD": "pass \"word\" 1"])
        print("sftpgo test: first run")
        let created = try await signsIn("pass \"word\" 1")
        print("sftpgo test: stopping the first run")
        // SIGKILL: started from the test runner, they don't stop on SIGTERM.
        await ProcessRunner.stop(first, signal: SIGKILL)
        print("sftpgo test: second run")
        #expect(created)

        let second = try serve([:])
        let signedIn = try await signsIn("pass \"word\" 1")
        let refused = try await !signsIn("wrong-password")
        print("sftpgo test: signed in; stopping")
        await ProcessRunner.stop(second, signal: SIGKILL)
        #expect(signedIn && refused)
    }
}

/// Immich's recipe and its first run. The first-run test needs a fresh Immich on this Mac:
/// set TEST_RUNNER_MACSERV_IMMICH_PORT to its port when running the tests.
struct ImmichTests {
    @Test(.everyApp) func recipeUsesTheMacsServicesAndAFolder() throws {
        let recipe = try #require(AppRecipes.containers["immich"])
        var services = AppRecipes.ContainerServices()
        services.database = ("app_immich", "secret", 5432)
        services.valkey = ("vk", 6379, 4)
        services.folder = "/Users/Shared/Apps/photos.home.localhost"
        let container = AppRecipes.container(appID: "immich", recipe: recipe, siteURL: "https://photos.home.localhost", request: AppRequest(),
                                             others: [], excludingPorts: [], services: services)
        let environment = Dictionary(uniqueKeysWithValues: container.environment.map { ($0.name, $0.value) })
        #expect(environment["DB_URL"] == "postgresql://app_immich:secret@192.168.64.1:5432/app_immich")
        #expect(environment["DB_VECTOR_EXTENSION"] == "pgvector")
        #expect(environment["REDIS_DBINDEX"] == "4")
        #expect(container.mounts.map(\.hostPath) == ["/Users/Shared/Apps/photos.home.localhost"])
        #expect(container.mounts.first?.kind == .folder)
        try container.validate(otherContainers: [])
        let sql = AppRecipes.createExtensions(recipe.postgresExtensions + ["bad; DROP"])
        #expect(sql.contains(#"CREATE EXTENSION IF NOT EXISTS "uuid-ossp" CASCADE;"#))
        #expect(!sql.contains("DROP"))
    }

    @Test func machineLearningIsSwitchedOffAndTheRestKept() throws {
        let config = Data(#"{"machineLearning":{"enabled":true,"urls":["http://x:3003"]},"ffmpeg":{"crf":23}}"#.utf8)
        let updated = try JSONSerialization.jsonObject(with: ImmichSetup.withoutMachineLearning(config)) as? [String: Any]
        #expect((updated?["machineLearning"] as? [String: Any])?["enabled"] as? Bool == false)
        #expect((updated?["ffmpeg"] as? [String: Any])?["crf"] as? Int == 23)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACSERV_IMMICH_PORT"] != nil))
    func firstRunOnARealImmich() async throws {
        let port = try #require(Int(ProcessInfo.processInfo.environment["MACSERV_IMMICH_PORT"] ?? ""))
        var request = AppRequest()
        request.adminEmail = "admin@example.com"
        request.adminPassword = "a-long-test-password"
        #expect(try await ImmichSetup.firstRun(port: port, request: request) == nil)
        // Again: it already has an administrator, which isn't an error.
        #expect(try await ImmichSetup.firstRun(port: port, request: request) != nil)
    }
}

struct MediaWikiTests {
    @Test func findsTheNewestFinishedRelease() {
        let index = #"<a href="1.9/">1.9/</a> <a href="1.46/">1.46/</a> <a href="1.47/">1.47/</a> <a href="1.5/">1.5/</a>"#
        #expect(MediaWikiRecipe.branches(inIndex: index) == ["1.47", "1.46", "1.9", "1.5"])
        let branch = #"<a href="mediawiki-1.47.0-rc.1.tar.gz">x</a><a href="mediawiki-1.47.2.tar.gz">x</a><a href="mediawiki-1.47.10.tar.gz.sig">x</a><a href="mediawiki-1.47.10.tar.gz">x</a>"#
        let release = MediaWikiRecipe.newestRelease(inBranchIndex: branch)
        #expect(release?.version == "1.47.10")
        #expect(release?.archiveURL == "https://releases.wikimedia.org/mediawiki/1.47/mediawiki-1.47.10.tar.gz")
        #expect(MediaWikiRecipe.newestRelease(inBranchIndex: #"<a href="mediawiki-1.48.0-rc.0.tar.gz">"#) == nil)
        #expect(MediaWikiRecipe.installedVersion(definesPHP: "define( 'MW_VERSION', '1.47.0' );") == "1.47.0")
        #expect(MediaWikiRecipe.isFingerprint("8BDE2BFEFA6A7C45C3DE3938752BB44798547827"))
        #expect(!MediaWikiRecipe.isFingerprint("Signing key on 8BDE is not bound"))
    }

    @Test func requestRules() throws {
        var request = WordPressRequest()
        request.appID = "mediawiki"
        request.domain = "wiki.example.com"
        request.title = "Our Wiki"
        request.adminUser = "Admin"
        request.adminPassword = "a-long-password"
        request.folder = WordPressRequest.defaultFolder(for: request.domain, appID: "mediawiki")
        try request.validate()   // no email needed
        request.adminUser = "bad/name"
        #expect(throws: (any Error).self) { try request.validate() }
        #expect(MediaWikiRecipe.databaseName(for: "wiki.example.com", taken: []) == "mw_wiki_example_com")
        let arguments = MediaWikiRecipe.installArguments(folder: "/w", request: request, siteURL: "https://wiki.home.localhost", database: "mw_x",
                                                         user: "mw_x", socket: "/run/m.sock", databasePasswordFile: "/t/db", adminPasswordFile: "/t/a")
        #expect(arguments.contains("--dbserver=localhost:/run/m.sock"))
        #expect(!arguments.contains { $0.contains("a-long-password") })
    }
}

#if DNS_SERVER
/// AdGuard Home's recipe. The real-program test runs the AdGuard Home binary named by
/// TEST_RUNNER_MACSERV_ADGUARD_BINARY (unpacked from AdGuard's release) with MacServ's settings.
struct AdGuardTests {
    @Test func addressesAndVersions() throws {
        #expect(AdGuardRecipe.isIPv4("192.168.1.10"))
        #expect(!AdGuardRecipe.isIPv4("192.168.1.300"))
        #expect(!AdGuardRecipe.isIPv4("192.168.1.10\n- 0.0.0.0"))
        #expect(AdGuardRecipe.isTag("v1.0.1"))
        #expect(!AdGuardRecipe.isTag("v1.0.1/../x"))
        #expect(AdGuardRecipe.version(fromOutput: "AdGuard Home, version v1.0.1\n") == "v1.0.1")
        #expect(!AdGuardRecipe.networkAddresses().contains("127.0.0.1"))
        // A root service may run it from MacServ's folder.
        try DaemonSpec(label: AdGuardRecipe.label, programArguments: AdGuardRecipe.programArguments()).validate()
        var request = AppRequest()
        request.domain = "dns.home.localhost"
        request.adminPassword = "a-long-password"
        let definition = try #require(AppDefinition.named("adguard"))
        request.dnsAddress = "not an address"
        #expect(throws: (any Error).self) { try request.validate(definition) }
        request.dnsAddress = "192.168.1.10"
        try request.validate(definition)
    }

    @Test func configHasWhatAdGuardNeeds() {
        let config = AdGuardRecipe.config(webPort: 20001, dnsAddress: "192.168.1.10", user: "admin", passwordHash: "$2y$10$abc")
        #expect(config.contains("  address: '127.0.0.1:20001'"))
        #expect(config.contains("  bind_hosts:\n    - '192.168.1.10'\n  port: 53\n"))
        #expect(config.contains("  upstream_dns:\n    - 'https://dns10.quad9.net/dns-query'\n  bootstrap_dns:\n    - '9.9.9.10'"))
        #expect(config.contains("    password: '$2y$10$abc'"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACSERV_ADGUARD_BINARY"] != nil))
    func runsWithMacServsSettings() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MACSERV_ADGUARD_BINARY"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ms-adguard-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let hash = try await ProcessRunner.run("/opt/homebrew/opt/httpd/bin/htpasswd", ["-niBC", "10", "admin"], input: Data("a-long-password\n".utf8))
        let webPort = AppRecipes.freePort(excluding: []), dnsPort = AppRecipes.freePort(excluding: [webPort])
        let config = AdGuardRecipe.config(webPort: webPort, dnsAddress: "127.0.0.1", user: "admin",
                                          passwordHash: String(hash.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", maxSplits: 1)[1]),
                                          dnsPort: dnsPort)
        try Data(config.utf8).write(to: URL(fileURLWithPath: folder + "/AdGuardHome.yaml"))
        let check = try await ProcessRunner.run(binary, ["-c", folder + "/AdGuardHome.yaml", "-w", folder, "--no-check-update", "--check-config"], timeout: .seconds(30))
        #expect(check.exitCode == 0, "\(check.combinedOutput)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-c", folder + "/AdGuardHome.yaml", "-w", folder, "--no-check-update"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { ProcessRunner.stopBlocking(process, signal: SIGKILL) }
        var status = ""
        for _ in 0..<20 where status.isEmpty {
            try await Task.sleep(for: .milliseconds(500))
            let login = try await ProcessRunner.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "-X", "POST", "http://127.0.0.1:\(webPort)/control/login",
                                                                    "-H", "Content-Type: application/json", "--data-binary", "@-"],
                                                    input: Data(#"{"name":"admin","password":"a-long-password"}"#.utf8), timeout: .seconds(10))
            if login.stdout == "200" { status = login.stdout }
        }
        #expect(status == "200")
        let dig = try await ProcessRunner.run("/usr/bin/dig", ["@127.0.0.1", "-p", "\(dnsPort)", "+time=3", "+tries=1", "example.com", "ANY"], timeout: .seconds(10))
        #expect(dig.stdout.contains("status:"), "DNS didn't answer")
    }
}
#endif
