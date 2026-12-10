import AppKit
import Foundation

/// Installs the apps other than WordPress: Forgejo (a Homebrew service), the container apps and
/// Jellyfin (a Mac app). Each gets its own website; if a step fails, what was made so far is undone.
extension AppsStore {
    static func stepTitles(for definition: AppDefinition) -> [String] { AppRecipes.stepTitles(for: definition) }

    /// Updates a step's state around its work.
    func runStep(_ index: Int, _ body: () async throws -> Void) async throws {
        steps[index].state = .working
        do {
            try await body()
            steps[index].state = .done
        } catch {
            steps[index].state = .failed
            throw error
        }
    }

    func install(_ request: AppRequest, model: AppModel) async -> Bool {
        guard let definition = AppDefinition.named(request.appID), !isWorking else { return false }
        isWorking = true
        lastError = nil
        oneTimeSecret = nil
        steps = Self.stepTitles(for: definition).enumerated().map { Step(id: $0.offset, title: $0.element) }
        defer { isWorking = false }

        var app = InstalledApp(appID: definition.id, name: definition.name, domain: request.domain)
        app.testOnThisMac = request.testOnThisMac ? true : nil
        var undo: [@MainActor () async -> Void] = []

        do {
            guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule else {
                throw MacServError("MacServ's Web service is needed.")
            }
            var certificateID: UUID?

            try await runStep(0) {
                try request.validate(definition)
                guard apache.isPackageInstalled else { throw MacServError("Install Web first (Web › Install).") }
                guard model.helper.isReady else { throw MacServError("MacServ's helper needs to be enabled (Settings › Helper).") }
                let names = ([web.settings.defaultSite] + web.settings.sites).flatMap { [$0.domainName] + $0.serverAliases }.map { $0.lowercased() }
                guard !names.contains(request.domain.lowercased()) else { throw MacServError("A website called \(request.domain) already exists.") }
                let covered = model.certificates.readyCertificates.first { model.certificates.info[$0.id]?.covers(request.domain) == true }
                if definition.needsHTTPS, covered == nil, !request.testOnThisMac {
                    throw MacServError("\(definition.name) only works over HTTPS. Get a certificate for \(request.domain) first in Certificates (Let's Encrypt's are free), then install it.")
                }
                certificateID = covered?.id
                try await checkRequirements(definition, request: request, model: model)
            }

            try await runStep(1) {
                if request.testOnThisMac {
                    try await applyTestAddresses(adding: request.domain, model: model)
                    undo.append { try? await self.applyTestAddresses(model: model) }
                    if certificateID == nil {
                        // A test address gets its own certificate, trusted on this Mac, so it can use HTTPS.
                        let id = try await model.certificates.createSelfSigned(name: "Test: \(request.domain)", domains: [request.domain])
                        app.testCertificateID = id
                        certificateID = id
                        undo.append { try? await model.certificates.delete(id) }
                        do {
                            try await model.certificates.trustOnThisMac(id)
                        } catch {
                            activity.add("Apps", "The test certificate for \(request.domain) isn't trusted, so browsers will warn about it: \(error.localizedDescription)")
                        }
                    }
                }
            }
            let siteURL = "\(certificateID == nil ? "http" : "https")://\(request.domain)"
            app.url = siteURL + "/"
            app.adminURL = siteURL + "/"

            var site = WebSite()
            site.domainName = request.domain
            if let certificateID {
                site.https = true
                site.certificateID = certificateID
                site.redirectToHTTPS = true
            }

            switch definition.kind {
            case .container:
                try await installContainerApp(definition, request: request, siteURL: siteURL, app: &app, undo: &undo, model: model)
            case .homebrewService:
                switch definition.id {
                case "sftpgo":
                    try await installSFTPGo(request, app: &app, undo: &undo, model: model)
                #if DNS_SERVER
                case "adguard":
                    try await installAdGuard(request, app: &app, undo: &undo, model: model)
                #endif
                default:
                    try await installForgejo(request, siteURL: siteURL, app: &app, undo: &undo, model: model)
                }
            case .macApp:
                try await installJellyfin(app: &app, undo: &undo, model: model)
            case .nativePHP:
                throw MacServError("\(definition.name) installs with its own installer.")
            }

            try await runStep(steps.count - 1) {
                site.proxyTarget = "http://127.0.0.1:\(app.port ?? 0)"
                try await addWebsite(site, model: model)
                app.websiteID = site.id
            }
            if let websiteID = app.websiteID {
                undo.append { _ = try? await self.removeWebsite(websiteID, model: model) }
            }

            if !definition.nextSteps.isEmpty { app.setupPending = true }
            installed.append(app)
            do { try save() } catch { installed.removeAll { $0.id == app.id }; throw error }
            activity.add("Apps", "Installed \(definition.name) at \(siteURL).")
            return true
        } catch {
            lastError = error.localizedDescription
            oneTimeSecret = nil
            activity.add("Apps", "\(definition.name) wasn't installed: \(error.localizedDescription)", isError: true)
            for step in undo.reversed() { await step() }
            return false
        }
    }

    // MARK: - Shared pieces

    private func checkRequirements(_ definition: AppDefinition, request: AppRequest, model: AppModel) async throws {
        switch definition.kind {
        case .container:
            if !model.containers.isInstalled {
                try await model.homebrew.install(["container"])
                await model.containers.refresh()
            }
        #if DNS_SERVER
        case .homebrewService where definition.id == "adguard":
            guard !installed.contains(where: { $0.appID == "adguard" }) else { throw MacServError("AdGuard Home is already installed. It can only run once on a Mac.") }
            guard AdGuardRecipe.networkAddresses().contains(request.dnsAddress) else {
                throw MacServError("\(request.dnsAddress) isn't one of this Mac's network addresses (\(AdGuardRecipe.networkAddresses().joined(separator: ", "))).")
            }
            guard let prefix = model.homebrew.prefix, FileManager.default.isExecutableFile(atPath: "\(prefix)/opt/httpd/bin/htpasswd") else {
                throw MacServError("Install Web first (Web › Install).")
            }
        #endif
        case .homebrewService:
            guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
            guard case .homebrewFormula(let formula) = definition.controls.updates else { throw MacServError("MacServ doesn't know how to install \(definition.name).") }
            if !FileManager.default.isExecutableFile(atPath: "\(prefix)/opt/\(formula)/bin/\(formula)") {
                try await model.homebrew.install([formula])
            }
            try Self.checkEmptyFolder(AppRequest.folder(for: request.domain))
            if definition.id == "sftpgo" {
                guard !installed.contains(where: { $0.appID == "sftpgo" }) else { throw MacServError("SFTPGo is already installed. It can only run once on a Mac (it uses port \(AppRecipes.sftpPort)).") }
                guard !SystemChecks.isPortInUse(AppRecipes.sftpPort) else { throw MacServError("Port \(AppRecipes.sftpPort), which SFTPGo uses for SFTP, is already in use.") }
            }
        case .macApp:
            if !FileManager.default.fileExists(atPath: Self.jellyfinApp) {
                try await model.homebrew.install(["--cask", "jellyfin"])
            }
            guard FileManager.default.fileExists(atPath: Self.jellyfinApp) else { throw MacServError("Jellyfin didn't install into Applications.") }
        case .nativePHP:
            break
        }
    }

    private static func checkEmptyFolder(_ folder: String) throws {
        if FileManager.default.fileExists(atPath: folder),
           !((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
            throw MacServError("\(folder) already has files in it. Move them away first.")
        }
    }

    /// Adds a website and applies Web (and PHP, which runs websites' PHP accounts).
    func addWebsite(_ site: WebSite, model: AppModel) async throws {
        guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule else { throw MacServError("Web isn't available.") }
        var settings = web.settings
        settings.sites.append(site)
        try settings.validate()
        try web.update(settings)
        guard await apache.applySettings() else {
            settings.sites.removeAll { $0.id == site.id }
            try? web.update(settings)
            _ = await apache.applySettings()
            throw MacServError(apache.lastError ?? "The website couldn't be set up.")
        }
        if let php = model.controller(id: "php"), php.isPackageInstalled, !site.phpVersion.isEmpty {
            guard await php.applySettings() else { throw MacServError(php.lastError ?? "PHP couldn't be set up for the website.") }
            if !php.isRunning { await php.start() }
        }
        if !apache.isRunning { await apache.start() }
    }

    /// Removes a website, then applies Web and PHP. Returns its PHP account name, if it had one.
    @discardableResult
    func removeWebsite(_ id: UUID, model: AppModel) async throws -> String? {
        guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule else { return nil }
        var settings = web.settings
        let site = settings.sites.first { $0.id == id }
        settings.sites.removeAll { $0.id == id }
        try web.update(settings)
        _ = await apache.applySettings()
        if let php = model.controller(id: "php"), php.isPackageInstalled { _ = await php.applySettings() }
        return site.flatMap { $0.usesIsolatedPHP ? $0.phpAccount : nil }
    }

    /// Waits until something answers HTTP on the port (any status).
    func waitForAnswer(port: Int, seconds: Int, what: String) async throws {
        for _ in 0..<seconds {
            let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "2", "http://127.0.0.1:\(port)/"],
                                                      timeout: .seconds(5))
            if let code = result?.stdout, code != "000", !code.isEmpty { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("\(what) didn't start answering within \(seconds / 60) minutes. Its log may say why.")
    }

    private var reservedPorts: Set<Int> { Set(installed.compactMap(\.port)).union([Self.jellyfinPort]) }

    // MARK: - Containers

    private func installContainerApp(_ definition: AppDefinition, request: AppRequest, siteURL: String, app: inout InstalledApp,
                                     undo: inout [@MainActor () async -> Void], model: AppModel) async throws {
        guard let recipe = AppRecipes.containers[definition.id] else { throw MacServError("MacServ doesn't know how to set up \(definition.name).") }
        // Running, so the volumes that already exist are known (a reinstall reuses them).
        if !model.containers.systemRunning { await model.containers.startSystem() }
        guard model.containers.systemRunning else { throw MacServError(model.containers.lastError ?? "The container services didn't start.") }
        // Worked out once: the database, volumes and container all follow it.
        let containerName = AppRecipes.containerName(appID: definition.id, others: model.containers.containers)
        var services = AppRecipes.ContainerServices()
        app.profileVersion = ProfileCatalog.shared.all.first { $0.profile.id == definition.id }?.profile.version
        for name in recipe.secrets { services.secrets[name] = MariaDBSQL.generatePassword(length: 48) }
        var step = 2
        if !recipe.needs.isEmpty {
            var made: (name: String, password: String, port: Int)?
            var valkey: (password: String, port: Int, database: Int)?
            let name = AppRecipes.databaseName(containerName: containerName)
            try await runStep(step) {
                if recipe.needs.contains(.postgresql) {
                    let postgres = try await prepareMacService("postgresql", model: model)
                    guard let module = postgres.module as? PostgreSQLModule else { throw MacServError("PostgreSQL isn't available.") }
                    // Named after its container, like its volumes: a reinstall picks up the same
                    // data, with a new password.
                    if let formula = recipe.postgresExtensionFormula {
                        try await self.installExtensionPackage(formula, for: module, model: model)
                    }
                    if let existing = try await module.databases(in: model.context).first(where: { $0.name == name }) {
                        guard existing.owner == name else { throw MacServError("PostgreSQL already has a database called \(name), owned by someone else. Delete or rename it first.") }
                        made = (name, try await module.resetPassword(role: name, in: model.context), module.settings.port)
                        activity.add("Apps", "Reusing the PostgreSQL database \(name) from an earlier install of \(definition.name).")
                    } else {
                        made = (name, try await module.createDatabase(name, in: model.context), module.settings.port)
                        undo.append {
                            if let module = model.controller(id: "postgresql")?.module as? PostgreSQLModule {
                                try? await module.dropDatabase(.init(name: name, bytes: 0, owner: name), in: model.context)
                            }
                        }
                    }
                    if !recipe.postgresExtensions.isEmpty {
                        // Made by your administrator role: some (pgvector) need a superuser.
                        try await module.query(AppRecipes.createExtensions(recipe.postgresExtensions), database: name, in: model.context)
                    }
                }
                if recipe.needs.contains(.valkey) {
                    let controller = try await prepareMacService("valkey", model: model)
                    guard let module = controller.module as? ValkeyModule, let password = module.password else {
                        throw MacServError("Couldn't read Valkey's password from your keychain.")
                    }
                    // Each app keeps its keys in its own numbered database (Valkey has 16).
                    let used = Set(self.installed.compactMap(\.valkeyDatabase))
                    guard let number = (1...15).first(where: { !used.contains($0) }) else {
                        throw MacServError("Valkey's 15 databases for apps are all in use. Remove an app that uses Valkey first.")
                    }
                    valkey = (password, module.settings.port, number)
                }
            }
            app.postgresDatabase = made?.name
            app.valkeyDatabase = valkey?.database
            services.database = made
            services.valkey = valkey
            step += 1
        }
        if !recipe.folders.isEmpty {
            // Its files, in a folder on this Mac: kept when the app is removed, and used again if
            // it's installed at the same address.
            let folder = AppRequest.folder(for: request.domain)
            for item in recipe.folders {
                if let chosen = request.folders[item.name] {
                    // One you already have: it must still be there, and MacServ leaves it as it is.
                    try AppRequest.checkChosenFolder(chosen, label: definition.choosableFolders.first { $0.name == item.name }?.label ?? item.name)
                } else {
                    try FileManager.default.createDirectory(atPath: AppRecipes.folderPath(folder, item.name), withIntermediateDirectories: true)
                }
            }
            services.folder = folder
            // Its own folder, if it has one (chosen folders are yours, so they aren't its data folder).
            if recipe.folders.contains(where: { request.folders[$0.name] == nil }) { app.dataFolder = folder }
        }
        let container = AppRecipes.container(appID: definition.id, name: containerName, recipe: recipe, siteURL: siteURL, request: request,
                                             others: model.containers.containers, excludingPorts: reservedPorts, services: services)
        // Volumes this install makes are removed if it fails; ones from an earlier install stay.
        let newVolumes = !container.volumeNames.contains(where: Set(model.containers.volumes.map(\.name)).contains)
        app.containerID = container.id
        app.port = container.ports.first?.hostPort
        let port = container.ports[0].hostPort
        func apply(_ container: ManagedContainer) async throws {
            if let error = await model.containers.apply(container) { throw MacServError(error) }
        }
        try await runStep(step) {
            do {
                try await apply(container)
            } catch {
                if model.containers.containers.contains(where: { $0.id == container.id }) { await model.containers.delete(container) }
                throw error
            }
        }
        undo.append { await model.containers.delete(container, deleteVolumes: newVolumes) }
        try await runStep(step + 1) {
            try await waitForAnswer(port: port, seconds: 300, what: definition.name)
            if let ready = recipe.ready {
                // Some apps set themselves up on first start, before they're usable.
                var isReady = false
                for _ in 0..<(ready.seconds / 3) where !isReady {
                    let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "--max-time", "5", "-H", "Host: \(request.domain)",
                                                                                "http://127.0.0.1:\(port)\(ready.path)"], timeout: .seconds(10))
                    isReady = result?.stdout.contains(ready.contains) == true
                    if !isReady { try await Task.sleep(for: .seconds(3)) }
                }
                guard isReady else { throw MacServError("\(definition.name) didn't finish setting itself up. Its log (Containers › \(container.name) › Logs) may say why.") }
            }
            if recipe.afterStart == "immich", let note = try await ImmichSetup.firstRun(port: port, request: request) {
                activity.add("Apps", note)
            }
            if !recipe.setupOnlyVariables.isEmpty {
                // The administrator's password was only needed for that first start: recreate the
                // container without it (its data stays in the volume), so it isn't kept in settings.
                var cleaned = container
                cleaned.environment.removeAll { recipe.setupOnlyVariables.contains($0.name) }
                try await apply(cleaned)
                try await waitForAnswer(port: port, seconds: 300, what: definition.name)
            }
        }
        var shown: [String] = []
        if let name = recipe.shownSecret, let value = services.secrets[name] {
            shown.append("\(definition.name)'s secret: \(value)\n(It's also in Containers › \(container.name) › Environment.)")
        }
        if let wanted = recipe.logValue {
            // Some apps make up a first password and only write it in their log.
            var found: String?
            for _ in 0..<max(1, wanted.seconds / 3) where found == nil {
                found = await AppRecipes.logValueInBackground(wanted.pattern, in: await model.containers.logs(container, lines: 500))
                if found == nil { try? await Task.sleep(for: .seconds(3)) }
            }
            if let found {
                shown.append("\(wanted.label): \(found)")
            } else {
                activity.add("Apps", "\(definition.name)'s \(wanted.label.lowercased()) wasn't in its log yet. Look in Containers › \(container.name) › Logs.")
                shown.append("\(wanted.label): not in its log yet. Look in Containers › \(container.name) › Logs.")
            }
        }
        if !shown.isEmpty { oneTimeSecret = shown.joined(separator: "\n\n") }
    }

    /// Installs a Homebrew package of PostgreSQL extensions (such as pgvector) if PostgreSQL
    /// doesn't have it yet. Homebrew builds them for its newest PostgreSQL versions only.
    func installExtensionPackage(_ formula: String, for module: PostgreSQLModule, model: AppModel) async throws {
        guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
        let marker = formula == "pgvector" ? "vector.control" : "\(formula).control"
        let extensions = "\(prefix)/opt/\(module.settings.formula)/share/\(module.settings.formula)/extension"
        let linked = "\(prefix)/share/\(module.settings.formula)/extension"
        if [extensions, linked].contains(where: { FileManager.default.fileExists(atPath: "\($0)/\(marker)") }) { return }
        try await model.homebrew.install([formula])
        guard [extensions, linked].contains(where: { FileManager.default.fileExists(atPath: "\($0)/\(marker)") }) else {
            throw MacServError("Homebrew's \(formula) isn't built for \(module.settings.formula), so this app can't use it. It needs PostgreSQL 18 or later.")
        }
        activity.add("Apps", "Installed \(formula) for PostgreSQL.")
    }

    /// Turns on, installs and starts PostgreSQL or Valkey on this Mac if needed, and lets
    /// containers reach it. Says what it changed in Activity.
    func prepareMacService(_ id: String, model: AppModel) async throws -> ServiceController {
        guard let component = Component(rawValue: id), let controller = model.services.first(where: { $0.id == id }) else {
            throw MacServError("MacServ can't find its \(id) service.")
        }
        let name = controller.module.displayName
        if !model.components.isEnabled(component) {
            model.components.set(component, enabled: true)
            activity.add("Apps", "Turned on \(name) (Settings › Components), which the app needs.")
        }
        if !controller.isPackageInstalled {
            await controller.install()
            guard controller.isPackageInstalled else { throw MacServError(controller.lastError ?? "\(name) couldn't be installed.") }
        }
        if let postgres = controller.module as? PostgreSQLModule, !postgres.settings.allowContainers {
            var settings = postgres.settings
            settings.allowContainers = true
            try postgres.update(settings)
            guard await controller.applySettings() else { throw MacServError(controller.lastError ?? "PostgreSQL's settings couldn't be changed.") }
            activity.add("Apps", "Let containers connect to PostgreSQL (PostgreSQL › Settings), with their own passwords.")
        }
        if let valkey = controller.module as? ValkeyModule, !valkey.settings.allowOtherConnections {
            var settings = valkey.settings
            settings.allowOtherConnections = true
            try valkey.update(settings)
            guard await controller.applySettings() else { throw MacServError(controller.lastError ?? "Valkey's settings couldn't be changed.") }
            activity.add("Apps", "Let containers connect to Valkey (Valkey › Settings). Every connection still needs its password.")
        }
        await controller.refreshStatus(includeConflicts: false)
        if !controller.isRunning {
            await controller.start()
            guard controller.isRunning else { throw MacServError(controller.lastError ?? "\(name) didn't start.") }
        }
        return controller
    }

    // MARK: - Forgejo

    private func installForgejo(_ request: AppRequest, siteURL: String, app: inout InstalledApp,
                                undo: inout [@MainActor () async -> Void], model: AppModel) async throws {
        guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
        let forgejo = "\(prefix)/opt/forgejo/bin/forgejo"
        let work = AppRequest.folder(for: request.domain)
        let config = "\(work)/custom/conf/app.ini"
        let account = SiteAccounts.name(for: app.id)
        let port = AppRecipes.freePort(excluding: reservedPorts.union(model.containers.containers.flatMap { $0.ports.map(\.hostPort) }))
        let label = MSConstants.managedLabelPrefix + "app-forgejo-\(account.dropFirst(3))"
        app.folder = work
        app.port = port
        app.account = account
        app.daemonLabels = [label]

        try await runStep(2) {
            func secret(_ kind: String) async throws -> String {
                let result = try await ProcessRunner.run(forgejo, ["generate", "secret", kind], timeout: .seconds(30))
                let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                guard result.exitCode == 0, !value.isEmpty, !value.contains(where: \.isNewline) else { throw MacServError("Forgejo couldn't make its secret keys.") }
                return value
            }
            var settings = AppRecipes.ForgejoSettings(
                domain: request.domain, rootURL: siteURL + "/", port: port, workPath: work, runUser: NSUserName(),
                secretKey: try await secret("SECRET_KEY"), internalToken: try await secret("INTERNAL_TOKEN"),
                jwtSecret: try await secret("JWT_SECRET"), lfsJWTSecret: try await secret("JWT_SECRET"))
            let createdFolder = !FileManager.default.fileExists(atPath: work)
            for folder in ["custom/conf", "data/home", "repositories", "log"] {
                try FileManager.default.createDirectory(atPath: "\(work)/\(folder)", withIntermediateDirectories: true)
            }
            undo.append { if createdFolder { try? FileManager.default.trashItem(at: URL(fileURLWithPath: work), resultingItemURL: nil) } }
            // Forgejo only runs as RUN_USER: you, while MacServ sets it up; then its own account.
            try Data(AppRecipes.forgejoConfig(settings).utf8).write(to: URL(fileURLWithPath: config))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config)
            let migrate = try await ProcessRunner.run(forgejo, ["migrate", "-c", config, "-w", work], timeout: .seconds(180))
            guard migrate.exitCode == 0 else { throw MacServError("Forgejo couldn't set up its database: \(migrate.combinedOutput.suffix(500))") }
            // A random password, never on a command line; it's shown once and must be changed at first login.
            let admin = try await ProcessRunner.run(forgejo, ["admin", "user", "create", "-c", config, "-w", work, "--admin",
                                                              "--username", request.adminUser, "--email", request.adminEmail,
                                                              "--random-password", "--must-change-password"], timeout: .seconds(60))
            guard admin.exitCode == 0, let password = AppRecipes.forgejoGeneratedPassword(admin.stdout) else {
                throw MacServError("Forgejo couldn't create its administrator. \(admin.stderr.split(separator: "\n").last.map(String.init) ?? "")")
            }
            oneTimeSecret = "Administrator: \(request.adminUser)\nOne-time password: \(password)"
            settings.runUser = account
            try Data(AppRecipes.forgejoConfig(settings).utf8).write(to: URL(fileURLWithPath: config))

            try await model.helper.createSiteAccount(account)
            undo.append { try? await model.helper.deleteSiteAccount(account) }
            try await model.helper.prepareSiteFolder(work, account: account, admin: NSUserName(), webServerCanRead: false)
        }

        try await runStep(3) {
            let spec = DaemonSpec(label: label, programArguments: [forgejo, "web", "-c", config, "-w", work],
                                  userName: account, workingDirectory: work,
                                  environment: ["HOME": "\(work)/data/home", "USER": account, "PATH": "\(prefix)/bin:/usr/bin:/bin:/usr/sbin:/sbin"],
                                  keepAlive: true, runAtLoad: true)
            try await model.helper.installDaemon(spec)
            undo.append { try? await model.helper.removeDaemon(label) }
            try await model.helper.startDaemon(label)
            try await waitForAnswer(port: port, seconds: 120, what: "Forgejo")
        }
    }

    // MARK: - SFTPGo

    private func installSFTPGo(_ request: AppRequest, app: inout InstalledApp,
                               undo: inout [@MainActor () async -> Void], model: AppModel) async throws {
        guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
        let sftpgo = "\(prefix)/opt/sftpgo/bin/sftpgo"
        let work = AppRequest.folder(for: request.domain)
        let account = SiteAccounts.name(for: app.id)
        let port = AppRecipes.freePort(excluding: reservedPorts.union(model.containers.containers.flatMap { $0.ports.map(\.hostPort) }))
        let label = MSConstants.managedLabelPrefix + "app-sftpgo-\(account.dropFirst(3))"
        let arguments = [sftpgo, "serve", "--config-dir", work, "--log-file-path", "\(work)/sftpgo.log"]
        app.folder = work
        app.port = port
        app.account = account
        app.daemonLabels = [label]

        try await runStep(2) {
            let createdFolder = !FileManager.default.fileExists(atPath: work)
            try FileManager.default.createDirectory(atPath: "\(work)/users", withIntermediateDirectories: true)
            undo.append { if createdFolder { try? FileManager.default.trashItem(at: URL(fileURLWithPath: work), resultingItemURL: nil) } }
            let config = AppRecipes.sftpgoConfig(homebrewPrefix: prefix, workPath: work, httpPort: port)
            try Data(config.utf8).write(to: URL(fileURLWithPath: "\(work)/sftpgo.json"))
            let setup = try await ProcessRunner.run(sftpgo, ["initprovider", "--config-dir", work], timeout: .seconds(60))
            guard setup.exitCode == 0 else { throw MacServError("SFTPGo couldn't set up its database: \(setup.combinedOutput.suffix(500))") }

            // SFTPGo makes its first administrator when it starts with these set (and none exists
            // yet). They're given to one short run as you, never to the service, whose settings
            // anyone on the Mac can read.
            let first = Process()
            first.executableURL = URL(fileURLWithPath: sftpgo)
            first.arguments = Array(arguments.dropFirst())
            first.currentDirectoryURL = URL(fileURLWithPath: work)
            first.environment = ProcessInfo.processInfo.environment.merging([
                "SFTPGO_DATA_PROVIDER__CREATE_DEFAULT_ADMIN": "true",
                "SFTPGO_DEFAULT_ADMIN_USERNAME": request.adminUser,
                "SFTPGO_DEFAULT_ADMIN_PASSWORD": request.adminPassword,
            ]) { $1 }
            first.standardOutput = FileHandle.nullDevice
            first.standardError = FileHandle.nullDevice
            try first.run()
            var created = false
            for _ in 0..<60 where !created && first.isRunning {
                // Signing in proves the administrator exists; curl reads the password from standard input.
                let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "--max-time", "3", "-K", "-", "http://127.0.0.1:\(port)/api/v2/token"],
                                                          input: Data(AppRecipes.curlConfigUser(request.adminUser, request.adminPassword).utf8),
                                                          timeout: .seconds(10))
                created = result?.stdout.contains("access_token") == true
                if !created { try? await Task.sleep(for: .milliseconds(500)) }
            }
            await ProcessRunner.stop(first)
            guard created else { throw MacServError("SFTPGo didn't create its administrator. Its log (\(work)/sftpgo.log) may say why.") }

            try await model.helper.createSiteAccount(account)
            undo.append { try? await model.helper.deleteSiteAccount(account) }
        }

        try await runStep(3) {
            // After the first run has stopped, so the account owns everything it made.
            try await model.helper.prepareSiteFolder(work, account: account, admin: NSUserName(), webServerCanRead: false)
            let spec = DaemonSpec(label: label, programArguments: arguments, userName: account, workingDirectory: work,
                                  environment: ["HOME": work, "USER": account],
                                  keepAlive: true, runAtLoad: true)
            try await model.helper.installDaemon(spec)
            undo.append { try? await model.helper.removeDaemon(label) }
            try await model.helper.startDaemon(label)
            try await waitForAnswer(port: port, seconds: 120, what: "SFTPGo")
            activity.add("Apps", "SFTPGo takes SFTP connections on port \(AppRecipes.sftpPort) from your network. If macOS asks whether sftpgo may accept incoming connections, allow it.")
        }
    }

    // MARK: - Jellyfin

    static let jellyfinApp = "/Applications/Jellyfin.app"
    static let jellyfinPort = 8096
    static let jellyfinAgentLabel = "com.macserv.app.jellyfin"
    static var jellyfinAgentPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(jellyfinAgentLabel).plist").path
    }

    private func installJellyfin(app: inout InstalledApp, undo: inout [@MainActor () async -> Void], model: AppModel) async throws {
        guard !installed.contains(where: { $0.appID == "jellyfin" }) else { throw MacServError("Jellyfin is already installed. It can only run once on a Mac.") }
        app.port = Self.jellyfinPort
        app.launchAgentLabel = Self.jellyfinAgentLabel
        try await runStep(2) {
            // Opens Jellyfin whenever you log in (it's a Mac app, not a background service).
            let plist: [String: Any] = ["Label": Self.jellyfinAgentLabel, "RunAtLoad": true,
                                        "ProgramArguments": ["/usr/bin/open", "-g", "-a", Self.jellyfinApp]]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try FileManager.default.createDirectory(atPath: (Self.jellyfinAgentPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: Self.jellyfinAgentPath))
            undo.append { await Self.removeLaunchAgent(Self.jellyfinAgentLabel, path: Self.jellyfinAgentPath) }
            _ = try? await ProcessRunner.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", Self.jellyfinAgentPath], timeout: .seconds(15))
            _ = try? await ProcessRunner.run("/usr/bin/open", ["-g", "-a", Self.jellyfinApp], timeout: .seconds(15))
            try await waitForAnswer(port: Self.jellyfinPort, seconds: 180, what: "Jellyfin")
        }
    }

    static func removeLaunchAgent(_ label: String, path: String) async {
        _ = try? await ProcessRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"], timeout: .seconds(15))
        try? FileManager.default.removeItem(atPath: path)
    }
}
