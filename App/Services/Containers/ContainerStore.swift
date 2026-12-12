#if SYSTEM_SERVICES
import AppKit
import Observation

/// Runs Apple's `container` tool for MacServ's containers. `container` works per user: its
/// services are your launch agents, so containers run while you're logged in (turn on automatic
/// login and Open MacServ when I log in for a server that comes back after a power cut).
/// MacServ starts containers marked Keep running when it launches, and restarts them if they stop.
@MainActor @Observable
final class ContainerStore {
    private static let settingsName = "containers"

    private(set) var containers: [ManagedContainer]
    private(set) var states: [String: ContainerState] = [:]
    private(set) var networks: [ContainerNetwork] = []
    private(set) var volumes: [ContainerVolume] = []
    private(set) var diskUsage: ContainerDiskUsage?
    /// Containers › Settings.
    private(set) var defaults: ContainerDefaults
    /// What each image declares (data paths and ports), once checked.
    private(set) var imageDescriptions: [String: ImageDescription] = [:]
    /// Memory and CPU per container name, from the last `container stats`.
    private(set) var stats: [String: ContainerStats] = [:]
    /// Percent of one CPU core, from the change in CPU time between the last two readings.
    private(set) var cpuPercent: [String: Double] = [:]
    /// The last hour of readings per container name, for the graphs.
    private(set) var history: [String: [MetricSample]] = [:]
    private var statsTime: Date?
    private(set) var systemRunning = false
    /// The container services are loaded but don't answer (for example after `container` was
    /// upgraded while running). Restart Services fixes it.
    private(set) var systemNotResponding = false
    @ObservationIgnored private var lastAutomaticRestart: Date?

    /// What MacServ is doing with containers right now, shown with how long it's taken.
    struct Operation: Equatable {
        let title: String
        let containerID: UUID?
        let started: Date
    }
    private(set) var operation: Operation?
    /// Operations run one after another, so a click and the keep-running check can't overlap.
    @ObservationIgnored private var queue: Task<Void, Never>?
    private(set) var busy: Set<UUID> = []
    private(set) var lastError: String?

    private let homebrew: Homebrew
    private let activity: ActivityLog
    /// Containers MacServ just stopped on purpose, so the watchdog leaves them alone.
    private var deliberatelyStopped: Set<UUID> = []

    init(homebrew: Homebrew, activity: ActivityLog) {
        self.homebrew = homebrew
        self.activity = activity
        containers = SettingsFile.load([ManagedContainer].self, name: Self.settingsName) ?? []
        defaults = SettingsFile.load(ContainerDefaults.self, name: "container-defaults") ?? ContainerDefaults()
    }

    func updateDefaults(_ newDefaults: ContainerDefaults) throws {
        try newDefaults.validate()
        defaults = newDefaults
        try SettingsFile.save(newDefaults, name: "container-defaults")
    }

    /// A new container with the defaults.
    func newContainer() -> ManagedContainer {
        var container = ManagedContainer()
        var number = containers.count + 1
        while containers.contains(where: { $0.name == "app\(number)" }) { number += 1 }
        container.name = "app\(number)"
        container.cpus = defaults.cpus
        container.memoryMB = defaults.memoryMB
        container.keepRunning = defaults.keepRunning
        return container
    }

    private func save() throws {
        try SettingsFile.save(containers, name: Self.settingsName)
    }

    /// Homebrew's opt path, not bin/: `container` works out its install folder from where it's run
    /// from, and only opt/container has its plugins (bin/ would make it look in Homebrew's root).
    var tool: String? {
        guard let prefix = homebrew.prefix else { return nil }
        let path = "\(prefix)/opt/container/bin/container"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    private var installRoot: String? { homebrew.prefix.map { "\($0)/opt/container" } }

    static let serviceLabel = "com.apple.container.apiserver"

    var isInstalled: Bool { tool != nil }

    func state(of container: ManagedContainer) -> ContainerState? { states[container.name] }

    /// For the sidebar light. Red only when the container services themselves are in trouble;
    /// yellow when they're fine but any container is stopped (often on purpose); green when
    /// every container is running.
    var overallState: ServiceController.State {
        guard isInstalled else { return .notInstalled }
        if systemNotResponding { return .failed }
        guard systemRunning else { return .stopped }
        let stopped = containers.filter { states[$0.name]?.isRunning != true }
        if containers.isEmpty { return .running }
        return stopped.isEmpty ? .running : .someStopped
    }

    /// Runs `container` with arguments; throws its error message on failure.
    @discardableResult
    private func run(_ arguments: [String], timeout: Duration = .seconds(30)) async throws -> ProcessResult {
        guard let tool else { throw MacServError("Apple's container tool isn't installed. Click Install.") }
        let result = try await ProcessRunner.run(tool, arguments, timeout: timeout)
        guard result.exitCode == 0 else {
            let message = result.stderr.split(separator: "\n").last { $0.contains("Error") }.map(String.init) ?? result.combinedOutput
            throw MacServError(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    // MARK: - Status

    func refresh() async {
        guard let tool else { systemRunning = false; return }
        do {
            let status = try await ProcessRunner.run(tool, ["system", "status"], timeout: .seconds(10))
            systemRunning = status.exitCode == 0 && status.stdout.contains("running")
            systemNotResponding = false
        } catch {
            // Loaded but not answering: every other command would hang too.
            systemRunning = false
            systemNotResponding = true
        }
        guard systemRunning else { states = [:]; return }
        if let list = try? await ProcessRunner.run(tool, ["ls", "--all", "--format", "json"], timeout: .seconds(15)), list.exitCode == 0 {
            states = Dictionary(ContainerState.parseList(Data(list.stdout.utf8)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        if let list = try? await ProcessRunner.run(tool, ["network", "ls", "--format", "json"], timeout: .seconds(15)), list.exitCode == 0 {
            networks = ContainerNetwork.parseList(Data(list.stdout.utf8))
        }
        if let list = try? await ProcessRunner.run(tool, ["volume", "ls", "--format", "json"], timeout: .seconds(15)), list.exitCode == 0 {
            volumes = ContainerVolume.parseList(Data(list.stdout.utf8))
        }
    }

    func refreshStats() async {
        guard systemRunning, let tool else { return }
        let running = containers.filter { states[$0.name]?.isRunning == true }.map(\.name)
        guard !running.isEmpty,
              let result = try? await ProcessRunner.run(tool, ["stats", "--format", "json", "--no-stream"] + running, timeout: .seconds(15)),
              result.exitCode == 0 else { return }
        let now = Date()
        let latest = ContainerStats.parse(Data(result.stdout.utf8))
        if let statsTime {
            let seconds = now.timeIntervalSince(statsTime)
            for (name, current) in latest {
                if let previous = stats[name], current.cpuMicroseconds >= previous.cpuMicroseconds, seconds > 0 {
                    cpuPercent[name] = (current.cpuMicroseconds - previous.cpuMicroseconds) / 1_000_000 / seconds * 100
                }
            }
        }
        stats = latest
        statsTime = now
        for (name, reading) in latest {
            var series = history[name, default: []]
            series.append(MetricSample(time: now, cpu: cpuPercent[name] ?? 0, memoryMB: reading.memoryBytes / 1_048_576,
                                       processes: reading.processes))
            series.removeAll { now.timeIntervalSince($0.time) > Monitor.history }
            history[name] = series
        }
    }

    /// All containers added together, per reading time (readings are taken together).
    var totalHistory: [MetricSample] {
        var byTime: [Date: MetricSample] = [:]
        for series in history.values {
            for sample in series {
                var total = byTime[sample.time] ?? MetricSample(time: sample.time, cpu: 0, memoryMB: 0, processes: 0)
                total.cpu += sample.cpu
                total.memoryMB += sample.memoryMB
                total.processes += sample.processes
                byTime[sample.time] = total
            }
        }
        return byTime.values.sorted { $0.time < $1.time }
    }

    /// Apple's container services' own log (`container system logs`).
    func systemLogs(last: String = "1h") async -> String {
        guard let tool,
              let result = try? await ProcessRunner.run(tool, ["system", "logs", "--last", last], timeout: .seconds(30)) else {
            return "The log couldn't be read."
        }
        return result.exitCode == 0 ? result.stdout : result.combinedOutput
    }

    // MARK: - Container services

    func startSystem() async {
        await perform(nil, "Starting container services") {
            try await self.systemStart()
        }
        deliberatelyStopped.removeAll()
        await keepContainersRunning()
    }

    /// `container system start`, telling it where its plugins are. `system start` leaves an
    /// already-loaded service alone and waits for it to answer, so a loaded service that doesn't
    /// answer (crash-looping, or registered with the wrong install folder) is unloaded first.
    private func systemStart() async throws {
        if await serviceIsLoaded(), await !serviceResponds() {
            activity.add("Containers", "The container services are loaded but not answering; unloading them first.")
            try await unloadServices()
        }
        var arguments = ["system", "start", "--enable-kernel-install"]
        if let installRoot { arguments += ["--install-root", installRoot] }
        let started = (try? await run(arguments, timeout: .seconds(90))) != nil
        // A few tries: unloading ends every running container, so one slow answer from a busy
        // Mac isn't enough reason.
        var responding = false
        if started {
            for attempt in 0..<3 where !responding {
                if attempt > 0 { try? await Task.sleep(for: .seconds(2)) }
                responding = await serviceResponds()
            }
        }
        if !responding {
            // One more go from a clean slate, without any network whose saved state an unclean
            // shutdown left unreadable (container-apiserver fails every start until it's gone).
            try await unloadServices()
            setAsideUnreadableNetworks()
            try await run(arguments, timeout: .seconds(90))
        }
        guard await serviceResponds() else {
            throw MacServError("The container services started but aren't answering. Check Console for container-apiserver errors, or try Restart Services.")
        }
        // What exists (containers, volumes) wasn't known while they were stopped.
        await refresh()
    }

    /// See `ContainerNetworkRepair`. The folders go to MacServ's own settings folder, in
    /// container-quarantine, and the Activity log says which, since networks other than
    /// `default` need making again (in their original mode) before containers using them start.
    private func setAsideUnreadableNetworks() {
        let root = appRoot
        let names = ContainerNetworkRepair.unreadableNetworks(appRoot: root)
        guard !names.isEmpty else { return }
        let quarantine = SettingsFile.directory.appendingPathComponent("container-quarantine").path
        do {
            let moved = try ContainerNetworkRepair.setAside(names, appRoot: root, quarantine: quarantine)
            activity.add("Containers", "Set aside network state that couldn't be read (\(moved.joined(separator: ", "))), probably left by an unclean shutdown. It's in \(quarantine).", isError: true)
            let others = moved.filter { $0 != "default" }
            if !others.isEmpty {
                activity.add("Containers", "Make the network\(others.count == 1 ? "" : "s") \(others.joined(separator: ", ")) again (Containers, then Networks) before starting the containers that use \(others.count == 1 ? "it" : "them").")
            }
        } catch {
            activity.add("Containers", "Couldn't set aside unreadable network state: \(error.localizedDescription)", isError: true)
        }
    }

    private func serviceIsLoaded() async -> Bool {
        let result = try? await ProcessRunner.run("/bin/launchctl", ["print", "gui/\(getuid())/\(Self.serviceLabel)"], timeout: .seconds(5))
        return result?.exitCode == 0
    }

    private func serviceResponds() async -> Bool {
        guard let tool,
              let status = try? await ProcessRunner.run(tool, ["system", "status"], timeout: .seconds(8)) else { return false }
        return status.exitCode == 0 && status.stdout.contains("running")
    }

    /// Unloads the container services' launch agent (yours, so no root needed), waits for it to
    /// go, and starts it again. Fixes services that are loaded but not answering.
    /// The last resort, so it doesn't wait behind a stuck operation: everything else waits for it.
    func restartSystem() async {
        operation = Operation(title: "Restarting container services", containerID: nil, started: Date())
        await performNow(nil, "Restarting container services") {
            try await self.unloadServices()
            try await self.systemStart()
        }
        operation = nil
    }

    /// Unloads the services' launch agent and waits for it to go. Container VMs still running
    /// then can't be managed (and make `container start` think they're running), so they're
    /// ended too; normally there are none, because containers are stopped first.
    private func unloadServices() async throws {
        let target = "gui/\(getuid())/\(Self.serviceLabel)"
        _ = try? await ProcessRunner.run("/bin/launchctl", ["bootout", target], timeout: .seconds(30))
        var unloaded = false
        for _ in 0..<40 {
            let loaded = try? await ProcessRunner.run("/bin/launchctl", ["print", target], timeout: .seconds(5))
            if loaded?.exitCode != 0 { unloaded = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard unloaded else { throw MacServError("The container services didn't stop.") }
        _ = try? await ProcessRunner.run("/usr/bin/pkill", ["-f", "container-runtime-linux/bin/container-runtime-linux"], timeout: .seconds(10))
    }

    /// Upgrades Apple's container tool the way Apple says to: services stopped first (an
    /// upgrade under running services leaves them unable to find their plugins), then started
    /// again along with the containers set to keep running.
    func upgradeTool() async throws {
        activity.add("Containers", "Stopping container services to upgrade them…")
        try? await shutDownServices()
        try await homebrew.upgrade(["container"])
        try await systemStart()
        await refresh()
        await keepContainersRunning()
    }

    /// Stops every container and the services. Counts as a deliberate stop, so Keep running
    /// leaves them stopped until Start Services.
    func stopSystem() async {
        deliberatelyStopped.formUnion(containers.map(\.id))
        await perform(nil, "Stopping container services") {
            try await self.shutDownServices()
        }
    }

    /// Not `container system stop`: in 1.7 that deletes every container. Instead, stop the
    /// containers (so no VMs are left behind), then unload the services' launch agent.
    private func shutDownServices() async throws {
        if await serviceResponds() {
            _ = try? await run(["stop", "--all", "--time", "10"], timeout: .seconds(60))
        }
        try await unloadServices()
    }

    /// When MacServ launches, and from the monitor: start the container services if any container
    /// should be running, then start those that aren't.
    func keepContainersRunning() async {
        // Gives way to anything already in progress (it runs again in 30 seconds).
        guard operation == nil else { return }
        await serialized { await self.keepContainersRunningNow() }
    }

    private func keepContainersRunningNow() async {
        let wanted = containers.filter { $0.keepRunning && !deliberatelyStopped.contains($0.id) && !busy.contains($0.id) }
        guard !wanted.isEmpty, isInstalled else { return }
        await refresh()
        if systemNotResponding {
            // Try a restart at most every 10 minutes, so a broken install doesn't loop.
            if lastAutomaticRestart.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
                lastAutomaticRestart = Date()
                activity.add("Containers", "The container services aren't responding; restarting them…", isError: true)
                _ = try? await unloadServices()
                _ = try? await systemStart()
                await refresh()
            }
        } else if !systemRunning {
            activity.add("Containers", "Starting container services for containers set to keep running…")
            _ = try? await systemStart()
            await refresh()
        }
        guard systemRunning else { return }
        for container in wanted where states[container.name]?.isRunning != true {
            do {
                if states[container.name] == nil {
                    try await create(container)
                }
                try await startContainer(container.name)
                activity.add("Containers", "Started \(container.name) (set to keep running).")
            } catch {
                activity.add("Containers", "Couldn't start \(container.name): \(error.localizedDescription)", isError: true)
            }
        }
        await refresh()
    }

    // MARK: - Containers

    /// Saves a container's description and (re)creates it from that, starting it if wanted.
    /// Returns this operation's error, if any (`lastError` may already be another operation's).
    @discardableResult
    func apply(_ container: ManagedContainer) async -> String? {
        await perform(container.id, "Setting up \(container.name)") {
            try container.validate(otherContainers: self.containers)
            let previous = self.containers.first { $0.id == container.id }
            if let index = self.containers.firstIndex(where: { $0.id == container.id }) {
                self.containers[index] = container
            } else {
                self.containers.append(container)
            }
            try self.save()
            if !self.systemRunning { try await self.systemStart() }
            // A renamed or changed container is replaced: `container` can't change one in place.
            for old in Set([previous?.name, container.name].compactMap { $0 }) where self.states[old] != nil {
                _ = try? await self.run(["stop", "--time", "10", old])
                try await self.run(["delete", old])
            }
            try await self.create(container)
            if container.keepRunning {
                self.deliberatelyStopped.remove(container.id)
                try await self.startContainer(container.name)
            }
        }
    }

    /// `container create`, pulling the image if needed. Environment values go through a private
    /// temporary file, removed straight afterwards.
    private func create(_ container: ManagedContainer) async throws {
        for mount in container.mounts where mount.kind == .folder && !FileManager.default.fileExists(atPath: mount.hostPath) {
            try FileManager.default.createDirectory(atPath: mount.hostPath, withIntermediateDirectories: true)
        }
        // Volumes are created once and then kept, whatever happens to the container.
        let existing = Set(volumes.map(\.name))
        for name in container.volumeNames where !existing.contains(name) {
            try await run(["volume", "create", "--label", "\(ManagedContainer.label)=\(container.id.uuidString)", name])
            activity.add("Containers", "Created the volume \(name) for \(container.name).")
        }
        var envFile: String?
        if !container.environment.isEmpty {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-env-\(UUID().uuidString)").path
            FileManager.default.createFile(atPath: path, contents: Data(container.environmentFile.utf8),
                                           attributes: [.posixPermissions: 0o600])
            envFile = path
        }
        defer { if let envFile { try? FileManager.default.removeItem(atPath: envFile) } }
        activity.add("Containers", "Creating \(container.name) from \(container.image) (downloading the image if needed)…")
        // Long enough to download a large image.
        try await run(container.createArguments(envFile: envFile), timeout: .seconds(900))
    }

    @discardableResult
    func start(_ container: ManagedContainer) async -> String? {
        await perform(container.id, "Starting \(container.name)") {
            if !self.systemRunning { try await self.systemStart() }
            await self.refresh()
            if self.states[container.name] == nil { try await self.create(container) }
            self.deliberatelyStopped.remove(container.id)
            try await self.startContainer(container.name)
        }
    }

    /// `container start`. If an earlier VM was left running without the service knowing (it says
    /// "expected to be in created state, got: running"), that VM is killed and it tries again.
    private func startContainer(_ name: String) async throws {
        do {
            try await run(["start", name], timeout: .seconds(120))
        } catch let error where error.localizedDescription.contains("got: running") {
            activity.add("Containers", "\(name) had a VM left running from before; stopping it and starting again.")
            _ = try? await run(["kill", name], timeout: .seconds(15))
            try await Task.sleep(for: .seconds(1))
            try await run(["start", name], timeout: .seconds(120))
        }
    }

    /// Kills a container's VM straight away, without waiting for any operation in progress. For a
    /// container that won't stop; if even this fails, Restart Services ends every VM.
    func forceStop(_ container: ManagedContainer) async {
        deliberatelyStopped.insert(container.id)
        activity.add("Containers", "Force stopping \(container.name)…")
        do {
            try await run(["kill", container.name], timeout: .seconds(15))
            activity.add("Containers", "Force stopped \(container.name).")
        } catch {
            lastError = "Force stop \(container.name): \(error.localizedDescription) Try Restart Services, which ends every container's VM."
            activity.add("Containers", lastError!, isError: true)
        }
        await refresh()
    }

    @discardableResult
    func stop(_ container: ManagedContainer) async -> String? {
        await perform(container.id, "Stopping \(container.name)") {
            self.deliberatelyStopped.insert(container.id)
            try await self.run(["stop", "--time", "10", container.name])
        }
    }

    @discardableResult
    func restart(_ container: ManagedContainer) async -> String? {
        await perform(container.id, "Restarting \(container.name)") {
            _ = try? await self.run(["stop", "--time", "10", container.name])
            try await self.startContainer(container.name)
        }
    }

    /// Removes the container. Its folders on this Mac always stay; its volumes stay unless
    /// `deleteVolumes` (and no other container uses them).
    @discardableResult
    func delete(_ container: ManagedContainer, deleteVolumes: Bool = false) async -> String? {
        await perform(container.id, "Deleting \(container.name)") {
            // Started if needed: otherwise the real container (unknown while stopped) would stay.
            if !self.systemRunning { try await self.systemStart() }
            if self.states[container.name] != nil {
                _ = try? await self.run(["stop", "--time", "10", container.name])
                try await self.run(["delete", "--force", container.name])
            }
            if deleteVolumes {
                let usedElsewhere = Set(self.containers.filter { $0.id != container.id }.flatMap(\.volumeNames))
                for name in container.volumeNames where !usedElsewhere.contains(name) {
                    try await self.run(["volume", "delete", name])
                    self.activity.add("Containers", "Deleted the volume \(name).")
                }
            }
            self.containers.removeAll { $0.id == container.id }
            try self.save()
        }
    }

    func logs(_ container: ManagedContainer, lines: Int = 300) async -> String {
        guard let tool, let result = try? await ProcessRunner.run(tool, ["logs", "-n", String(lines), container.name], timeout: .seconds(15)) else { return "" }
        return result.exitCode == 0 ? result.combinedOutput : result.stderr
    }

    // MARK: - Shell, data and disk space

    /// Opens Terminal with a shell inside the container (bash if it has it, otherwise sh). Uses a
    /// .command file rather than scripting Terminal, so macOS doesn't ask for automation access.
    func openShell(_ container: ManagedContainer) {
        guard let tool else { return }
        let quote = LegoScript.quote
        let script = """
            #!/bin/sh
            # Opened by MacServ: a shell inside the container \(container.name).
            clear
            echo "Shell in \(container.name). Type exit to leave."
            exec \(quote(tool)) exec -it \(quote(container.name)) sh -c 'if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi'
            """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-shell-\(container.name)-\(UUID().uuidString.prefix(6)).command")
        do {
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            // Terminal reads the file as it opens it.
            Task {
                try? await Task.sleep(for: .seconds(20))
                try? FileManager.default.removeItem(at: file)
            }
        } catch {
            lastError = "Couldn't open a shell: \(error.localizedDescription)"
        }
    }

    /// Shows a folder in the Finder, or a volume's disk image file.
    func showInFinder(_ mount: ManagedContainer.Mount) {
        switch mount.kind {
        case .folder:
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: mount.hostPath)
        case .volume:
            if let source = volumes.first(where: { $0.name == mount.volumeName })?.source, !source.isEmpty {
                NSWorkspace.shared.selectFile(source, inFileViewerRootedAtPath: "")
            }
        }
    }

    /// Deletes everything the container keeps: its volumes are deleted and its folders moved to
    /// the Trash. Then it's recreated empty (and started, if it keeps running). Volumes another
    /// container also uses are left alone.
    func eraseData(_ container: ManagedContainer) async {
        await perform(container.id, "Erasing \(container.name)'s data") {
            if !self.systemRunning { try await self.systemStart() }
            if self.states[container.name] != nil {
                _ = try? await self.run(["stop", "--time", "10", container.name])
                try await self.run(["delete", "--force", container.name])
            }
            let shared = Set(self.containers.filter { $0.id != container.id }.flatMap(\.volumeNames))
            for mount in container.mounts {
                switch mount.kind {
                case .volume where !shared.contains(mount.volumeName):
                    if self.volumes.contains(where: { $0.name == mount.volumeName }) {
                        try await self.run(["volume", "delete", mount.volumeName])
                    }
                // Not a folder you chose for an app, or one it may only read: those are yours.
                case .folder where !mount.chosen && !mount.readOnly && FileManager.default.fileExists(atPath: mount.hostPath):
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: mount.hostPath), resultingItemURL: nil)
                    self.activity.add("Containers", "Moved \(mount.hostPath) to the Trash.")
                default:
                    break
                }
            }
            await self.refresh()
            try await self.create(container)
            if container.keepRunning && !self.deliberatelyStopped.contains(container.id) {
                try await self.startContainer(container.name)
            }
        }
    }

    func refreshDiskUsage() async {
        guard systemRunning, let tool,
              let result = try? await ProcessRunner.run(tool, ["system", "df", "--format", "json"], timeout: .seconds(30)),
              result.exitCode == 0 else { return }
        diskUsage = ContainerDiskUsage.parse(Data(result.stdout.utf8))
    }

    /// Removes images no container uses (they're downloaded again if needed).
    func removeUnusedImages() async {
        await perform(nil, "Removing unused images") {
            try await self.run(["image", "prune", "--all"], timeout: .seconds(300))
            self.imageDescriptions = [:]
        }
        await refreshDiskUsage()
    }

    // MARK: - Images and volumes

    /// Downloads the newest image for a tag (for updating a container: recreate it afterwards).
    func pullImage(_ image: String) async throws {
        guard image.range(of: ManagedContainer.imagePattern, options: .regularExpression) != nil else { throw MacServError("“\(image)” isn't an image name.") }
        var failure: Error?
        await perform(nil, "Downloading the newest \(image)") {
            do {
                if !self.systemRunning { try await self.systemStart() }
                try await self.run(["image", "pull", "--platform", "linux/arm64", image], timeout: .seconds(1800))
                self.imageDescriptions[image] = nil
            } catch {
                failure = error
                throw error
            }
        }
        if let failure { throw failure }
    }

    /// Downloads the image (for this Mac's architecture only) and reads which data paths and
    /// ports it declares.
    func describeImage(_ image: String) async throws -> ImageDescription {
        guard image.range(of: ManagedContainer.imagePattern, options: .regularExpression) != nil else {
            throw MacServError("Enter an image such as nginx:alpine or ghcr.io/owner/app:1.2.")
        }
        if let known = imageDescriptions[image] { return known }
        var description: ImageDescription?
        var failure: Error?
        await perform(nil, "Checking the image \(image)") {
            do {
                if !self.systemRunning { try await self.systemStart() }
                try await self.run(["image", "pull", "--platform", "linux/arm64", image], timeout: .seconds(900))
                let inspect = try await self.run(["image", "inspect", image])
                let blobs = self.appRoot + "/content/blobs/sha256"
                description = ImageDescription.parse(inspectJSON: Data(inspect.stdout.utf8)) { digest in
                    guard digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
                    return FileManager.default.contents(atPath: "\(blobs)/\(digest)")
                }
                if description == nil { throw MacServError("Couldn't read the image's description.") }
            } catch {
                failure = error
                throw error
            }
        }
        if let failure { throw failure }
        guard let description else { throw MacServError("Couldn't read the image's description.") }
        imageDescriptions[image] = description
        return description
    }

    /// Where `container` keeps its data (its content store and volumes).
    private var appRoot: String {
        let plist = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/com.apple.container/apiserver/apiserver.plist"
        if let data = FileManager.default.contents(atPath: plist),
           let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let environment = list["EnvironmentVariables"] as? [String: String],
           let root = environment["CONTAINER_APP_ROOT"], PathPolicy.isCleanAbsolutePath(root) {
            return root
        }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/com.apple.container"
    }

    /// Disk space a volume actually uses (its disk image is sparse).
    func usedBytes(_ volume: ContainerVolume) -> Int64? {
        guard !volume.source.isEmpty,
              let values = try? URL(fileURLWithPath: volume.source).resourceValues(forKeys: [.totalFileAllocatedSizeKey]),
              let size = values.totalFileAllocatedSize else { return nil }
        return Int64(size)
    }

    /// MacServ's containers using a volume.
    func users(of volume: ContainerVolume) -> [String] {
        containers.filter { $0.volumeNames.contains(volume.name) }.map(\.name)
    }

    func deleteVolume(_ volume: ContainerVolume) async throws {
        let users = users(of: volume)
        guard users.isEmpty else { throw MacServError("\(users.joined(separator: ", ")) use\(users.count == 1 ? "s" : "") this volume.") }
        try await run(["volume", "delete", volume.name])
        activity.add("Containers", "Deleted the volume \(volume.name).")
        await refresh()
    }

    // MARK: - Networks

    func createNetwork(name: String, isPrivate: Bool, subnet: String) async throws {
        try ContainerNetwork.validate(name: name)
        if !subnet.isEmpty { try ContainerNetwork.validate(subnet: subnet) }
        var arguments = ["network", "create"]
        if isPrivate { arguments.append("--internal") }
        if !subnet.isEmpty { arguments += ["--subnet", subnet] }
        arguments.append(name)
        try await run(arguments)
        activity.add("Containers", "Created the \(isPrivate ? "private" : "NAT") network \(name).")
        await refresh()
    }

    func deleteNetwork(_ network: ContainerNetwork) async throws {
        let users = containers.filter { $0.network == network.name }.map(\.name)
        guard users.isEmpty else { throw MacServError("\(users.joined(separator: ", ")) use\(users.count == 1 ? "s" : "") this network.") }
        try await run(["network", "delete", network.name])
        await refresh()
    }

    // MARK: -

    @discardableResult
    private func perform(_ id: UUID?, _ title: String, _ body: @escaping () async throws -> Void) async -> String? {
        if let id { busy.insert(id) }
        var failure: String?
        await serialized {
            self.operation = Operation(title: title, containerID: id, started: Date())
            failure = await self.performNow(id, title, body)
            self.operation = nil
        }
        return failure
    }

    private func serialized(_ body: @escaping @MainActor () async -> Void) async {
        let previous = queue
        let task = Task { @MainActor in
            await previous?.value
            await body()
        }
        queue = task
        await task.value
    }

    @discardableResult
    private func performNow(_ id: UUID?, _ title: String, _ body: @escaping () async throws -> Void) async -> String? {
        lastError = nil
        activity.add("Containers", "\(title)…")
        var failure: String?
        do {
            try await body()
            activity.add("Containers", "\(title) — done.")
        } catch {
            failure = "\(title): \(error.localizedDescription)"
            lastError = failure
            activity.add("Containers", failure!, isError: true)
        }
        if let id { busy.remove(id) }
        await refresh()
        return failure
    }
}
#endif
