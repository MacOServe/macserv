#if SYSTEM_SERVICES
import SwiftUI

/// PHP through PHP-FPM: one launchd job per PHP version, each listening on its own Unix socket.
/// Websites choose a version in their General pane, and Apache hands their .php files to it.
@MainActor @Observable
final class PHPModule: ServiceModule {
    let id = "php"
    let displayName = "PHP"
    let symbolName = "chevron.left.forwardslash.chevron.right"
    let summary = """
        PHP for your websites, installed from Homebrew. Each PHP version runs as its own PHP-FPM \
        service, and each website chooses which version it uses.
        """

    private static let settingsName = "php"
    private static let labelSuffix = "-fpm"

    private(set) var settings: PHPSettings

    /// Names of websites using each PHP version (set up by AppModel, from Apache's settings).
    var websitesUsing: (String) -> [String] = { _ in [] }
    /// Websites whose PHP runs as their own account (set up by AppModel, from Apache's settings).
    var sitePools: () -> [PHPSitePool] = { [] }

    /// `php -m` output and extension folders, per formula, read when first needed.
    private(set) var builtInExtensions: [String: [String]] = [:]
    private var extensionDirectories: [String: String] = [:]
    /// The extension PECL is building right now, if any.
    private(set) var buildingExtension: String?

    init() {
        settings = SettingsFile.load(PHPSettings.self, name: Self.settingsName) ?? PHPSettings()
    }

    func update(_ newSettings: PHPSettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    var formulae: [String] { settings.versions.map(\.formula) }

    static func label(for formula: String) -> String {
        MSConstants.managedLabelPrefix + PHPVersionID.slug(formula) + labelSuffix
    }

    func paths(for formula: String, in context: ServiceContext) throws -> PHPPaths {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return PHPPaths.standard(formula: formula, homebrewPrefix: prefix)
    }

    /// "PHP 8.4", or "PHP 8.6 (current)" for Homebrew's main php formula.
    func title(for formula: String, in context: ServiceContext) -> String {
        let info = context.homebrew.formulae[formula]
        return PHPVersionID.title(formula, fullVersion: info?.installedVersion ?? info?.latestVersion)
    }

    /// Every PHP version Homebrew offers: "php" plus its versioned formulae, newest first.
    func availableFormulae(in context: ServiceContext) -> [String] {
        let versioned = context.homebrew.formulae["php"]?.versionedFormulae ?? []
        return (["php"] + versioned.filter(PHPVersionID.isValid))
            .sorted { PHPVersionID.sortKey($1).lexicographicallyPrecedes(PHPVersionID.sortKey($0)) }
    }

    // MARK: - ServiceModule

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        try settings.versions.map { version in
            let paths = try paths(for: version.formula, in: context)
            return DaemonSpec(
                label: Self.label(for: version.formula),
                programArguments: [paths.phpFPM, "--nodaemonize", "--fpm-config", paths.fpmConfig],
                environment: PHPConfigRenderer.environment(paths: paths)
            )
        }
    }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        try await context.helper.ensureApacheGroup()

        var files: [ConfigFile] = []
        var checks: [(version: PHPVersionSettings, paths: PHPPaths, pools: [PHPSitePool])] = []
        let allPools = sitePools()
        for version in settings.versions {
            let paths = try paths(for: version.formula, in: context)
            guard FileManager.default.isExecutableFile(atPath: paths.phpFPM) else {
                throw MacServError("\(title(for: version.formula, in: context)) isn't installed. Install it from the Versions pane.")
            }
            let pools = allPools.filter { $0.formula == version.formula }
            files.append(ConfigFile(path: paths.fpmConfig, contents: Data(PHPConfigRenderer.fpmConfig(version, paths: paths, sitePools: pools).utf8)))
            files.append(ConfigFile(path: paths.extensionsIni, contents: Data(PHPConfigRenderer.extensionsIni(version).utf8)))
            checks.append((version, paths, pools))
        }

        let toCheck = checks
        let changed = try await ConfigTransaction.apply(files, store: HelperConfigStore(helper: context.helper)) {
            for (version, paths, pools) in toCheck { try await Self.check(version, paths: paths, pools: pools) }
        }
        let removed = try await removeRetiredVersions(keeping: Set(settings.versions.map(\.formula)), in: context)
        return changed || removed
    }

    /// Runs `php-fpm -t` on a copy of the configuration. The real socket, pid and log live in
    /// root-owned folders that PHP-FPM can't open when the app runs it, so the copy points them
    /// at a temporary folder (with a short path, because sockets have a length limit).
    nonisolated private static func check(_ version: PHPVersionSettings, paths: PHPPaths, pools: [PHPSitePool]) async throws {
        let scratch = "/tmp/macserv-\(UUID().uuidString.prefix(8))"
        let manager = FileManager.default
        try manager.createDirectory(atPath: scratch + "/conf.d", withIntermediateDirectories: true)
        defer { try? manager.removeItem(atPath: scratch) }

        var testPaths = paths
        testPaths.directory = scratch
        testPaths.logsDirectory = scratch
        try Data(PHPConfigRenderer.fpmConfig(version, paths: testPaths, sitePools: pools).utf8).write(to: URL(fileURLWithPath: testPaths.fpmConfig))
        try Data(PHPConfigRenderer.extensionsIni(version).utf8).write(to: URL(fileURLWithPath: testPaths.extensionsIni))

        var environment = ProcessInfo.processInfo.environment
        environment.merge(PHPConfigRenderer.environment(paths: testPaths)) { $1 }
        let result = try await ProcessRunner.run(paths.phpFPM, ["-t", "--fpm-config", testPaths.fpmConfig], environment: environment)
        // PHP reports extensions it can't load as warnings, which don't fail the test.
        let output = result.combinedOutput.replacingOccurrences(of: scratch, with: paths.directory)
        let failedExtension = output.contains("Unable to load dynamic library") || output.contains("Failed loading")
        guard result.exitCode == 0, !failedExtension else {
            throw MacServError("PHP-FPM rejected the configuration for \(PHPVersionID.title(version.formula, fullVersion: nil)):\n\(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Stops and removes PHP-FPM jobs for versions no longer in the list.
    private func removeRetiredVersions(keeping formulae: Set<String>, in context: ServiceContext) async throws -> Bool {
        let wanted = Set(formulae.map(Self.label(for:)))
        let plists = (try? FileManager.default.contentsOfDirectory(atPath: MSConstants.launchDaemonsDirectory)) ?? []
        var removed = false
        for file in plists where file.hasPrefix(MSConstants.managedLabelPrefix + "php") && file.hasSuffix(Self.labelSuffix + ".plist") {
            let label = String(file.dropLast(".plist".count))
            guard !wanted.contains(label) else { continue }
            try await context.helper.removeDaemon(label)
            context.activity.add(displayName, "Stopped and removed \(label).")
            removed = true
        }
        return removed
    }

    var supportsGracefulReload: Bool { true }

    /// SIGUSR2 makes PHP-FPM reload gracefully. Versions that aren't running yet (just added)
    /// are started instead. A graceful reload keeps the sockets PHP-FPM already has, so a
    /// version with a website socket that isn't Apache's group's yet (made before 1.0 beta 3)
    /// is started again, which makes them afresh.
    func reload(in context: ServiceContext) async throws {
        let sockets = Dictionary(grouping: sitePools(), by: \.formula).mapValues { $0.map { PHPPaths.siteSocket(formula: $0.formula, siteID: $0.siteID) } }
        for spec in try daemons(in: context) {
            if (try? await context.helper.daemonStatus(spec.label))?.state == .running {
                let formula = settings.versions.first { Self.label(for: $0.formula) == spec.label }?.formula ?? ""
                if (sockets[formula] ?? []).contains(where: { !Self.belongsToApacheGroup($0) }) {
                    try await context.helper.restartDaemon(spec.label)
                    context.activity.add(displayName, "Started \(spec.label) again, so only Apache can use websites' own PHP.")
                } else {
                    try await context.helper.signalDaemon(spec.label, signal: SIGUSR2)
                }
            } else {
                try await context.helper.installDaemon(spec)
                try await context.helper.startDaemon(spec.label)
            }
        }
    }

    /// Whether a socket that exists belongs to Apache's group (a missing one is made right on start).
    nonisolated static func belongsToApacheGroup(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return true }
        guard let group = getgrnam(SiteAccounts.apacheGroup) else { return false }
        return info.st_gid == group.pointee.gr_gid
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        let brewServices = ["php"] + (context.homebrew.formulae["php"]?.versionedFormulae ?? [])
        for formula in brewServices where await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.\(formula)") {
            conflicts.append(ServiceConflict(
                id: "brew-services-\(formula)",
                message: "Homebrew's own \(formula) service is running (started with “brew services”). MacServ runs PHP-FPM itself.",
                fixTitle: "Stop Homebrew's \(formula) Service",
                fix: { try await context.homebrew.stopService(formula) }
            ))
        }
        return conflicts
    }

    /// Each version's socket exists once its PHP-FPM is ready for requests.
    func healthCheck(in context: ServiceContext) async throws {
        for version in settings.versions {
            let socket = PHPPaths.socket(for: version.formula)
            var ready = false
            for _ in 0..<5 {
                if FileManager.default.fileExists(atPath: socket) { ready = true; break }
                try await Task.sleep(for: .seconds(1))
            }
            if !ready { throw MacServError("\(title(for: version.formula, in: context)) is running but isn't accepting requests.") }
        }
    }

    func logFiles(in context: ServiceContext) -> [String] {
        settings.versions.flatMap { version -> [String] in
            guard let paths = try? paths(for: version.formula, in: context) else { return [] }
            return [paths.errorLog, DaemonSpec.logPath(for: Self.label(for: version.formula))]
        }
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(PHPSettingsView(module: self, controller: controller))
    }

    // MARK: - Extensions

    /// Extensions compiled into this PHP version (`php -m`).
    func loadBuiltInExtensions(for formula: String, in context: ServiceContext) async {
        guard builtInExtensions[formula] == nil, let paths = try? paths(for: formula, in: context),
              let result = try? await ProcessRunner.run(paths.php, ["-m"]), result.exitCode == 0 else { return }
        builtInExtensions[formula] = result.stdout.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[") }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Whether PECL has built this extension for this PHP version.
    func isExtensionInstalled(_ name: String, for formula: String, in context: ServiceContext) async -> Bool {
        guard let directory = await extensionDirectory(for: formula, in: context) else { return false }
        return FileManager.default.fileExists(atPath: "\(directory)/\(name).so")
    }

    private func extensionDirectory(for formula: String, in context: ServiceContext) async -> String? {
        if let directory = extensionDirectories[formula] { return directory }
        guard let paths = try? paths(for: formula, in: context),
              let result = try? await ProcessRunner.run(paths.php, ["-r", "echo ini_get('extension_dir');"]),
              result.exitCode == 0, !result.stdout.isEmpty else { return nil }
        extensionDirectories[formula] = result.stdout
        return result.stdout
    }

    /// Builds an extension with this version's PECL, as you (PECL installs into Homebrew's
    /// folders). `php_ini` is blanked so PECL doesn't edit Homebrew's php.ini; MacServ loads the
    /// extension from its own ini file instead.
    func installExtension(_ name: String, for formula: String, in context: ServiceContext) async throws {
        guard PECLExtension.named(name) != nil else { throw MacServError("“\(name)” isn't an extension MacServ offers.") }
        guard buildingExtension == nil else { throw MacServError("PECL is already building an extension. Try again when it has finished.") }
        let paths = try paths(for: formula, in: context)
        buildingExtension = name
        defer { buildingExtension = nil }

        let versionTitle = title(for: formula, in: context)
        let activity = context.activity
        activity.add(displayName, "Building \(name) for \(versionTitle) with PECL…")
        let result = try await ProcessRunner.run(
            paths.pecl, ["-d", "php_ini=", "install", "-f", name],
            environment: Homebrew.environment,
            input: Data("\n".utf8)   // accept the default for any question PECL asks
        ) { line in
            Task { @MainActor in activity.add("pecl", line) }
        }
        guard result.exitCode == 0, await isExtensionInstalled(name, for: formula, in: context) else {
            throw MacServError("""
                PECL couldn't build \(name) for \(versionTitle). New PHP versions are sometimes not supported \
                by an extension yet; try an older PHP version, or check Activity for the details.
                """)
        }
        activity.add(displayName, "Built \(name) for \(versionTitle).")
    }
}
#endif
