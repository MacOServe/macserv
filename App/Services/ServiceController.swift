import Foundation
import Observation

/// Installs, starts, stops and monitors one `ServiceModule`.
@MainActor @Observable
final class ServiceController: Identifiable {
    enum State: Equatable {
        /// someStopped: containers only — the services are fine but some containers are stopped
        /// (perhaps on purpose).
        case unknown, notInstalled, helperUnavailable, working, stopped, running, partiallyRunning, someStopped, failed

        var title: String {
            switch self {
            case .unknown: "Checking…"
            case .notInstalled: "Not installed"
            case .helperUnavailable: "Helper not enabled"
            case .working: "Working…"
            case .stopped: "Stopped"
            case .running: "Running"
            case .partiallyRunning: "Partly running"
            case .someStopped: "Some stopped"
            case .failed: "Not running (check the logs)"
            }
        }
    }

    let id: String
    let module: any ServiceModule
    let context: ServiceContext

    private(set) var daemonStatuses: [String: DaemonStatus] = [:]
    private(set) var conflicts: [ServiceConflict] = []
    private(set) var isWorking = false
    private(set) var lastError: String?

    init(module: any ServiceModule, context: ServiceContext) {
        self.id = module.id
        self.module = module
        self.context = context
    }

    var isPackageInstalled: Bool {
        module.formulae.allSatisfy { context.homebrew.formulae[$0]?.isInstalled == true }
    }

    var isRunning: Bool { state == .running || state == .partiallyRunning }

    var state: State {
        if isWorking { return .working }
        if !context.homebrew.isAvailable || !isPackageInstalled { return .notInstalled }
        if !context.helper.isReady { return .helperUnavailable }
        let statuses = Array(daemonStatuses.values)
        if statuses.isEmpty { return .unknown }
        if statuses.allSatisfy({ $0.state == .running }) { return .running }
        if statuses.contains(where: { $0.state == .running }) { return .partiallyRunning }
        if statuses.contains(where: { $0.state == .loaded }) { return .failed }
        return .stopped
    }

    /// `includeConflicts: false` skips the slower clash checks (used by the frequent monitor).
    func refreshStatus(includeConflicts: Bool = true) async {
        if context.helper.isReady, let specs = try? module.daemons(in: context) {
            var statuses: [String: DaemonStatus] = [:]
            for spec in specs {
                if let status = try? await context.helper.daemonStatus(spec.label) {
                    statuses[spec.label] = status
                }
            }
            daemonStatuses = statuses
        } else {
            daemonStatuses = [:]
        }
        guard includeConflicts else { return }
        if isPackageInstalled, !isWorking {
            let running = daemonStatuses.values.contains { $0.state == .running }
            conflicts = await module.conflicts(in: context, isRunning: running)
        } else {
            conflicts = []
        }
    }

    func install() async {
        await perform("Install") {
            try await context.homebrew.install(module.formulae)
        }
    }

    func start() async {
        await perform("Start") {
            let running = daemonStatuses.values.contains { $0.state == .running }
            if let conflict = await module.conflicts(in: context, isRunning: running).first(where: \.blocksStart) {
                throw MacServError(conflict.message)
            }
            try await module.applyConfiguration(in: context)
            for spec in try module.daemons(in: context) {
                try await context.helper.installDaemon(spec)
                try await context.helper.startDaemon(spec.label)
            }
        }
    }

    func stop() async {
        await perform("Stop") {
            for spec in try module.daemons(in: context) {
                try await context.helper.stopDaemon(spec.label)
            }
        }
    }

    func restart() async {
        await perform("Restart") {
            try await module.applyConfiguration(in: context)
            for spec in try module.daemons(in: context) {
                try await context.helper.installDaemon(spec)
                try await context.helper.restartDaemon(spec.label)
            }
        }
    }

    /// Applies the module's (already updated) settings. While the service is running this checks
    /// the new configuration and reloads it; when it's stopped, the settings are just checked and
    /// used at the next start. Returns false, with `lastError` set, if anything failed.
    @discardableResult
    func applySettings() async -> Bool {
        guard context.helper.isReady, isPackageInstalled else {
            // Nothing to write yet; the settings are checked when the service is first started.
            return true
        }
        let wasRunning = isRunning
        return await perform("Apply settings") {
            try await module.applyConfiguration(in: context)
            guard wasRunning else { return }
            if module.supportsGracefulReload {
                try await module.reload(in: context)
            } else {
                for spec in try module.daemons(in: context) {
                    try await context.helper.installDaemon(spec)
                    try await context.helper.restartDaemon(spec.label)
                }
            }
        }
    }

    /// Rewrites a running service's configuration if this version of MacServ would generate it
    /// differently (for example after an update with a fix), and reloads the service if so.
    /// Does nothing, and logs nothing, when the files are already current.
    func syncConfiguration() async {
        guard context.helper.isReady, isPackageInstalled else { return }
        guard !isWorking else {
            // Busy (starting, applying, upgrading): sync once it's done rather than dropping it.
            syncRequested = true
            return
        }
        await refreshStatus()
        guard isRunning else { return }   // Start always writes the configuration anyway.
        isWorking = true
        lastError = nil
        defer { isWorking = false; runRequestedSync() }
        do {
            guard try await module.applyConfiguration(in: context) else { return }
            if module.supportsGracefulReload {
                try await module.reload(in: context)
            } else {
                for spec in try module.daemons(in: context) {
                    try await context.helper.installDaemon(spec)
                    try await context.helper.restartDaemon(spec.label)
                }
            }
            context.activity.add(module.displayName, "Updated the configuration to match this version of MacServ.")
        } catch {
            lastError = error.localizedDescription
            context.activity.add(module.displayName, "Couldn't update the configuration: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Upgrades

    /// The service's formulae that Homebrew can upgrade (pinned ones are held back on purpose).
    var outdatedFormulae: [String] {
        module.formulae.filter { context.homebrew.formulae[$0]?.isOutdated == true && context.homebrew.formulae[$0]?.isPinned != true }
    }

    /// Formulae with an earlier version still installed, which `rollBack` can return to.
    var rollbackVersions: [String: String] {
        var versions: [String: String] = [:]
        for name in module.formulae {
            if let previous = context.homebrew.rollbackVersion(name) { versions[name] = previous }
        }
        return versions
    }

    /// Upgrades the service's packages, keeping the previous versions. Then checks the
    /// configuration with the new version and, if the service was running, restarts it and
    /// checks it works. If anything fails, it goes back to the previous versions.
    func safeUpgrade() async {
        let names = outdatedFormulae
        guard !names.isEmpty else { return }
        let homebrew = context.homebrew
        let before = Dictionary(uniqueKeysWithValues: names.map { ($0, homebrew.activeVersion($0) ?? "?") })
        // Before `perform`, which marks it as working (and so not "running").
        let wasRunning = isRunning
        await perform("Upgrade") {
            // Only the version being replaced should remain afterwards, as the rollback point.
            for name in names { try await homebrew.removeOldVersions(name) }
            try await homebrew.upgrade(names, keepPrevious: true)
            let configure = ConfigTransaction.configuresAfterUpgrade(isSetUp: module.isSetUp, wasRunning: wasRunning)
            do {
                if configure { try await module.applyConfiguration(in: context) }
                if wasRunning {
                    try await restartJobs()
                    try await verifyHealthy()
                    try await module.afterUpgrade(in: context)
                }
                let summary = names.map { "\($0) \(before[$0] ?? "?") → \(homebrew.activeVersion($0) ?? "?")" }.joined(separator: ", ")
                context.activity.add(module.displayName, "Upgraded \(summary). The previous version is kept, so you can roll back.")
            } catch {
                context.activity.add(module.displayName, "The upgrade failed its checks, so MacServ is going back: \(error.localizedDescription)", isError: true)
                for name in names where homebrew.rollbackVersion(name) != nil {
                    try await homebrew.rollBack(name)
                }
                if configure { try await module.applyConfiguration(in: context) }
                if wasRunning { try await restartJobs() }
                throw MacServError("The new version didn't pass MacServ's checks, so the previous version is back (and pinned). \(error.localizedDescription)")
            }
        }
    }

    /// Goes back to the versions kept by the last upgrade.
    func rollBack() async {
        let names = Array(rollbackVersions.keys).sorted()
        guard !names.isEmpty else { return }
        let wasRunning = isRunning
        await perform("Roll back") {
            for name in names { try await context.homebrew.rollBack(name) }
            if ConfigTransaction.configuresAfterUpgrade(isSetUp: module.isSetUp, wasRunning: wasRunning) {
                try await module.applyConfiguration(in: context)
            }
            if wasRunning {
                try await restartJobs()
                try await verifyHealthy()
            }
        }
    }

    private func restartJobs() async throws {
        for spec in try module.daemons(in: context) {
            try await context.helper.installDaemon(spec)
            try await context.helper.restartDaemon(spec.label)
        }
    }

    /// Waits up to 15 seconds for every job to be running, then runs the module's own check.
    private func verifyHealthy() async throws {
        let labels = try module.daemons(in: context).map(\.label)
        let deadline = Date().addingTimeInterval(15)
        while true {
            var allRunning = true
            for label in labels where (try? await context.helper.daemonStatus(label))?.state != .running {
                allRunning = false
            }
            if allRunning { break }
            guard Date() < deadline else {
                throw MacServError("\(module.displayName) didn't start. Its Logs tab may say why.")
            }
            try await Task.sleep(for: .seconds(1))
        }
        try await Task.sleep(for: .seconds(1))
        try await module.healthCheck(in: context)
    }

    func resolve(_ conflict: ServiceConflict) async {
        guard let fix = conflict.fix else { return }
        await perform(conflict.fixTitle ?? "Fix") {
            try await fix()
        }
    }

    /// A sync asked for while the service was busy.
    private var syncRequested = false

    private func runRequestedSync() {
        guard syncRequested else { return }
        syncRequested = false
        Task { await syncConfiguration() }
    }

    @discardableResult
    private func perform(_ action: String, _ body: () async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        lastError = nil
        context.activity.add(module.displayName, "\(action)…")
        var succeeded = true
        do {
            try await body()
            context.activity.add(module.displayName, "\(action) — done.")
        } catch {
            succeeded = false
            lastError = error.localizedDescription
            context.activity.add(module.displayName, "\(action) failed: \(error.localizedDescription)", isError: true)
        }
        isWorking = false
        await refreshStatus()
        runRequestedSync()
        return succeeded
    }
}
