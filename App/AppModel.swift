import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    let activity: ActivityLog
    let helper: HelperClient
    let homebrew: Homebrew
    let certificates: CertificateStore
    let containers: ContainerStore
    let fileSharing: FileSharingStore
    let directory: DirectoryStore
    let builtIn: BuiltInStore
    let tasks: TaskStore
    let backups: BackupsStore
    let power: PowerStore
    let apps: AppsStore
    let mail: MailStore
    let migration: MigrationStore
    #if DASHBOARD
    let dashboard: DashboardStore
    #endif
    let context: ServiceContext
    let services: [ServiceController]
    let components = ComponentSettings()

    /// Services whose component is on (Settings › Components).
    var activeServices: [ServiceController] {
        services.filter { Component(rawValue: $0.id).map(components.isEnabled) ?? true }
    }

    /// Stops a component before it's turned off.
    /// Returns false if it's still running (stopping failed; the reason is in Activity).
    @discardableResult
    func stop(_ component: Component) async -> Bool {
        switch component {
        case .web, .php, .mariadb, .postgresql, .valkey:
            guard let controller = controller(id: component.rawValue), controller.isRunning else { return true }
            await controller.stop()
            return !controller.isRunning
        #if SIGN_IN
        case .signIn:
            guard let controller = controller(id: component.rawValue), controller.isRunning else { return true }
            await controller.stop()
            return !controller.isRunning
        #endif
        case .containers:
            if containers.systemRunning { await containers.stopSystem() }
            return !containers.systemRunning
        case .fileSharing:
            if fileSharing.isEnabled { await fileSharing.setEnabled(false) }
            return !fileSharing.isEnabled
        }
    }
    let monitor: Monitor
    let keepAwake: KeepAwake
    /// New versions of MacServ itself.
    let appUpdates = AppUpdates()

    init() {
        let activity = ActivityLog()
        let helper = HelperClient(activity: activity)
        let homebrew = Homebrew(activity: activity)
        let certificates = CertificateStore(homebrew: homebrew, helper: helper, activity: activity)
        let context = ServiceContext(homebrew: homebrew, helper: helper, activity: activity, certificates: certificates)
        self.activity = activity
        self.certificates = certificates
        containers = ContainerStore(homebrew: homebrew, activity: activity)
        fileSharing = FileSharingStore(helper: helper, activity: activity)
        directory = DirectoryStore(helper: helper, activity: activity)
        builtIn = BuiltInStore(helper: helper, activity: activity)
        tasks = TaskStore(helper: helper, activity: activity)
        backups = BackupsStore(tasks: tasks)
        power = PowerStore(helper: helper, activity: activity)
        apps = AppsStore(activity: activity)
        #if DASHBOARD
        dashboard = DashboardStore(helper: helper, activity: activity)
        #endif
        self.helper = helper
        self.homebrew = homebrew
        self.context = context
        let apache = ApacheModule()
        #if SIGN_IN
        let signIn = SignInModule()
        #endif
        #if SIGN_IN
        mail = MailStore(activity: activity, legacy: signIn.settings.email)
        #else
        mail = MailStore(activity: activity)
        #endif
        migration = MigrationStore(activity: activity)
        let php = PHPModule()
        apache.php = php
        php.websitesUsing = { [weak apache] formula in apache?.websitesUsing(php: formula) ?? [] }
        php.sitePools = { [weak apache] in apache?.settings.sitePools ?? [] }
        certificates.usage = { [weak apache] in apache?.settings.certificateUsage ?? [:] }
        var services = [
            ServiceController(module: apache, context: context),
            ServiceController(module: php, context: context),
            ServiceController(module: MariaDBModule(), context: context),
            ServiceController(module: PostgreSQLModule(), context: context),
            ServiceController(module: ValkeyModule(), context: context),
        ]
        #if SIGN_IN
        services.append(ServiceController(module: signIn, context: context))
        signIn.websites = { [weak apache] in apache?.settings.sites ?? [] }
        #endif
        self.services = services
        keepAwake = KeepAwake(helper: helper, activity: activity)
        monitor = Monitor(services: services, certificates: certificates, homebrew: homebrew, managedFormulae: { [] })
        monitor.managedFormulae = { [weak self] in self?.managedFormulae ?? [] }
        monitor.containers = containers
        monitor.tasks = tasks
        monitor.unfinishedSetups = { [weak self] in self?.apps.unfinishedSetups ?? [] }
        monitor.onNewAlerts = { [weak self] alerts in await self?.mail.send(newAlerts: alerts) }
        mail.onChange = { [weak self] in
            #if SIGN_IN
            await self?.passMailToSignIn()
            #endif
        }
        monitor.activeServices = { [weak self] in self?.activeServices ?? [] }
        monitor.containersEnabled = { [weak self] in self?.components.isEnabled(.containers) ?? true }
        monitor.every30Seconds = { [weak self] in
            guard let self else { return }
            // Prevent sleep can change outside MacServ (or before the helper answered at launch).
            await self.keepAwake.refresh()
            #if DASHBOARD
            await self.dashboard.refresh(model: self)
            #endif
        }
        #if SIGN_IN
        // Sign-in follows which websites need it.
        (services.first { $0.id == "apache" }?.module as? ApacheModule)?.onConfigurationChanged = { [weak self] in
            Task { @MainActor in
                guard let self, self.components.isEnabled(.signIn) else { return }
                await self.controller(id: "signin")?.syncConfiguration()
            }
        }
        #endif
    }

    #if SIGN_IN
    /// Sign-in sends through Settings › Email's server, if its email is on: it keeps a copy (its
    /// configuration is made from its own settings) and its own copy of the password.
    func passMailToSignIn() async {
        guard let controller = controller(id: "signin"), let module = controller.module as? SignInModule,
              module.settings.email != nil else { return }
        var copy = mail.settings.server
        copy?.senderName = "Sign-in"
        do {
            try await module.setEmail(copy, password: mail.password, in: controller.context)
            if controller.isRunning, !(await controller.applySettings()) {
                throw MacServError(controller.lastError ?? "Sign-in didn't take the change.")
            }
        } catch {
            activity.add("Sign-in", "Couldn't use the new mail settings: \(error.localizedDescription)", isError: true)
        }
    }
    #endif

    /// launchd jobs from services MacServ no longer has (the Stage 0 test web server).
    private static let retiredDaemonLabels = [MSConstants.managedLabelPrefix + "sample-web"]
    private var startupTasksDone = false

    /// Runs once, as soon as the helper is available: brings running services' configuration up
    /// to date with this version of MacServ, and removes jobs left behind by retired services.
    func runStartupTasks() async {
        guard helper.isReady, !startupTasksDone else { return }
        startupTasksDone = true
        for controller in activeServices { await controller.syncConfiguration() }
        // Checked at launch too, but that's skipped if the helper wasn't answering yet.
        await keepAwake.refresh()
        await certificates.updateLegoScripts()
        #if DASHBOARD
        await dashboard.refresh(model: self)
        #endif
        for label in Self.retiredDaemonLabels
        where FileManager.default.fileExists(atPath: DaemonSpec.plistPath(for: label)) {
            do {
                try await helper.removeDaemon(label)
                activity.add("MacServ", "Removed \(label), which belonged to a service MacServ no longer includes.")
            } catch {
                activity.add("MacServ", "Couldn't remove \(label): \(error.localizedDescription)", isError: true)
            }
        }
    }

    /// Shows the setup assistant.
    var isShowingSetup = false

    /// Homebrew is installed and the helper is enabled.
    var isSetUp: Bool { homebrew.isAvailable && helper.isReady }

    /// Every formula any service needs.
    var managedFormulae: [String] {
        // "php" is always included: its information lists the other PHP versions Homebrew offers.
        let lego = certificates.certificates.contains { $0.kind == .letsEncrypt } ? ["lego"] : []
        let container = containers.containers.isEmpty || !components.isEnabled(.containers) ? [] : ["container"]
        let php = components.isEnabled(.php) ? ["php"] : []
        return Array(Set(activeServices.flatMap(\.module.formulae) + php + lego + container)).sorted()
    }

    func controller(id: String) -> ServiceController? {
        services.first { $0.id == id }
    }

    private var started = false

    /// Runs once per launch (the window's task calls it, and windows can be reopened).
    func start() async {
        guard !started else { return }
        started = true
        await helper.refresh()
        await homebrew.detect()
        await homebrew.refresh(managedFormulae)
        if !isSetUp { isShowingSetup = true }
        await certificates.refreshInfo()
        await keepAwake.refresh()
        monitor.start()
        appUpdates.start()
        // New and updated app profiles from the repository (and any an installed app needs).
        Task { await ProfileCatalog.shared.refreshIfDue(installedAppIDs: apps.installed.map(\.appID)) }
        if components.isEnabled(.containers) { Task { await containers.keepContainersRunning() } }
        Task { await fileSharing.refresh() }
        await runStartupTasks()
    }
}
