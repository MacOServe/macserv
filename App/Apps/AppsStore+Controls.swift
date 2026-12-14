#if SYSTEM_SERVICES
import AppKit
import Foundation

/// The same controls for every installed app (status, start, stop, restart, update and logs),
/// worked out from its kind and its catalog entry's `controls`.
extension AppsStore {
    func definition(of app: InstalledApp) -> AppDefinition? { AppDefinition.named(app.appID) }

    // MARK: - Status

    func refreshStatus(model: AppModel) async {
        let formulae = installed.compactMap { app -> String? in
            if case .homebrewFormula(let name) = definition(of: app)?.controls.updates { return name }
            return nil
        }
        if !formulae.isEmpty { await model.homebrew.refresh(formulae) }
        for app in installed {
            statuses[app.id] = await status(of: app, model: model)
        }
    }

    private func status(of app: InstalledApp, model: AppModel) async -> AppStatus {
        guard let definition = definition(of: app) else { return AppStatus() }
        var status = AppStatus()
        if case .homebrewFormula(let name) = definition.controls.updates {
            status.updateAvailable = model.homebrew.formulae[name]?.isOutdated == true
        }
        // Is the thing that runs it running?
        switch definition.kind {
        case .container:
            guard let container = container(of: app, model: model) else { return AppStatus(state: .stopped, detail: "Its container is missing") }
            if model.containers.state(of: container)?.isRunning != true {
                return AppStatus(state: .stopped, detail: model.containers.systemRunning ? "Its container is stopped" : "Containers aren't running", updateAvailable: status.updateAvailable)
            }
        case .homebrewService:
            for label in app.daemonLabels ?? [] {
                if let daemon = try? await model.helper.daemonStatus(label), daemon.state != .running {
                    return AppStatus(state: .stopped, detail: daemon.state == .loaded ? "It keeps stopping (see its log)" : "Stopped", updateAvailable: status.updateAvailable)
                }
            }
        case .macApp:
            if !Self.isRunning(appAt: Self.jellyfinApp) { return AppStatus(state: .stopped, detail: "The app isn't open", updateAvailable: status.updateAvailable) }
        case .nativePHP:
            break
        }
        // Does it answer?
        status.state = await answers(app, path: definition.controls.healthPath, model: model) ? .running : .notResponding
        status.detail = status.state == .running ? "Running" : "Not answering yet"
        return status
    }

    /// Asks the app's health page (on its own port, or through its website for native apps).
    private func answers(_ app: InstalledApp, path: String, model: AppModel) async -> Bool {
        let url: String
        if let port = app.port {
            url = "http://127.0.0.1:\(port)\(path)"
        } else {
            let site = (model.controller(id: "apache")?.module as? ApacheModule)?.settings.sites.first { $0.id == app.websiteID }
            url = "http://127.0.0.1:\(site?.port ?? 80)\(path)"
        }
        let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "5",
                                                                  "-H", "Host: \(app.domain)", url], timeout: .seconds(10))
        guard let code = result.flatMap({ Int($0.stdout) }) else { return false }
        return (200..<500).contains(code)
    }

    func container(of app: InstalledApp, model: AppModel) -> ManagedContainer? {
        app.containerID.flatMap { id in model.containers.containers.first { $0.id == id } }
    }

    static func isRunning(appAt path: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == path }
    }

    // MARK: - Start, stop and restart

    enum Action: String { case start = "Starting", stop = "Stopping", restart = "Restarting" }

    func control(_ app: InstalledApp, _ action: Action, model: AppModel) async {
        await perform(app, "\(action.rawValue) \(app.name)", model: model) {
            guard let definition = self.definition(of: app) else { return }
            switch definition.kind {
            case .container:
                guard let container = self.container(of: app, model: model) else { throw MacServError("Its container is missing; remove the app and install it again.") }
                let error: String? = switch action {
                case .start: await model.containers.start(container)
                case .stop: await model.containers.stop(container)
                case .restart: await model.containers.restart(container)
                }
                if let error { throw MacServError(error) }
            case .homebrewService:
                for label in app.daemonLabels ?? [] {
                    switch action {
                    case .start: try await model.helper.startDaemon(label)
                    case .stop: try await model.helper.stopDaemon(label)
                    case .restart: try await model.helper.restartDaemon(label)
                    }
                }
            case .macApp:
                if action != .start { await Self.quit(appAt: Self.jellyfinApp) }
                if action != .stop { _ = try await ProcessRunner.run("/usr/bin/open", ["-g", "-a", Self.jellyfinApp], timeout: .seconds(15)) }
            case .nativePHP:
                throw MacServError("\(app.name) is a website: start and stop it with Web.")
            }
        }
    }

    static func quit(appAt path: String) async {
        for running in NSWorkspace.shared.runningApplications where running.bundleURL?.path == path { running.terminate() }
        for _ in 0..<20 where isRunning(appAt: path) { try? await Task.sleep(for: .milliseconds(500)) }
    }

    // MARK: - Updates

    /// What Update does, in words, for the button's help and the confirmation.
    func updateDescription(_ app: InstalledApp, model: AppModel) -> String {
        switch definition(of: app)?.controls.updates {
        case .ownDashboard: "\(app.name) updates itself: use Updates in its dashboard."
        case .homebrewFormula(let name): "Upgrades \(name) with Homebrew, then restarts it."
        case .homebrewCask(let name): "Quits \(app.name), upgrades \(name) with Homebrew, then opens it again."
        case .containerImage: "Downloads the newest image and recreates its container. Its data stays in its volume; it's offline for a minute or so."
            + profileUpgradeNote(app, model: model)
        #if DNS_SERVER
        case .adGuardRelease: "Downloads AdGuard Home's newest release, checks its signature, and restarts it. DNS stops for a few seconds."
        #endif
        case .instructions: "\(app.name) is updated by hand: MacServ opens the instructions. Back up its folder and database first."
        case nil: ""
        }
    }

    func update(_ app: InstalledApp, model: AppModel) async {
        guard let definition = definition(of: app) else { return }
        if definition.controls.updates == .ownDashboard {
            if let url = URL(string: app.adminURL) { NSWorkspace.shared.open(url) }
            return
        }
        if case .instructions(let address) = definition.controls.updates {
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
            return
        }
        await perform(app, "Updating \(app.name)", model: model) {
            switch definition.controls.updates {
            case .ownDashboard, .instructions:
                break
            case .homebrewFormula(let name):
                try await model.homebrew.upgrade([name])
                for label in app.daemonLabels ?? [] { try await model.helper.restartDaemon(label) }
            case .homebrewCask(let name):
                await Self.quit(appAt: Self.jellyfinApp)
                try await model.homebrew.upgrade(["--cask", name])
                _ = try await ProcessRunner.run("/usr/bin/open", ["-g", "-a", Self.jellyfinApp], timeout: .seconds(15))
            #if DNS_SERVER
            case .adGuardRelease:
                try await self.updateAdGuard(app, model: model)
            #endif
            case .containerImage:
                guard var container = self.container(of: app, model: model) else { throw MacServError("Its container is missing.") }
                let upgrade = self.profileUpgrade(for: app, model: model)
                if case .success(let plan) = upgrade {
                    container = plan.container
                } else if case .failure(let error) = upgrade {
                    self.activity.add("Apps", "\(app.name) has a newer profile that MacServ can't apply: \(error.localizedDescription) Only its image is updated.")
                }
                try await model.containers.pullImage(container.image)
                if case .success(let plan) = upgrade {
                    // After the download, so a failed one leaves it as it was.
                    try await self.prepareProfileUpgrade(app, model: model)
                    if plan.needsDatabasePassword { container = try await self.withNewDatabasePassword(app, model: model) }
                }
                if let error = await model.containers.apply(container) { throw MacServError(error) }   // recreates it from the new image
                // Up to date with its profile now, unless a newer one couldn't be applied.
                if case .failure = upgrade {} else { self.recordProfileVersion(of: app) }
            }
            if let port = app.port { try await self.waitForAnswer(port: port, seconds: 300, what: app.name) }
        }
    }

    // MARK: - Logs

    /// Its recent log, or nil if MacServ doesn't know where it is.
    func log(of app: InstalledApp, model: AppModel) async -> String? {
        switch definition(of: app)?.kind {
        case .container:
            guard let container = container(of: app, model: model) else { return nil }
            return await model.containers.logs(container, lines: 500)
        case .homebrewService:
            return (app.daemonLabels ?? []).map { TaskStore.tail(DaemonSpec.logPath(for: $0), bytes: 100_000) }.joined(separator: "\n")
        case .macApp:
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/jellyfin/log").path
            let newest = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".log") }.sorted().last
            return newest.map { TaskStore.tail("\(folder)/\($0)", bytes: 100_000) }
        case .nativePHP, nil:
            return nil
        }
    }

    // MARK: -

    private func perform(_ app: InstalledApp, _ title: String, model: AppModel, _ body: () async throws -> Void) async {
        busy.insert(app.id)
        lastError = nil
        activity.add("Apps", "\(title)…")
        do {
            try await body()
            activity.add("Apps", "\(title) — done.")
        } catch {
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("Apps", lastError!, isError: true)
        }
        busy.remove(app.id)
        statuses[app.id] = await status(of: app, model: model)
    }
}
#endif
