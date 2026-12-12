#if DASHBOARD
#if SYSTEM_SERVICES
import Foundation
import Observation
import SystemConfiguration

/// Turns the web dashboard on and off, and keeps what it shows up to date: MacServ rewrites
/// `macserv.json` (and the status job's script) whenever the apps, websites, services or alerts
/// change. See DashboardModel.swift for how the page is fed.
@MainActor @Observable
final class DashboardStore {
    private static let settingsName = "dashboard"

    private(set) var settings: DashboardSettings
    private(set) var isWorking = false
    var lastError: String?

    private let helper: HelperClient
    private let activity: ActivityLog
    /// What was last written, so unchanged files aren't written again.
    private var written: [String: Data] = [:]
    /// The content last written (without its time), and when: it's rewritten when it changes,
    /// and every 10 minutes anyway so the page's "as of" time says MacServ is still looking.
    private var lastContent: DashboardContent?
    private var lastContentWrite = Date.distantPast

    init(helper: HelperClient, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
        settings = SettingsFile.load(DashboardSettings.self, name: Self.settingsName) ?? DashboardSettings()
    }

    /// The address to open, once it's on.
    func address(model: AppModel) -> URL? {
        guard let site = website(model: model) else { return nil }
        return site.httpsURL ?? site.url
    }

    func website(model: AppModel) -> WebSite? {
        guard let id = settings.websiteID else { return nil }
        return web(model)?.settings.sites.first { $0.id == id }
    }

    /// This Mac's Bonjour name without ".local" (Sharing › Local hostname), read from the system
    /// configuration rather than looked up in DNS, which on some networks gives another name.
    static func localHostName() -> String? {
        SCDynamicStoreCopyLocalHostName(nil) as String?
    }

    static func suggestedDomain() -> String {
        DashboardPaths.suggestedDomain(macName: Host.current().localizedName ?? "this-mac", localHostName: localHostName())
    }

    // MARK: - On and off

    func turnOn(domain: String, port: Int, title: String, model: AppModel) async {
        guard !isWorking else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        await refreshing?.value
        let domain = domain.lowercased().trimmingCharacters(in: .whitespaces)
        do {
            try DashboardSettings.validate(domain: domain, port: port)
            try DashboardSettings.validate(title: title)
            guard let apache = model.controller(id: "apache"), let web = web(model) else { throw MacServError("The dashboard needs Web.") }
            guard apache.isPackageInstalled else { throw MacServError("Install Web first: the dashboard is one of its websites.") }
            let names = ([web.settings.defaultSite] + web.settings.sites).filter { $0.id != settings.websiteID }
                .flatMap { [$0.domainName] + $0.serverAliases }.map { $0.lowercased() }
            guard !names.contains(domain) else { throw MacServError("A website called \(domain) already exists. Choose another address.") }

            if settings.isOn { try await removeWebsite(model: model) }
            // The status job's account and folders, then its files and the job itself.
            if getpwnam(DashboardPaths.accountName) == nil { try await helper.createSiteAccount(DashboardPaths.accountName) }
            try await helper.createDirectory(DashboardPaths.directory)
            try await helper.createDirectory(DashboardPaths.site)
            try await helper.createDirectory(DashboardPaths.live, mode: 0o755, owner: DashboardPaths.accountName)
            written = [:]
            lastContent = nil
            settings.domain = domain
            settings.port = port
            settings.title = title.trimmingCharacters(in: .whitespaces)
            try await writeFiles(model: model)
            try await helper.installDaemon(Self.jobSpec)
            try await helper.startDaemon(DashboardPaths.jobLabel)

            var site = WebSite()
            site.domainName = domain
            site.port = port
            site.documentRoot = DashboardPaths.site
            site.directoryIndex = ["index.html"]
            site.useServerCache = false
            site.localNetworkOnly = true
            site.accessLog = false
            // HTTPS when a certificate MacServ has covers the address.
            if let certificate = model.certificates.readyCertificates.first(where: { model.certificates.info[$0.id]?.covers(domain) == true }) {
                site.https = true
                site.certificateID = certificate.id
                site.redirectToHTTPS = true
            }
            try await model.addWebsite(site)
            settings.websiteID = site.id
            try save()
            activity.add("Dashboard", "The dashboard is at \((site.httpsURL ?? site.url)?.absoluteString ?? domain), for this Mac and the local network.")
        } catch {
            lastError = error.localizedDescription
            activity.add("Dashboard", "Couldn't turn the dashboard on: \(error.localizedDescription)", isError: true)
            // Nothing left half on: no job writing a status nobody can see.
            if settings.websiteID == nil { await removeEverythingButTheAccount() }
        }
    }

    func turnOff(model: AppModel) async {
        guard !isWorking else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        await refreshing?.value
        do {
            try await removeWebsite(model: model)
        } catch {
            lastError = error.localizedDescription
            return
        }
        // The website's gone, so it's off: clear up the rest, saying what couldn't be.
        settings.websiteID = nil
        try? save()
        if let problem = await removeEverythingButTheAccount() {
            lastError = problem
        } else {
            activity.add("Dashboard", "The dashboard is off.")
        }
    }

    /// The status job and the dashboard's folder. Its hidden account is kept (it can't log in
    /// and owns nothing then) for turning the dashboard on again; Remove MacServ deletes it.
    @discardableResult
    private func removeEverythingButTheAccount() async -> String? {
        var problems: [String] = []
        do { try await helper.removeDaemon(DashboardPaths.jobLabel) } catch { problems.append(error.localizedDescription) }
        do { try await helper.removeFile(DashboardPaths.directory) } catch { problems.append(error.localizedDescription) }
        written = [:]
        lastContent = nil
        return problems.isEmpty ? nil : problems.joined(separator: " ")
    }

    private func removeWebsite(model: AppModel) async throws {
        guard let id = settings.websiteID else { return }
        try await model.removeWebsite(id)
        settings.websiteID = nil
        try save()
    }

    private func save() throws { try SettingsFile.save(settings, name: Self.settingsName) }

    static let jobSpec = DaemonSpec(
        label: DashboardPaths.jobLabel, programArguments: ["/bin/sh", DashboardPaths.script],
        userName: DashboardPaths.accountName, keepAlive: false, runAtLoad: true, startInterval: DashboardPaths.interval)

    // MARK: - Keeping it current

    /// The refresh under way, which turning on or off waits for.
    private var refreshing: Task<Void, Never>?

    /// Rewrites what changed. Called at launch and as MacServ's monitor runs.
    func refresh(model: AppModel) async {
        guard settings.isOn, helper.isReady, !isWorking, refreshing == nil else { return }
        let task = Task { await refreshNow(model: model) }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func refreshNow(model: AppModel) async {
        guard website(model: model) == nil else {
            do { try await writeFiles(model: model) } catch { lastError = error.localizedDescription }
            return
        }
        // The website was deleted in Web › Sites: turn the rest off too. But only if Web's saved
        // settings really say so; if they couldn't be read, Web is showing defaults, not a deletion.
        guard let saved = SettingsFile.load(ApacheSettings.self, name: ApacheModule.settingsName), let id = settings.websiteID,
              !saved.sites.contains(where: { $0.id == id }) else {
            lastError = "The dashboard's website isn't in Web's settings just now, so the dashboard was left as it is."
            return
        }
        settings.websiteID = nil
        try? save()
        await removeEverythingButTheAccount()
        activity.add("Dashboard", "The dashboard's website was deleted, so the dashboard is off.")
    }

    private func writeFiles(model: AppModel) async throws {
        var (content, checks) = Self.describe(model: model, settings: settings)
        try await write(DashboardPaths.page, Data(DashboardRenderer.page().utf8))
        try await write(DashboardPaths.pageScript, Data(DashboardRenderer.script().utf8))
        // A new script (a new version of MacServ, or new apps) runs straight away, rather than
        // leaving the page on the old one's results for up to a minute.
        if try await write(DashboardPaths.script, Data(try DashboardRenderer.statusScript(checks).utf8)), settings.isOn {
            try? await helper.startDaemon(DashboardPaths.jobLabel)
        }
        guard content != lastContent || Date().timeIntervalSince(lastContentWrite) > 600 || written[DashboardPaths.content] == nil else { return }
        let unstamped = content
        content.updated = ISO8601DateFormatter().string(from: Date())
        try await write(DashboardPaths.content, try content.json())
        lastContent = unstamped
        lastContentWrite = Date()
    }

    /// Returns true if the file was written (it had changed).
    @discardableResult
    private func write(_ path: String, _ data: Data) async throws -> Bool {
        guard written[path] != data else { return false }
        if written[path] == nil, (try? await helper.readConfigFile(path)) == data {
            written[path] = data
            return false
        }
        try await helper.writeFile(path, contents: data, mode: 0o644)
        written[path] = data
        return true
    }

    private func web(_ model: AppModel) -> ApacheModule? { model.controller(id: "apache")?.module as? ApacheModule }

    /// The page's tiles, services and alerts, and what the status job checks.
    static func describe(model: AppModel, settings: DashboardSettings) -> (DashboardContent, DashboardChecks) {
        var content = DashboardContent(title: settings.title.isEmpty ? (Host.current().localizedName ?? "Server") : settings.title)
        var checks = DashboardChecks()
        let web = model.controller(id: "apache")?.module as? ApacheModule
        let sites = web?.settings.sites ?? []

        func addPage(id: String, port: Int, path: String, host: String) {
            let page = DashboardChecks.Page(id: id, url: "http://127.0.0.1:\(port)\(path.hasPrefix("/") ? path : "/" + path)", host: host)
            // A health page that isn't safe to put in the script is left unchecked.
            if (try? DashboardChecks(pages: [page]).validate()) != nil { checks.pages.append(page) }
        }

        // Apps.
        var appSites = Set<UUID>()
        #if SYSTEM_SERVICES
        for app in model.apps.installed {
            if let id = app.websiteID { appSites.insert(id) }
            let definition = AppDefinition.named(app.appID)
            let site = sites.first { $0.id == app.websiteID }
            let id = app.id.uuidString.lowercased()
            let url = app.url.isEmpty ? ((site?.httpsURL ?? site?.url)?.absoluteString ?? "") : app.url
            content.tiles.append(.init(id: id, name: app.name, url: url, group: .apps,
                                       kind: Self.kindName(definition?.kind), colour: DashboardContent.colour(for: app.appID)))
            let path = definition?.controls.healthPath ?? "/"
            if let port = app.port {
                addPage(id: id, port: port, path: path, host: app.domain)
            } else {
                addPage(id: id, port: site?.port ?? 80, path: path, host: app.domain)
            }
        }
        #endif

        // Other websites, but not the dashboard itself or pages MacServ made for itself.
        #if SIGN_IN
        let portal = (model.controller(id: "signin")?.module as? SignInModule)?.settings.portalWebsiteID
        #else
        let portal: UUID? = nil
        #endif
        for site in sites where site.isEnabled && !appSites.contains(site.id) && site.id != settings.websiteID && site.id != portal {
            let id = site.id.uuidString.lowercased()
            content.tiles.append(.init(id: id, name: site.domainName, url: (site.httpsURL ?? site.url)?.absoluteString ?? "",
                                       group: .websites, kind: site.isProxy ? "Website for an app" : "Website",
                                       colour: DashboardContent.colour(for: site.domainName)))
            addPage(id: id, port: site.port, path: "/", host: site.domainName)
        }
        content.tiles.sort { ($0.group.rawValue, $0.name.lowercased()) < ($1.group.rawValue, $1.name.lowercased()) }

        // Services that are on and installed, with their launchd jobs.
        for controller in model.activeServices where controller.isPackageInstalled {
            let labels = ((try? controller.module.daemons(in: controller.context)) ?? []).map(\.label)
            guard !labels.isEmpty else { continue }
            content.services.append(.init(id: controller.id, name: controller.module.displayName))
            checks.services.append(.init(id: controller.id, labels: labels))
        }

        content.alerts = model.monitor.alerts.map { alert in
            let level = switch alert.severity {
            case .info: "info"
            case .warning: "warning"
            case .critical: "critical"
            }
            return DashboardContent.Alert(level: level, title: alert.title, message: alert.message)
        }
        content.updates = model.managedFormulae.filter { model.homebrew.formulae[$0]?.isOutdated == true }.count
        return (content, checks)
    }

    static func kindName(_ kind: AppDefinition.Kind?) -> String {
        switch kind {
        case .nativePHP: "Website with PHP"
        case .homebrewService: "Service"
        case .container: "Container"
        case .macApp: "Mac app"
        case nil: "App"
        }
    }
}
#endif
#endif
