import Foundation

/// Runs a program once as a root launchd job (the helper's only way to run things as root) and
/// waits for it to finish. The program is wrapped in a shell that prints LegoScript.resultMarker
/// "ok" or "failed" last, which is what's waited for.
@MainActor
enum OneShotJob {
    struct Outcome {
        let succeeded: Bool
        /// Everything the job printed.
        let output: String
    }

    /// `arguments[0]` is the program. Scripts that print the marker themselves can pass
    /// `wrap: false`.
    /// If it's still running when `timeout` runs out, it's left to finish (stopping a restore
    /// part-way would leave a half-restored database) and the outcome says so.
    static func run(label: String, arguments: [String], userName: String? = nil, wrap: Bool = true,
                    helper: any ServiceHost, timeout: TimeInterval = 600) async throws -> Outcome {
        let program = wrap
            ? ["/bin/sh", "-c", "\"$0\" \"$@\" && echo '\(LegoScript.resultMarker) ok' || echo '\(LegoScript.resultMarker) failed'"] + arguments
            : arguments
        // Not run at load: if MacServ quits before removing it, it doesn't run again at startup.
        let spec = DaemonSpec(label: label, programArguments: program, userName: userName, keepAlive: false, runAtLoad: false)
        let log = spec.logPath
        let offset = (try? FileManager.default.attributesOfItem(atPath: log)[.size] as? Int) ?? 0
        var stillRunning = false
        defer { if !stillRunning { Task { try? await helper.removeDaemon(spec.label) } } }
        try await helper.installDaemon(spec)
        try await helper.startDaemon(spec.label)

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(500))
            let output = read(log, from: offset)
            if output.contains("\(LegoScript.resultMarker) ok") { return Outcome(succeeded: true, output: output) }
            if output.contains("\(LegoScript.resultMarker) failed") { return Outcome(succeeded: false, output: output) }
        }
        stillRunning = (try? await helper.daemonStatus(spec.label))?.state == .running
        return Outcome(succeeded: false, output: read(log, from: offset)
                       + (stillRunning ? "\n(Still running after \(Int(timeout / 60)) minutes; MacServ stopped waiting but left it to finish. Its log: \(log))" : "\n(Timed out.)"))
    }

    /// The last few meaningful lines, for error messages.
    static func summary(_ output: String, lines: Int = 8) -> String {
        output.split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix(LegoScript.resultMarker) }
            .suffix(lines).joined(separator: "\n")
    }

    nonisolated static func read(_ path: String, from offset: Int) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }
}
