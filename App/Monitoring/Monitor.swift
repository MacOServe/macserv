import Foundation
import ServiceManagement
import Observation
import UserNotifications

/// Watches the services while MacServ is open (in a window or the menu bar): resource graphs,
/// alerts with notifications, and the daily update check.
@MainActor @Observable
final class Monitor {
    static let interval: Duration = .seconds(5)
    /// How much history the graphs keep (in memory, while MacServ runs).
    static let history: TimeInterval = 3600

    private(set) var samples: [String: [MetricSample]] = [:]
    /// Alerts currently showing (not dismissed).
    private(set) var alerts: [ServerAlert] = []

    var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled") }
    }
    var dailyUpdateCheck: Bool {
        didSet { UserDefaults.standard.set(dailyUpdateCheck, forKey: "dailyUpdateCheck") }
    }

    private let services: [ServiceController]
    #if SYSTEM_SERVICES
    private let certificates: CertificateStore
    private let homebrew: Homebrew
    #endif
    #if SYSTEM_SERVICES
    /// Containers set to keep running are checked every 30 seconds (set by AppModel).
    var containers: ContainerStore?
    var containersEnabled: () -> Bool = { true }
    #endif
    /// Services whose components are on (set by AppModel).
    var activeServices: () -> [ServiceController] = { [] }
    #if SYSTEM_SERVICES
    /// Scheduled tasks, for failure alerts (set by AppModel).
    var tasks: TaskStore?
    /// Installed apps whose next steps aren't done yet (set by AppModel).
    var unfinishedSetups: () -> [UnfinishedSetup] = { [] }
    #endif
    /// Alerts that have just appeared, to email (set by AppModel).
    var onNewAlerts: (@MainActor ([ServerAlert]) async -> Void)?
    /// Run every 30 seconds after the alerts are worked out (Prevent sleep's state, and the web
    /// dashboard, which follows the alerts).
    var every30Seconds: (@MainActor () async -> Void)?

    /// Set by AppModel once it's initialised.
    var managedFormulae: () -> [String]

    private var task: Task<Void, Never>?
    private var tick = 0
    private var lastApacheStatus: (report: ApacheStatusReport, time: Date)?
    #if SYSTEM_SERVICES
    private var lastMariaDBStatus: (status: MariaDBStatus, time: Date)?
    #endif
    /// Raw alert ids from the previous check: an alert must be seen twice in a row before it
    /// shows, so a service restarting doesn't raise one.
    private var previousIDs: Set<String> = []
    private var dismissed: Set<String> = []
    private var announced: Set<String> = []

    #if SYSTEM_SERVICES
    init(services: [ServiceController], certificates: CertificateStore, homebrew: Homebrew, managedFormulae: @escaping () -> [String]) {
        self.services = services
        self.certificates = certificates
        self.homebrew = homebrew
        self.managedFormulae = managedFormulae
        let defaults = UserDefaults.standard
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        dailyUpdateCheck = defaults.object(forKey: "dailyUpdateCheck") as? Bool ?? true
    }
    #else
    init(services: [ServiceController], managedFormulae: @escaping () -> [String]) {
        self.services = services
        self.managedFormulae = managedFormulae
        let defaults = UserDefaults.standard
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        dailyUpdateCheck = defaults.object(forKey: "dailyUpdateCheck") as? Bool ?? true
    }
    #endif

    func start() {
        guard task == nil else { return }
        if notificationsEnabled { requestNotificationPermission() }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Whether the server comes back by itself after a restart (Settings › General shows it).
    private(set) var readiness: StartupReadiness?

    func refreshReadiness() async {
        var current = await StartupReadiness.read()
        current.opensAtLogin = SMAppService.mainApp.status == .enabled
        readiness = current
    }

    /// Stops watching (when MacServ removes itself), once any check under way has finished,
    /// so nothing it does (rewriting the dashboard, restarting containers) happens afterwards.
    func stop() async {
        let running = task
        running?.cancel()
        task = nil
        await running?.value
    }

    func dismiss(_ alert: ServerAlert) {
        dismissed.insert(alert.id)
        alerts.removeAll { $0.id == alert.id }
    }

    func requestNotificationPermission() {
        // The async form: a completion closure written here would inherit the main actor and
        // trap when macOS calls it from a background queue.
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    // MARK: - Polling

    private func poll() async {
        tick += 1
        let now = Date()
        // Clash checks start other programs, so they run every 30 seconds rather than every 5.
        let checkConflicts = tick % 6 == 1
        let services = activeServices()
        for controller in services { await controller.refreshStatus(includeConflicts: checkConflicts) }

        let ps = try? await ProcessRunner.run("/bin/ps", ProcessTable.psArguments)
        let table = ProcessTable.parse(ps?.stdout ?? "")
        for controller in services where controller.isRunning {
            let usage = table.usage(of: controller.daemonStatuses.values.compactMap(\.pid))
            var sample = MetricSample(time: now, cpu: usage.cpu, memoryMB: usage.memoryMB, processes: usage.processes)
            #if SYSTEM_SERVICES
            if let apache = controller.module as? ApacheModule, let report = await apache.fetchStatus() {
                sample.busyWorkers = report.busyWorkers
                if let last = lastApacheStatus, let rates = report.rates(since: last.report, seconds: now.timeIntervalSince(last.time)) {
                    sample.requestsPerSecond = rates.requests
                    sample.kilobytesPerSecond = rates.kilobytes
                }
                lastApacheStatus = (report, now)
            }
            #endif
            #if SYSTEM_SERVICES
            if let mariadb = controller.module as? MariaDBModule, let status = await mariadb.status(in: controller.context) {
                sample.connections = status.connections
                if let last = lastMariaDBStatus {
                    sample.queriesPerSecond = status.queriesPerSecond(since: last.status, seconds: now.timeIntervalSince(last.time))
                }
                lastMariaDBStatus = (status, now)
            }
            #endif
            var series = samples[controller.id, default: []]
            series.append(sample)
            series.removeAll { now.timeIntervalSince($0.time) > Self.history }
            samples[controller.id] = series
        }

        // How the Mac starts up changes rarely, and reading it starts programs: every 5 minutes.
        #if SYSTEM_SERVICES
        if tick % 60 == 1 { await refreshReadiness() }
        #endif
        updateAlerts()
        await checkForUpdatesIfDue()
        #if SYSTEM_SERVICES
        if tick % 6 == 2 { await tasks?.refresh() }
        #endif
        if tick % 6 == 3 { await every30Seconds?() }
        #if SYSTEM_SERVICES
        if !containersEnabled() {
            // Containers are switched off in Components.
        } else if tick % 6 == 4 {
            await containers?.keepContainersRunning()
        } else if tick % 2 == 0 {
            // Keeps the sidebar's Containers light current, and the containers' graphs filling.
            await containers?.refresh()
            await containers?.refreshStats()
        }
        #endif
    }

    private func updateAlerts() {
        var snapshot = MonitorSnapshot()
        snapshot.services = activeServices().filter(\.isPackageInstalled).map { controller in
            MonitorSnapshot.Service(
                name: controller.module.displayName,
                jobStates: controller.daemonStatuses.values.map(\.state),
                conflicts: controller.conflicts.filter(\.alerts).map(\.message),
                outdatedPackages: controller.outdatedFormulae
            )
        }
        #if SYSTEM_SERVICES
        let usage = certificates.usage()
        snapshot.certificates = certificates.readyCertificates.compactMap { certificate in
            guard let days = certificates.info[certificate.id]?.daysLeft() else { return nil }
            return .init(id: certificate.id, name: certificate.displayName, daysLeft: days,
                         renewsItself: certificate.kind == .letsEncrypt, inUse: !(usage[certificate.id] ?? []).isEmpty)
        }
        #endif
        if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            snapshot.freeDiskBytes = values.volumeAvailableCapacityForImportantUsage
            snapshot.totalDiskBytes = values.volumeTotalCapacity.map(Int64.init)
        }

        #if SYSTEM_SERVICES
        snapshot.failedTasks = tasks?.failures ?? [:]
        snapshot.readiness = readiness
        snapshot.unfinishedSetups = unfinishedSetups()
        snapshot.userName = NSUserName()
        snapshot.containersToKeepRunning = containersEnabled() ? (containers?.containers.filter(\.keepRunning).count ?? 0) : 0
        #endif
        let raw = AlertRules.evaluate(snapshot)
        let rawIDs = Set(raw.map(\.id))
        // A dismissed alert comes back if the problem goes away and later returns.
        dismissed.formIntersection(rawIDs)
        // Likewise a notification: sent again if the problem goes away and comes back.
        announced.formIntersection(rawIDs)
        alerts = raw.filter { previousIDs.contains($0.id) && !dismissed.contains($0.id) }
        previousIDs = rawIDs

        var appeared: [ServerAlert] = []
        for alert in alerts where !announced.contains(alert.id) {
            announced.insert(alert.id)
            appeared.append(alert)
            if notificationsEnabled { notify(alert) }
        }
        if !appeared.isEmpty, let onNewAlerts { Task { await onNewAlerts(appeared) } }
    }

    private func notify(_ alert: ServerAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.message
        if alert.severity == .critical { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
    }

    private func checkForUpdatesIfDue() async {
        #if SYSTEM_SERVICES
        guard dailyUpdateCheck, homebrew.isAvailable, !homebrew.isBusy else { return }
        let key = "lastUpdateCheck"
        if let last = UserDefaults.standard.object(forKey: key) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        UserDefaults.standard.set(Date(), forKey: key)
        try? await homebrew.checkForUpdates(managedFormulae())
        #endif
    }
}

/// Keeps the Mac awake with `caffeinate -dims` (display, idle, disk and, on mains power, system
/// sleep), run by launchd as one of MacServ's jobs. It carries on when MacServ is closed and
/// after a restart, until switched off.
@MainActor @Observable
final class KeepAwake {
    static let label = MSConstants.managedLabelPrefix + "keep-awake"

    private(set) var isOn = false
    private(set) var isWorking = false
    private(set) var lastError: String?

    private let helper: any ServiceHost
    private let activity: ActivityLog

    init(helper: any ServiceHost, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
    }

    func refresh() async {
        guard helper.isReady else { return }
        isOn = (try? await helper.daemonStatus(Self.label))?.state == .running
    }

    func set(_ on: Bool) async {
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        do {
            if on {
                let spec = DaemonSpec(label: Self.label, programArguments: ["/usr/bin/caffeinate", "-dims"])
                try await helper.installDaemon(spec)
                try await helper.startDaemon(spec.label)
                activity.add("MacServ", "This Mac will stay awake (caffeinate -dims) until you turn Prevent sleep off.")
            } else {
                try await helper.removeDaemon(Self.label)
                activity.add("MacServ", "This Mac can sleep again.")
            }
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }
}
