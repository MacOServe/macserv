#if !SYSTEM_SERVICES
import Darwin
import Foundation
import Observation

/// Runs a service's jobs as child processes of the app, as the user, inside the app's sandbox.
/// This is what the helper and launchd do in the full edition. Jobs stop when the app quits and
/// the ones that were running start again at the next launch (see `wasRunning`).
@MainActor @Observable
final class UserServiceHost: ServiceHost {
    var isReady: Bool { true }

    private struct Job {
        var spec: DaemonSpec
        var process: Process?
        var lastExit: Int32?
    }
    @ObservationIgnored private var jobs: [String: Job] = [:]
    private static let wantedKey = "servicesRunning"

    /// Labels that were running when the app last quit (or that the user hasn't stopped).
    var wasRunning: Set<String> { Set(UserDefaults.standard.stringArray(forKey: Self.wantedKey) ?? []) }

    private func setWanted(_ label: String, _ on: Bool) {
        var wanted = wasRunning
        if on { wanted.insert(label) } else { wanted.remove(label) }
        UserDefaults.standard.set(wanted.sorted(), forKey: Self.wantedKey)
    }

    // MARK: Jobs

    func installDaemon(_ spec: DaemonSpec) async throws {
        jobs[spec.label, default: Job(spec: spec)].spec = spec
    }

    func removeDaemon(_ label: String) async throws {
        try await stopDaemon(label)
        jobs[label] = nil
    }

    func startDaemon(_ label: String) async throws {
        guard var job = jobs[label] else { throw MacServError("\(label) isn't set up.") }
        if job.process?.isRunning == true { return }
        await stopLeftovers(of: job.spec)
        guard let executable = job.spec.programArguments.first else { throw MacServError("No program given for \(label).") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(job.spec.programArguments.dropFirst())
        process.environment = ProcessInfo.processInfo.environment.merging(job.spec.environment) { _, new in new }
        if let directory = job.spec.workingDirectory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        let log = try Self.openLog(for: label)
        process.standardOutput = log
        process.standardError = log
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.jobs[label]?.process === finished else { return }
                self.jobs[label]?.lastExit = finished.terminationStatus
                self.jobs[label]?.process = nil
            }
        }
        try process.run()
        Self.recordPID(process.processIdentifier, for: label)
        job.process = process
        job.lastExit = nil
        jobs[label] = job
        setWanted(label, true)
    }

    func stopDaemon(_ label: String) async throws {
        setWanted(label, false)
        try? FileManager.default.removeItem(atPath: Self.pidPath(for: label))
        guard let process = jobs[label]?.process else { return }
        jobs[label]?.process = nil
        process.terminate()
        for _ in 0..<50 where process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func restartDaemon(_ label: String) async throws {
        try await stopDaemon(label)
        try await startDaemon(label)
    }

    func daemonStatus(_ label: String) async throws -> DaemonStatus {
        guard let job = jobs[label] else { return DaemonStatus(state: .notInstalled) }
        if let process = job.process, process.isRunning { return DaemonStatus(state: .running, pid: process.processIdentifier) }
        if let exit = job.lastExit { return DaemonStatus(state: .loaded, lastExitStatus: String(exit)) }
        return DaemonStatus(state: .stopped)
    }

    /// Stops everything without forgetting what was running (the app is quitting).
    func stopAllForQuit() {
        for job in jobs.values where job.process != nil {
            job.process?.terminate()
            try? FileManager.default.removeItem(atPath: Self.pidPath(for: job.spec.label))
        }
    }

    // MARK: Leftovers

    // A job the app started keeps running if the app is killed or crashes. Each job's process ID is
    // written down when it starts, and a leftover one is stopped before the next launch starts it again.

    private static func pidPath(for label: String) -> String { logsDirectory.appendingPathComponent("\(label).pid").path }

    private static func recordPID(_ pid: Int32, for label: String) {
        try? "\(pid)".write(toFile: pidPath(for: label), atomically: true, encoding: .utf8)
    }

    /// Stops a job left running by an earlier launch (only if that process ID is still the same program).
    func stopLeftovers(of spec: DaemonSpec) async {
        let path = Self.pidPath(for: spec.label)
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1, kill(pid, 0) == 0, let program = spec.programArguments.first else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0, String(cString: buffer) == program else { return }
        kill(pid, SIGTERM)
        for _ in 0..<50 where kill(pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    // MARK: Files (the app's own folders; nothing here is root's)

    func writeFile(_ path: String, contents: Data, mode: Int, group: String?) async throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func createDirectory(_ path: String, mode: Int, owner: String?, group: String?) async throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: mode])
    }

    func removeFile(_ path: String) async throws {
        if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
    }

    func readConfigFile(_ path: String) async throws -> Data? {
        FileManager.default.contents(atPath: path)
    }

    static var logsDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/MacServe Mini", isDirectory: true)
    }

    static func logPath(for label: String) -> String { logsDirectory.appendingPathComponent("\(label).log").path }

    private static func openLog(for label: String) throws -> FileHandle {
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let path = logPath(for: label)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
        return handle
    }
}

/// The software is inside the app, so it's always installed and only changes with the app.
@MainActor @Observable
final class BundledPackages: PackageSource {
    var isAvailable: Bool { true }
    var formulae: [String: HomebrewFormula] { [:] }
    var isBusy: Bool { false }
    func install(_ names: [String]) async throws {}
    func upgrade(_ names: [String], keepPrevious: Bool) async throws {}
    func activeVersion(_ name: String) -> String? { nil }
    func rollbackVersion(_ name: String) -> String? { nil }
    func removeOldVersions(_ name: String) async throws {}
    func rollBack(_ name: String) async throws {}
    func unpin(_ name: String) async throws {}
}
#endif
