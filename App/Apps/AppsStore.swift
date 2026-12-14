#if SYSTEM_SERVICES
import AppKit
import Observation

/// Installs and removes apps. WordPress runs natively: its own website (PHP as its own account),
/// a MariaDB database, and WordPress's files, set up with WP-CLI.
@MainActor @Observable
final class AppsStore {
    struct Step: Identifiable, Equatable {
        enum State: Equatable { case waiting, working, done, failed }
        let id: Int
        let title: String
        var state = State.waiting
    }

    struct AppStatus: Equatable, Sendable {
        enum State: Equatable, Sendable { case running, stopped, notResponding, unknown }
        var state = State.unknown
        var detail = ""
        /// An update is waiting (Homebrew knows; container images are checked when you update).
        var updateAvailable = false
    }

    private static let settingsName = "apps"

    var installed: [InstalledApp]
    var steps: [Step] = []
    var isWorking = false
    var lastError: String?
    var statuses: [UUID: AppStatus] = [:]
    /// Apps being started, stopped, restarted or updated.
    var busy: Set<UUID> = []
    /// Shown once when an install finishes (such as a generated password); never saved or logged.
    var oneTimeSecret: String?

    let activity: ActivityLog

    init(activity: ActivityLog) {
        self.activity = activity
        installed = SettingsFile.load([InstalledApp].self, name: Self.settingsName) ?? []
    }

    func save() throws { try SettingsFile.save(installed, name: Self.settingsName) }

    /// Apps whose next steps haven't been marked done, with those steps (for Overview's alerts).
    var unfinishedSetups: [UnfinishedSetup] {
        installed.filter { $0.setupPending == true }.map { app in
            UnfinishedSetup(name: app.name, steps: definition(of: app)?.nextSteps ?? "")
        }
    }

    /// The next steps have been done: stop reminding.
    func finishSetup(_ app: InstalledApp) {
        guard let index = installed.firstIndex(where: { $0.id == app.id }) else { return }
        installed[index].setupPending = nil
        do { try save() } catch { lastError = error.localizedDescription }
    }

    #if TEST_ADDRESSES
    /// Test addresses in /etc/hosts: those of the installed apps set to test on this Mac, plus any extra.
    func applyTestAddresses(adding extra: String? = nil, model: AppModel) async throws {
        var names = installed.filter { $0.testOnThisMac == true }.map(\.domain) + (extra.map { [$0] } ?? [])
        #if SIGN_IN
        if let signIn = model.controller(id: "signin")?.module as? SignInModule, signIn.settings.portalIsTest, !signIn.settings.portalDomain.isEmpty {
            names.append(signIn.settings.portalDomain)
        }
        #endif
        try await model.helper.setLocalHostNames(names)
    }
    #else
    /// Test addresses aren't part of this edition.
    func applyTestAddresses(adding extra: String? = nil, model: AppModel) async throws {}
    #endif

    // MARK: - WordPress

    static let wordPressSteps = [
        "Check what WordPress needs",
        "Download WordPress and check it",
        "Unpack it into the website's folder",
        "Create its database",
        "Set up WordPress",
        "Create the website",
    ]

    /// Installs WordPress. If a step fails, what was made so far is removed again.
    func installWordPress(_ request: WordPressRequest, model: AppModel) async -> Bool {
        guard !isWorking, Edition.allows("wordpress") else { return false }
        isWorking = true
        lastError = nil
        steps = Self.wordPressSteps.enumerated().map { Step(id: $0.offset, title: $0.element) }
        defer { isWorking = false }

        var createdFolder = false
        var database: (name: String, user: String)?
        let secrets = [request.adminPassword]
        var dbPassword = ""

        func step(_ index: Int, _ body: () async throws -> Void) async throws {
            steps[index].state = .working
            do {
                try await body()
                steps[index].state = .done
            } catch {
                steps[index].state = .failed
                throw error
            }
        }

        do {
            guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule,
                  let phpController = model.controller(id: "php"), let php = phpController.module as? PHPModule,
                  let mariadbController = model.controller(id: "mariadb"), let mariadb = mariadbController.module as? MariaDBModule,
                  let prefix = model.homebrew.prefix else {
                throw MacServError("MacServ's Web, PHP and MariaDB are needed.")
            }
            let wp = "\(prefix)/bin/wp"

            try await step(0) {
                try request.validate()
                guard apache.isPackageInstalled else { throw MacServError("Install Web first (Web › Install).") }
                guard phpController.isPackageInstalled, php.settings.versions.first != nil else { throw MacServError("Install PHP first (Web › PHP › Install).") }
                guard mariadbController.isRunning else { throw MacServError("Start MariaDB first: WordPress keeps its content there.") }
                guard model.helper.isReady else { throw MacServError("MacServ's helper needs to be enabled.") }
                let names = ([web.settings.defaultSite] + web.settings.sites).flatMap { [$0.domainName] + $0.serverAliases }.map { $0.lowercased() }
                guard !names.contains(request.domain.lowercased()) else { throw MacServError("A website called \(request.domain) already exists.") }
                if FileManager.default.fileExists(atPath: request.folder),
                   !((try? FileManager.default.contentsOfDirectory(atPath: request.folder)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
                    throw MacServError("\(request.folder) already has files in it. Choose an empty or new folder.")
                }
                if !FileManager.default.isExecutableFile(atPath: wp) {
                    try await model.homebrew.install(["wp-cli"])
                }
            }

            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-wordpress-\(UUID().uuidString.prefix(6))").path
            try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: scratch) }

            try await step(1) {
                let archive = "\(scratch)/latest.tar.gz"
                let download = try await ProcessRunner.run("/usr/bin/curl", ["-fsSL", "--max-time", "600", "-o", archive, "https://wordpress.org/latest.tar.gz"], timeout: .seconds(620))
                guard download.exitCode == 0 else { throw MacServError("Couldn't download WordPress: \(download.stderr)") }
                let published = try await ProcessRunner.run("/usr/bin/curl", ["-fsSL", "--max-time", "30", "https://wordpress.org/latest.tar.gz.sha1"], timeout: .seconds(40))
                let actual = try await ProcessRunner.run("/usr/bin/shasum", ["-a", "1", archive], timeout: .seconds(30))
                let expected = published.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                guard published.exitCode == 0, expected.count == 40, actual.stdout.hasPrefix(expected) else {
                    throw MacServError("The download didn't match WordPress's published checksum, so it wasn't used.")
                }
            }

            try await step(2) {
                if !FileManager.default.fileExists(atPath: request.folder) {
                    try FileManager.default.createDirectory(atPath: request.folder, withIntermediateDirectories: true)
                    createdFolder = true
                }
                let unpack = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", "\(scratch)/latest.tar.gz", "-C", request.folder, "--strip-components=1"], timeout: .seconds(120))
                guard unpack.exitCode == 0 else { throw MacServError("Couldn't unpack WordPress: \(unpack.stderr)") }
            }

            try await step(3) {
                let taken = Set(((try? await mariadb.databases(in: model.context)) ?? []).map(\.name))
                let name = WordPressRequest.databaseName(for: request.domain, taken: taken)
                guard let credentials = try await mariadb.createDatabase(name, withUser: true, in: model.context) else {
                    throw MacServError("The database user wasn't created.")
                }
                database = (name, credentials.user)
                dbPassword = credentials.password
            }

            let https = model.certificates.readyCertificates.first { model.certificates.info[$0.id]?.covers(request.domain) == true }
            let url = "\(https == nil ? "http" : "https")://\(request.domain)"
            try await step(4) {
                // Passwords go in through standard input (--prompt), never the command line. WP-CLI
                // repeats them in its output, so that's never logged, and errors are redacted.
                let environment = Homebrew.environment
                let allSecrets = secrets + [dbPassword]
                let config = try await ProcessRunner.run(wp, ["config", "create", "--path=\(request.folder)", "--dbname=\(database!.name)",
                                                              "--dbuser=\(database!.user)", "--dbhost=localhost:\(MariaDBPaths.socket)", "--prompt=dbpass"],
                                                         environment: environment, input: Data((dbPassword + "\n").utf8), timeout: .seconds(60))
                guard config.exitCode == 0 else {
                    throw MacServError("WordPress couldn't be configured: \(WordPressRequest.redact(config.combinedOutput, secrets: allSecrets))")
                }
                let install = try await ProcessRunner.run(wp, ["core", "install", "--path=\(request.folder)", "--url=\(url)", "--title=\(request.title)",
                                                               "--admin_user=\(request.adminUser)", "--admin_email=\(request.adminEmail)",
                                                               "--skip-email", "--prompt=admin_password"],
                                                          environment: environment, input: Data((request.adminPassword + "\n").utf8), timeout: .seconds(180))
                guard install.exitCode == 0 else {
                    throw MacServError("WordPress couldn't be installed: \(WordPressRequest.redact(install.combinedOutput, secrets: allSecrets))")
                }
            }

            var site = WebSite()
            try await step(5) {
                if request.testOnThisMac { try await self.applyTestAddresses(adding: request.domain, model: model) }
                site.domainName = request.domain
                site.documentRoot = request.folder
                site.directoryIndex = ["index.php", "index.html"]
                site.phpVersion = php.settings.versions.first!.formula
                site.phpIsolated = true
                site.allowOverrides = true   // WordPress's .htaccess, for tidy links
                if let https {
                    site.https = true
                    site.certificateID = https.id
                    site.redirectToHTTPS = true
                }
                var settings = web.settings
                settings.sites.append(site)
                try settings.validate()
                try web.update(settings)
                guard await apache.applySettings() else {
                    throw MacServError(apache.lastError ?? "The website couldn't be set up.")
                }
                if phpController.isPackageInstalled, await !phpController.applySettings() {
                    throw MacServError(phpController.lastError ?? "PHP couldn't be set up for the website.")
                }
                // The new site should work straight away.
                if !phpController.isRunning { await phpController.start() }
                if !apache.isRunning { await apache.start() }
            }

            let version = (try? String(contentsOfFile: "\(request.folder)/wp-includes/version.php", encoding: .utf8))?
                .split(separator: "\n").first { $0.contains("$wp_version =") }?
                .split(separator: "'").dropFirst().first.map(String.init) ?? ""
            installed.append(InstalledApp(appID: "wordpress", name: request.title, domain: request.domain, folder: request.folder,
                                          websiteID: site.id, database: database?.name ?? "", databaseUser: database?.user ?? "",
                                          url: url + "/", adminURL: url + "/wp-admin/", installedVersion: version,
                                          testOnThisMac: request.testOnThisMac ? true : nil))
            try save()
            activity.add("Apps", "Installed WordPress \(version) at \(url).")
            return true
        } catch {
            lastError = error.localizedDescription
            activity.add("Apps", "WordPress wasn't installed: \(error.localizedDescription)", isError: true)
            // Put things back: the database and its user, and the folder if MacServ made it.
            if let database, let mariadb = model.controller(id: "mariadb")?.module as? MariaDBModule {
                try? await mariadb.dropDatabase(database.name, in: model.context)
                if let user = (try? await mariadb.users(in: model.context))?.first(where: { $0.name == database.user }) {
                    try? await mariadb.dropUser(user, in: model.context)
                }
            }
            if createdFolder { try? FileManager.default.removeItem(atPath: request.folder) }
            if request.testOnThisMac { try? await applyTestAddresses(model: model) }
            return false
        }
    }

    // MARK: - Removing

    /// Removes an app: its website, container or services, database and database user, its
    /// account, and moves its folder to the Trash (so it can still be recovered). Container data
    /// volumes and PostgreSQL databases are kept, as they hold its data.
    func remove(_ app: InstalledApp, model: AppModel) async {
        guard !isWorking else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        do {
            for label in app.daemonLabels ?? [] { try await model.helper.removeDaemon(label) }
            if let label = app.launchAgentLabel { await Self.removeLaunchAgent(label, path: Self.jellyfinAgentPath) }
            if let id = app.containerID, let container = model.containers.containers.first(where: { $0.id == id }) {
                if let error = await model.containers.delete(container) { throw MacServError(error) }
            }
            var account = app.account
            if let websiteID = app.websiteID, let siteAccount = try await model.removeWebsite(websiteID) {
                account = siteAccount
            }
            if let mariadb = model.controller(id: "mariadb")?.module as? MariaDBModule, !app.database.isEmpty {
                try? await mariadb.dropDatabase(app.database, in: model.context)
                if let user = (try? await mariadb.users(in: model.context))?.first(where: { $0.name == app.databaseUser }) {
                    try? await mariadb.dropUser(user, in: model.context)
                }
            }
            // Its Valkey keys are only a cache and queue: cleared, so the next app starts empty.
            if let number = app.valkeyDatabase, let valkey = model.controller(id: "valkey")?.module as? ValkeyModule {
                _ = try? await valkey.command(["-n", "\(number)", "FLUSHDB"], in: model.context)
            }
            // While you still have access to the files through the account's folder permissions.
            if !app.folder.isEmpty, FileManager.default.fileExists(atPath: app.folder) {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: app.folder), resultingItemURL: nil)
            }
            var accountLeft: String?
            if let account {
                do { try await model.helper.deleteSiteAccount(account) } catch { accountLeft = "\(account): \(error.localizedDescription)" }
            }
            if let folder = app.rootFolder { try await model.helper.removeFile(folder) }
            if let id = app.testCertificateID { try? await model.certificates.delete(id) }
            installed.removeAll { $0.id == app.id }
            try save()
            if app.testOnThisMac == true { try? await applyTestAddresses(model: model) }
            var kept = app.folder.isEmpty ? "" : " Its files are in the Trash."
            if app.containerID != nil { kept += " Its container's volumes are kept (Containers › Volumes)." }
            if let database = app.postgresDatabase { kept += " Its PostgreSQL database \(database) is kept (PostgreSQL › Databases)." }
            if let folder = app.dataFolder { kept += " Its files in \(folder) are kept." }
            activity.add("Apps", "Removed \(app.name).\(kept)")
            if let accountLeft {
                lastError = "\(app.name) was removed, but its hidden account was left. \(accountLeft)"
                activity.add("Apps", lastError!, isError: true)
            }
        } catch {
            lastError = "Couldn't remove \(app.name): \(error.localizedDescription)"
            activity.add("Apps", lastError!, isError: true)
        }
    }
}
#endif
