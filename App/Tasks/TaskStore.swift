#if SYSTEM_SERVICES
import AppKit
import Observation

/// MacServ's scheduled tasks (launchd jobs installed by the helper), plus a read-only view of
/// the Mac's other scheduled jobs.
@MainActor @Observable
final class TaskStore {
    private static let settingsName = "tasks"

    private(set) var tasks: [ScheduledTask]
    private(set) var statuses: [UUID: DaemonStatus] = [:]
    /// From each task's log: when it last finished and how.
    private(set) var lastRuns: [UUID: (finished: String, exitCode: Int)] = [:]
    private(set) var otherJobs: [OtherScheduledJob] = []
    private(set) var busy: Set<UUID> = []
    private(set) var lastError: String?

    private let helper: any ServiceHost
    private let activity: ActivityLog

    init(helper: any ServiceHost, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
        tasks = SettingsFile.load([ScheduledTask].self, name: Self.settingsName) ?? []
    }

    private func saveList() throws { try SettingsFile.save(tasks, name: Self.settingsName) }

    /// Tasks set to alert whose last run failed, by name, for the monitor.
    var failures: [String: Int] {
        var result: [String: Int] = [:]
        for task in tasks where task.isEnabled && task.alertOnFailure {
            if let run = lastRuns[task.id], run.exitCode != 0 { result[task.name] = run.exitCode }
        }
        return result
    }

    func refresh() async {
        if helper.isReady {
            for task in tasks {
                statuses[task.id] = try? await helper.daemonStatus(task.label)
            }
        }
        for task in tasks {
            lastRuns[task.id] = ScheduledTask.lastRun(fromLog: Self.tail(task.logPath, bytes: 16_384))
        }
    }

    func log(of task: ScheduledTask) -> String {
        Self.tail(task.logPath, bytes: 200_000)
    }

    nonisolated static func tail(_ path: String, bytes: Int) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }

    // MARK: - Changes

    /// Writes the task's script and launchd job. A changed job is reloaded without running it.
    func save(_ task: ScheduledTask) async -> Bool {
        await perform(task.id, "Saving the task \(task.name)") {
            try task.validate()
            // Readable by root and administrators (tasks run as root or as you), not by websites'
            // or sharing accounts: a script may hold a password.
            try await self.helper.writeFile(task.scriptPath, contents: Data(task.wrappedScript.utf8), mode: 0o750, group: "admin")
            try await self.helper.installDaemon(task.daemonSpec(userName: NSUserName()))
            // stopDaemon unloads (and disables) it, so the new schedule is read when it's loaded again.
            try await self.helper.stopDaemon(task.label)
            if task.isEnabled { try await self.helper.startDaemon(task.label) }
            if let index = self.tasks.firstIndex(where: { $0.id == task.id }) {
                self.tasks[index] = task
            } else {
                self.tasks.append(task)
            }
            try self.saveList()
        }
    }

    func setEnabled(_ task: ScheduledTask, _ enabled: Bool) async {
        var updated = task
        updated.isEnabled = enabled
        _ = await save(updated)
    }

    /// Runs it now (it must be enabled, so launchd has it loaded).
    func runNow(_ task: ScheduledTask) async {
        await perform(task.id, "Running \(task.name)") {
            // An enabled task is loaded, so startDaemon kickstarts it: it runs straight away, once.
            guard task.isEnabled else { throw MacServError("Turn the task on to run it.") }
            try await self.helper.startDaemon(task.label)
        }
    }

    func delete(_ task: ScheduledTask) async {
        await perform(task.id, "Deleting the task \(task.name)") {
            try await self.helper.removeDaemon(task.label)
            try? await self.helper.removeFile(task.scriptPath)
            self.tasks.removeAll { $0.id == task.id }
            try self.saveList()
        }
    }

    // MARK: - Other jobs

    /// Your crontab and the launchd agents and daemons other software installed.
    func loadOtherJobs() async {
        var jobs: [OtherScheduledJob] = []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for (folder, source) in [("\(home)/Library/LaunchAgents", "Your launch agents"),
                                 ("/Library/LaunchAgents", "Launch agents for everyone"),
                                 ("/Library/LaunchDaemons", "Launch daemons")] {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for file in files.sorted() where file.hasSuffix(".plist") && !file.hasPrefix(MSConstants.managedLabelPrefix) && !file.hasPrefix("com.macserv.helper") {
                guard let data = FileManager.default.contents(atPath: "\(folder)/\(file)"),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let job = OtherScheduledJob.from(plist: plist, source: source) else { continue }
                jobs.append(job)
            }
        }
        if let result = try? await ProcessRunner.run("/usr/bin/crontab", ["-l"], timeout: .seconds(5)), result.exitCode == 0 {
            jobs += OtherScheduledJob.cronJobs(result.stdout)
        }
        otherJobs = jobs
    }

    /// Opens Terminal with `crontab -e` (using nano), for editing your crontab directly.
    func editCrontab() {
        TerminalCommand.open(name: "crontab", script: """
            #!/bin/sh
            clear
            echo "Editing your crontab. Save with Control-O, quit with Control-X."
            EDITOR=/usr/bin/nano exec /usr/bin/crontab -e
            """)
    }

    @discardableResult
    private func perform(_ id: UUID, _ title: String, _ body: @escaping () async throws -> Void) async -> Bool {
        busy.insert(id)
        lastError = nil
        activity.add("Tasks", "\(title)…")
        var succeeded = true
        do {
            try await body()
            activity.add("Tasks", "\(title) — done.")
        } catch {
            succeeded = false
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("Tasks", lastError!, isError: true)
        }
        busy.remove(id)
        await refresh()
        return succeeded
    }
}

/// Opens Terminal running a script, via a temporary .command file (no automation permission
/// needed). The file is removed shortly afterwards.
enum TerminalCommand {
    @MainActor
    static func open(name: String, script: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-\(name)-\(UUID().uuidString.prefix(6)).command")
        do {
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            Task {
                try? await Task.sleep(for: .seconds(20))
                try? FileManager.default.removeItem(at: file)
            }
        } catch {}
    }
}
#endif
