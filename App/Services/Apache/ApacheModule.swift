#if SYSTEM_SERVICES
import SwiftUI

/// Apache web service (Homebrew's httpd), configured entirely by MacServ.
///
/// MacServ generates a complete httpd.conf in /Library/Application Support/MacServ/apache
/// (root-owned, written by the helper) and runs `httpd -f` with it, so Homebrew's own
/// httpd.conf is never touched.
@MainActor @Observable
final class ApacheModule: ServiceModule {
    let id = "apache"
    let displayName = "Web"
    let symbolName = "globe"
    let summary = """
        Apache web server, installed from Homebrew. MacServ writes Apache's whole configuration \
        and checks every change with Apache's own syntax test before using it.
        """
    let formulae = ["httpd"]

    static let settingsName = "apache"
    let label = MSConstants.managedLabelPrefix + "apache"

    private(set) var settings: ApacheSettings

    /// A website the Sites pane should open in its editor (set from Overview's Edit buttons).
    var requestedSiteEdit: UUID?

    /// The website an address belongs to: a website with that name and port, otherwise the
    /// default website (which answers everything else).
    func editTarget(for url: URL) -> UUID? {
        settings.websiteID(for: url)
    }

    func requestEdit(_ target: UUID) {
        requestedSiteEdit = target
    }

    /// The PHP service, for the PHP versions websites can choose (set up by AppModel).
    weak var php: PHPModule?

    init() {
        settings = SettingsFile.load(ApacheSettings.self, name: Self.settingsName) ?? ApacheSettings()
    }

    func update(_ newSettings: ApacheSettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    func paths(in context: ServiceContext) throws -> ApachePaths {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return ApachePaths.homebrew(prefix: prefix)
    }

    /// Module names available in the installed httpd, in load order.
    func availableModules(in context: ServiceContext) -> [String] {
        guard let paths = try? paths(in: context) else { return [] }
        let available = ApacheModuleCatalog.available(inDirectory: paths.modulesDirectory)
        let order = moduleOrder(paths)
        return ApacheConfigRenderer.orderedModules(Set(available), order: order)
    }

    private func moduleOrder(_ paths: ApachePaths) -> [String] {
        let text = (try? String(contentsOfFile: paths.originalConfig, encoding: .utf8)) ?? ""
        return ApacheModuleCatalog.loadOrder(fromConfig: text)
    }

    /// PHP versions a website can choose.
    func phpChoices(in context: ServiceContext) -> [PHPChoice] {
        (php?.settings.versions ?? []).map { PHPChoice(id: $0.formula, title: php?.title(for: $0.formula, in: context) ?? $0.formula) }
    }

    /// Websites (by name) that use each PHP version.
    func websitesUsing(php formula: String) -> [String] {
        ([settings.defaultSite] + settings.enabledSites).filter { $0.phpVersion == formula }.map(\.displayName)
    }

    // MARK: - ServiceModule

    /// Apache runs as _www, with the group that may read certificates' private keys, so nothing
    /// from Homebrew (which your own account can change) gets root's rights. macOS lets any
    /// account listen on ports below 1024 on every address; only a website on one address and
    /// such a port needs root, and then Apache starts as root and its processes switch to _www.
    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        let paths = try paths(in: context)
        var spec = DaemonSpec(label: label, programArguments: [paths.httpd, "-D", "FOREGROUND", "-f", paths.mainConfig])
        if !ApacheConfigRenderer.needsRoot(settings) {
            spec.userName = "_www"
            spec.groupName = CertificatePaths.keyGroup
            spec.logFiles = ApacheConfigRenderer.logFiles(settings, paths: paths)
        }
        return [spec]
    }

    /// Why Apache runs as root, if it does.
    var rootReason: String? {
        let listens = ApacheConfigRenderer.rootListens(settings)
        guard !listens.isEmpty else { return nil }
        return "Apache runs as root because it listens on one address on a port below 1024 (\(listens.joined(separator: ", "))), which macOS only allows root to do. Listen on every address to run it as _www."
    }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        let paths = try paths(in: context)
        let manager = FileManager.default
        try await context.helper.ensureApacheGroup()
        for site in [settings.defaultSite] + settings.enabledSites {
            let name = site.id == settings.defaultSite.id ? "the default website" : site.displayName
            guard site.isProxy || manager.fileExists(atPath: site.documentRoot) else {
                throw MacServError("The web folder for \(name), “\(site.documentRoot)”, doesn't exist.")
            }
            for alias in site.aliases where !manager.fileExists(atPath: alias.folder) {
                throw MacServError("The folder for \(name)'s alias \(alias.urlPath), “\(alias.folder)”, doesn't exist.")
            }
        }
        for site in settings.httpsSites {
            let name = site.id == settings.defaultSite.id ? "the default website" : site.displayName
            guard let id = site.certificateID,
                  manager.fileExists(atPath: CertificatePaths.certificate(id)),
                  manager.fileExists(atPath: CertificatePaths.key(id)) else {
                throw MacServError("The certificate for \(name) is missing. Choose another in its HTTPS pane, or create one in Certificates.")
            }
        }
        // Websites whose PHP runs as their own account: make the account, and hand it the folder
        // (only when the folder is new to it, so your own permission changes aren't undone).
        var prepared = settings
        for site in [settings.defaultSite] + settings.enabledSites where site.usesIsolatedPHP && !site.isProxy {
            try await context.helper.createSiteAccount(site.phpAccount)
            let name = site.id == settings.defaultSite.id ? "the default website" : site.displayName
            if site.phpPreparedFolder != site.documentRoot {
                context.activity.add(displayName, "Giving \(name)'s PHP its own account (\(site.phpAccount)), which now owns \(site.documentRoot).")
            } else if site.phpFolderAccess < WebSite.currentFolderAccess {
                // Folders handed over before 1.0 beta 3 let the user _www read them, which the
                // shared PHP runs as. Done once; it hands the folder over again.
                context.activity.add(displayName, "Letting only Apache, not other websites' shared PHP, read \(name)'s folder.")
            } else {
                continue
            }
            try await context.helper.prepareSiteFolder(site.documentRoot, account: site.phpAccount, admin: NSUserName())
            if site.id == prepared.defaultSite.id {
                prepared.defaultSite.phpPreparedFolder = site.documentRoot
                prepared.defaultSite.phpFolderAccess = WebSite.currentFolderAccess
            } else if let index = prepared.sites.firstIndex(where: { $0.id == site.id }) {
                prepared.sites[index].phpPreparedFolder = site.documentRoot
                prepared.sites[index].phpFolderAccess = WebSite.currentFolderAccess
            }
        }
        if prepared != settings { try update(prepared) }

        if ApacheConfigRenderer.needsFallbackCertificate(settings) {
            try await context.certificates.ensureFallback(serverName: settings.serverName)
        }
        // Apache's runtime folder, and its group, which may read the private keys it uses (keys
        // made before 1.1 were root's alone).
        try await context.helper.createDirectory(paths.runDirectory, mode: 0o755, owner: "_www", group: "_www")
        try await context.certificates.ensureKeyGroup()
        var keys = settings.httpsSites.compactMap { $0.certificateID.map(CertificatePaths.key) }
        if ApacheConfigRenderer.needsFallbackCertificate(settings) { keys.append(CertificatePaths.fallbackKey) }
        for key in Set(keys) where manager.fileExists(atPath: key) {
            try await context.helper.shareKey(key, group: CertificatePaths.keyGroup)
        }
        let available = Set(ApacheModuleCatalog.available(inDirectory: paths.modulesDirectory))
        if let missing = settings.effectiveModules.subtracting(available).sorted().first {
            throw MacServError("The \(missing) module isn't part of the installed Apache.")
        }

        // Everything Apache reads at startup goes through one transaction, so a failed syntax
        // check puts all of it back together.
        var files = [
            ConfigFile(
                path: paths.mainConfig,
                contents: Data(ApacheConfigRenderer.render(settings, paths: paths, moduleOrder: moduleOrder(paths)).utf8)
            ),
            ConfigFile(
                path: paths.defaultSiteConfig,
                contents: Data(ApacheConfigRenderer.renderDefaultSite(settings.defaultSite, paths: paths).utf8)
            ),
        ]
        let siteFiles = ApacheConfigRenderer.siteFiles(settings, paths: paths)
        for (path, text) in siteFiles.sorted(by: { $0.key < $1.key }) {
            files.append(ConfigFile(path: path, contents: Data(text.utf8)))
        }
        let existingSiteFiles = ((try? manager.contentsOfDirectory(atPath: paths.sitesDirectory)) ?? [])
            .filter { $0.hasSuffix(".conf") }
            .map { "\(paths.sitesDirectory)/\($0)" }
        let staleSiteFiles = existingSiteFiles.filter { siteFiles[$0] == nil }

        if settings.caching.serverCache {
            try await context.helper.createDirectory(paths.cacheDirectory, mode: 0o700, owner: "_www", group: "_www")
        }
        try await scheduleCacheCleaning(settings.caching, paths: paths, helper: context.helper)

        if settings.defaultSite.webDAV || settings.enabledSites.contains(where: \.webDAV) {
            try await context.helper.createDirectory(paths.davDirectory, mode: 0o700, owner: "_www", group: "_www")
        }

        let httpd = paths.httpd
        let config = paths.mainConfig
        let changed = try await ConfigTransaction.apply(files, removing: staleSiteFiles, store: HelperConfigStore(helper: context.helper)) {
            let result = try await ProcessRunner.run(httpd, ["-t", "-f", config])
            guard result.exitCode == 0 else {
                throw MacServError("Apache rejected the new configuration:\n\(result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }

        // Apache only reads the password file when someone logs in, so it isn't part of the
        // syntax check. It's readable by root and _www only (and not by MacServ itself), so it's
        // written after the check rather than backed up and restored.
        try await context.helper.writeFile(
            paths.usersFile,
            contents: Data(ApacheConfigRenderer.usersFile(settings).utf8),
            mode: 0o640,
            group: "_www"
        )
        if changed { onConfigurationChanged?() }
        return changed
    }

    /// Called after Web's configuration changed (Sign-in follows which websites it protects).
    @ObservationIgnored var onConfigurationChanged: (() -> Void)?

    /// Hashes a web user's password with Apache's htpasswd (bcrypt). The password goes in
    /// through standard input, so it never appears in a process listing.
    func hashPassword(_ password: String, for user: String, in context: ServiceContext) async throws -> String {
        try WebUser.validateName(user)
        guard !password.isEmpty, !password.contains(where: \.isNewline) else {
            throw MacServError("Enter a password (without line breaks).")
        }
        let paths = try paths(in: context)
        let result = try await ProcessRunner.run(paths.htpasswd, ["-niBC", "10", user], input: Data((password + "\n").utf8))
        let line = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0, let separator = line.firstIndex(of: ":") else {
            throw MacServError("Couldn't set the password: \(result.combinedOutput)")
        }
        return String(line[line.index(after: separator)...])
    }

    var supportsGracefulReload: Bool { true }

    /// SIGUSR1 = Apache's graceful restart: re-read the configuration, let current requests finish.
    /// The job is installed again first, so log files of websites just added exist for _www. If
    /// its launchd definition changed (it ran as root before 1.1, or now has to), it's started
    /// again from the new one instead.
    func reload(in context: ServiceContext) async throws {
        for spec in try daemons(in: context) {
            let matches = PHPModule.installedDefinitionMatches(spec)
            try await context.helper.installDaemon(spec)
            if matches {
                try await context.helper.signalDaemon(spec.label, signal: SIGUSR1)
            } else {
                try await context.helper.restartDaemon(spec.label)
                context.activity.add(displayName, rootReason ?? "Started Apache again, as \(spec.userName ?? "root").")
            }
        }
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        if await SystemChecks.isLaunchdJobLoaded("system/org.apache.httpd") {
            conflicts.append(ServiceConflict(
                id: "builtin-apache",
                message: "macOS's built-in Apache is running. It uses the same ports as MacServ's Apache.",
                fixTitle: "Turn Off Built-in Apache",
                fix: { try await context.helper.disableSystemService("org.apache.httpd") }
            ))
        }
        if await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.httpd") {
            conflicts.append(ServiceConflict(
                id: "brew-services-user",
                message: "Homebrew's own Apache service is running (started with “brew services”). MacServ runs Apache itself.",
                fixTitle: "Stop Homebrew's Apache Service",
                fix: { try await context.homebrew.stopService("httpd") }
            ))
        }
        if await SystemChecks.isLaunchdJobLoaded("system/homebrew.mxcl.httpd") {
            conflicts.append(ServiceConflict(
                id: "brew-services-root",
                message: "Homebrew's own Apache service is running as root. Stop it in Terminal with: sudo brew services stop httpd"
            ))
        }
        for site in [settings.defaultSite] + settings.enabledSites where !site.phpVersion.isEmpty {
            let version = PHPVersionID.title(site.phpVersion, fullVersion: context.homebrew.formulae[site.phpVersion]?.installedVersion)
            if php?.settings.version(site.phpVersion) == nil {
                conflicts.append(ServiceConflict(
                    id: "php-missing-\(site.id)",
                    message: "\(site.displayName) uses \(version), which isn't set up. Add it in Web › PHP › Settings › Versions, or choose another version for the website.",
                    blocksStart: false
                ))
            } else if await !SystemChecks.isLaunchdJobLoaded("system/\(PHPModule.label(for: site.phpVersion))") {
                conflicts.append(ServiceConflict(
                    id: "php-stopped-\(site.id)",
                    message: "\(site.displayName) uses \(version), which isn't running, so its PHP pages won't work. Start PHP.",
                    blocksStart: false
                ))
            }
        }
        if !isRunning {
            let ports = Set(settings.listen.map(\.port) + settings.enabledSites.map(\.port) + settings.httpsSites.map(\.httpsPort))
            for port in ports.sorted() where SystemChecks.isPortInUse(port) {
                conflicts.append(ServiceConflict(
                    id: "port-\(port)",
                    message: "Port \(port) is already in use by another program. Stop that program, or change Apache's port in Settings."
                ))
            }
        }
        return conflicts
    }

    /// Where MacServ reads Apache's status page: the first Listen address, on this Mac.
    var statusURL: String {
        let entry = settings.listen.first ?? ApacheSettings.ListenAddress()
        let host = entry.address.isEmpty || entry.address == "0.0.0.0" ? "127.0.0.1"
            : entry.address == "::" ? "[::1]"
            : (entry.address.contains(":") ? "[\(entry.address)]" : entry.address)
        return "http://\(host):\(entry.port)\(ApacheConfigRenderer.statusPath)?auto"
    }

    let cacheCleanLabel = MSConstants.managedLabelPrefix + "apache-cache-clean"

    /// Keeps the server cache under its size limit: htcacheclean runs hourly as _www (the
    /// cache's owner), whether or not MacServ is open.
    private func scheduleCacheCleaning(_ caching: CachingSettings, paths: ApachePaths, helper: HelperClient) async throws {
        try await helper.removeDaemon(cacheCleanLabel)
        guard caching.serverCache else { return }
        let spec = DaemonSpec(
            label: cacheCleanLabel,
            programArguments: [paths.htcacheclean, "-n", "-t", "-p\(paths.cacheDirectory)", "-l\(caching.serverCacheLimitMB)M"],
            userName: "_www", groupName: "_www", keepAlive: false, runAtLoad: true,
            calendarInterval: ["Minute": 7]
        )
        try await helper.installDaemon(spec)
        try await helper.startDaemon(cacheCleanLabel)
    }

    /// Empties the server cache. Apache carries on and fills it again as pages are requested.
    func clearCache(in context: ServiceContext) async throws {
        let paths = try paths(in: context)
        try await context.helper.removeFile(paths.cacheDirectory)
        try await context.helper.createDirectory(paths.cacheDirectory, mode: 0o700, owner: "_www", group: "_www")
        context.activity.add(displayName, "Cleared the server cache.")
    }

    /// Fetches Apache's status page (with curl, which needs no network permission settings).
    func fetchStatus() async -> ApacheStatusReport? {
        guard let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "-m", "3", statusURL]),
              result.exitCode == 0 else { return nil }
        return ApacheStatusReport.parse(result.stdout)
    }

    func healthCheck(in context: ServiceContext) async throws {
        for _ in 0..<5 {
            if await fetchStatus() != nil { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("Apache is running but didn't answer requests.")
    }

    func logFiles(in context: ServiceContext) -> [String] {
        guard let paths = try? paths(in: context) else { return [] }
        return ApacheConfigRenderer.logFiles(settings, paths: paths) + [DaemonSpec.logPath(for: label)]
    }

    /// HTTPS addresses come first; HTTP ones are left out where they only redirect to HTTPS.
    var addresses: [URL] {
        var urls: [URL] = []
        let defaultSite = settings.defaultSite
        if defaultSite.https {
            urls += [URL(string: defaultSite.httpsPort == 443 ? "https://localhost/" : "https://localhost:\(defaultSite.httpsPort)/")].compactMap { $0 }
        }
        if !(defaultSite.https && defaultSite.redirectToHTTPS) {
            urls += settings.listen.compactMap { entry -> URL? in
                let host = entry.address.isEmpty || entry.address == "0.0.0.0" || entry.address == "::"
                    ? "localhost"
                    : (entry.address.contains(":") ? "[\(entry.address)]" : entry.address)
                return URL(string: entry.port == 80 ? "http://\(host)/" : "http://\(host):\(entry.port)/")
            }
        }
        for site in settings.enabledSites {
            if let https = site.httpsURL { urls.append(https) }
            if !(site.https && site.redirectToHTTPS), let http = site.url { urls.append(http) }
        }
        return urls
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(ApacheSettingsView(module: self, controller: controller))
    }
}

/// A PHP version a website can use: its Homebrew formula and a title such as "PHP 8.4".
struct PHPChoice: Identifiable, Hashable {
    let id: String
    let title: String
}
#endif
