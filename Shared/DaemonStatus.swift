import Foundation

/// What launchd reports about one managed job.
struct DaemonStatus: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable {
        /// No plist in /Library/LaunchDaemons.
        case notInstalled
        /// Plist present, but launchd hasn't loaded the job.
        case stopped
        /// Loaded but no process — usually crashed and waiting to be relaunched.
        case loaded
        case running
    }

    var state: State
    var pid: Int32? = nil
    var lastExitStatus: String? = nil

    /// Parses the output of `launchctl print system/<label>`.
    /// Top-level fields are indented with a single tab and written as `key = value`.
    static func parse(launchctlOutput output: String, launchctlExitCode: Int32, plistExists: Bool) -> DaemonStatus {
        guard launchctlExitCode == 0 else {
            return DaemonStatus(state: plistExists ? .stopped : .notInstalled)
        }
        var fields: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let body = line.dropFirst()
            guard let separator = body.range(of: " = ") else { continue }
            let key = String(body[..<separator.lowerBound])
            if fields[key] == nil {
                fields[key] = String(body[separator.upperBound...])
            }
        }
        let pid = fields["pid"].flatMap { Int32($0) }
        let isRunning = fields["state"] == "running" && pid != nil
        return DaemonStatus(state: isRunning ? .running : .loaded, pid: pid, lastExitStatus: fields["last exit code"])
    }
}
