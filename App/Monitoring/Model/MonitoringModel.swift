import Foundation

/// One reading of a service's resource use, plus Apache's own figures when the service is Apache.
struct MetricSample: Sendable, Equatable {
    var time: Date
    /// Percent of one CPU core, summed over the service's processes (so it can exceed 100).
    var cpu: Double
    var memoryMB: Double
    var processes: Int
    var requestsPerSecond: Double? = nil
    var busyWorkers: Int? = nil
    var kilobytesPerSecond: Double? = nil
    /// MariaDB.
    var queriesPerSecond: Double? = nil
    var connections: Int? = nil
}

/// `ps -axo pid=,ppid=,rss=,%cpu=` parsed, to add up a service's whole process tree (Apache's
/// and PHP-FPM's masters run as root; their workers are children running as _www).
struct ProcessTable: Sendable {
    struct Entry: Sendable {
        let pid: Int32
        let parent: Int32
        let residentKB: Double
        let cpu: Double
    }

    var entries: [Int32: Entry] = [:]

    static let psArguments = ["-axo", "pid=,ppid=,rss=,%cpu="]

    static func parse(_ text: String) -> ProcessTable {
        var table = ProcessTable()
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 4,
                  let pid = Int32(fields[0]), let parent = Int32(fields[1]),
                  let rss = Double(fields[2]), let cpu = Double(fields[3].replacingOccurrences(of: ",", with: ".")) else { continue }
            table.entries[pid] = Entry(pid: pid, parent: parent, residentKB: rss, cpu: cpu)
        }
        return table
    }

    /// CPU, memory and process count for these processes and all their descendants.
    func usage(of roots: [Int32]) -> (cpu: Double, memoryMB: Double, processes: Int) {
        var children: [Int32: [Int32]] = [:]
        for entry in entries.values { children[entry.parent, default: []].append(entry.pid) }
        var seen = Set<Int32>()
        var stack = roots.filter { entries[$0] != nil }
        var cpu = 0.0, kilobytes = 0.0
        while let pid = stack.popLast() {
            guard seen.insert(pid).inserted, let entry = entries[pid] else { continue }
            cpu += entry.cpu
            kilobytes += entry.residentKB
            stack.append(contentsOf: children[pid] ?? [])
        }
        return (cpu, kilobytes / 1024, seen.count)
    }
}

/// Apache's machine-readable status page (mod_status, `?auto`).
struct ApacheStatusReport: Sendable, Equatable {
    var totalAccesses: Double
    var totalKilobytes: Double
    var busyWorkers: Int
    var idleWorkers: Int
    var uptime: Double

    static func parse(_ text: String) -> ApacheStatusReport? {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            values[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let accesses = values["Total Accesses"].flatMap(Double.init),
              let busy = values["BusyWorkers"].flatMap(Int.init) else { return nil }
        return ApacheStatusReport(
            totalAccesses: accesses,
            totalKilobytes: values["Total kBytes"].flatMap(Double.init) ?? 0,
            busyWorkers: busy,
            idleWorkers: values["IdleWorkers"].flatMap(Int.init) ?? 0,
            uptime: values["Uptime"].flatMap(Double.init) ?? 0
        )
    }

    /// Requests and kilobytes per second since `previous`, or nil if Apache restarted in between
    /// (its counters went back to zero).
    func rates(since previous: ApacheStatusReport, seconds: Double) -> (requests: Double, kilobytes: Double)? {
        guard seconds > 0, totalAccesses >= previous.totalAccesses, totalKilobytes >= previous.totalKilobytes,
              uptime >= previous.uptime else { return nil }
        return ((totalAccesses - previous.totalAccesses) / seconds, (totalKilobytes - previous.totalKilobytes) / seconds)
    }
}

/// Something that needs the administrator's attention.
struct ServerAlert: Identifiable, Sendable, Equatable {
    enum Severity: Int, Sendable, Comparable {
        case info, warning, critical
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

        var symbol: String {
            switch self {
            case .info: "info.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .critical: "xmark.octagon.fill"
            }
        }

        var label: String {
            switch self {
            case .info: "Note"
            case .warning: "Warning"
            case .critical: "Problem"
            }
        }
    }

    /// Stable identity: the same problem keeps the same id, so it's only announced once.
    let id: String
    let severity: Severity
    let title: String
    let message: String
}

/// An installed app whose next steps (such as finishing its own installer) aren't marked done.
struct UnfinishedSetup: Equatable, Sendable {
    var name: String
    var steps: String
}

/// Everything the alert rules look at, gathered by the monitor.
struct MonitorSnapshot: Sendable {
    struct Service: Sendable {
        let name: String
        /// launchd states of the service's jobs.
        let jobStates: [DaemonStatus.State]
        let conflicts: [String]
        let outdatedPackages: [String]
    }

    struct Certificate: Sendable {
        let id: UUID
        let name: String
        let daysLeft: Int
        let renewsItself: Bool
        let inUse: Bool
    }

    var services: [Service] = []
    var certificates: [Certificate] = []
    /// Scheduled tasks (set to alert) whose last run failed: name → exit code.
    var failedTasks: [String: Int] = [:]
    var freeDiskBytes: Int64?
    var totalDiskBytes: Int64?
    /// How the Mac starts up (checked every few minutes), and who's using MacServ.
    var readiness: StartupReadiness?
    var userName = ""
    /// Containers set to keep running (apps and your own).
    var containersToKeepRunning = 0
    /// Installed apps whose next steps aren't marked done.
    var unfinishedSetups: [UnfinishedSetup] = []
}

/// Turns a snapshot into alerts. Pure, so the rules are easy to test.
enum AlertRules {
    static let lowDiskBytes: Int64 = 5 * 1_000_000_000

    static func evaluate(_ snapshot: MonitorSnapshot) -> [ServerAlert] {
        var alerts: [ServerAlert] = []
        for service in snapshot.services {
            // "loaded" means launchd has the job but its program isn't running: it crashed and
            // launchd is waiting to start it again. ("stopped" is a deliberate Stop.)
            let crashed = service.jobStates.filter { $0 == .loaded }.count
            if crashed > 0 {
                let some = crashed < service.jobStates.count
                alerts.append(ServerAlert(
                    id: "crashed-\(service.name)",
                    severity: .critical,
                    title: some ? "Part of \(service.name) isn't running" : "\(service.name) isn't running",
                    message: "It keeps stopping on its own. Its Logs tab usually says why."
                ))
            }
            for conflict in service.conflicts {
                alerts.append(ServerAlert(id: "conflict-\(service.name)-\(conflict)", severity: .warning,
                                          title: "\(service.name) needs attention", message: conflict))
            }
            if !service.outdatedPackages.isEmpty {
                alerts.append(ServerAlert(
                    id: "updates-\(service.name)-\(service.outdatedPackages.joined(separator: ","))",
                    severity: .info,
                    title: "Updates for \(service.name)",
                    message: "\(service.outdatedPackages.joined(separator: ", ")) can be upgraded. Use Upgrade on the service's Overview; MacServ checks it and rolls back if it fails."
                ))
            }
        }
        for certificate in snapshot.certificates where certificate.inUse || certificate.renewsItself {
            if certificate.daysLeft < 0 {
                alerts.append(ServerAlert(id: "cert-expired-\(certificate.id)", severity: .critical,
                                          title: "Certificate expired",
                                          message: "\(certificate.name) has expired, so browsers refuse it. Replace or renew it in Certificates."))
            } else if certificate.renewsItself, certificate.daysLeft < 20 {
                // Let's Encrypt certificates renew with about 30 days left.
                alerts.append(ServerAlert(id: "cert-renewal-\(certificate.id)", severity: .warning,
                                          title: "Certificate isn't renewing",
                                          message: "\(certificate.name) expires in \(certificate.daysLeft) days and should have renewed by now. Try Renew Now in Certificates to see why."))
            } else if !certificate.renewsItself, certificate.daysLeft < 21 {
                alerts.append(ServerAlert(id: "cert-expiring-\(certificate.id)", severity: .warning,
                                          title: "Certificate expires soon",
                                          message: "\(certificate.name) expires in \(certificate.daysLeft) days. Replace it before then."))
            }
        }
        for app in snapshot.unfinishedSetups {
            alerts.append(ServerAlert(
                id: "setup-\(app.name)", severity: .info,
                title: "Finish setting up \(app.name)",
                message: (app.steps.isEmpty ? "" : app.steps + " ") + "Then click Done beside it in Apps."))
        }
        if let readiness = snapshot.readiness {
            if snapshot.containersToKeepRunning > 0, !readiness.containersComeBack(for: snapshot.userName) {
                alerts.append(ServerAlert(
                    id: "startup-containers", severity: .warning,
                    title: "Container apps won't start again after a restart",
                    message: readiness.problems(for: snapshot.userName).joined(separator: " ")
                        + " Settings › General › After a Restart shows what to change."))
            }
            if readiness.restartsAfterPowerFailure == false {
                alerts.append(ServerAlert(
                    id: "startup-power", severity: .info,
                    title: "This Mac stays off after a power cut",
                    message: "Turn on “Start up automatically after a power failure” in This Mac › Power, so the server comes back by itself."))
            }
        }
        for (name, code) in snapshot.failedTasks.sorted(by: { $0.key < $1.key }) {
            alerts.append(ServerAlert(id: "task-failed-\(name)-\(code)", severity: .warning, title: "Scheduled task failed",
                                      message: "“\(name)” last finished with exit code \(code). Its log (This Mac › Scheduled Tasks) says why."))
        }
        if let free = snapshot.freeDiskBytes, let total = snapshot.totalDiskBytes, total > 0,
           free < lowDiskBytes || Double(free) / Double(total) < 0.05 {
            let gigabytes = Double(free) / 1_000_000_000
            alerts.append(ServerAlert(id: "disk-low", severity: .warning, title: "Disk space is low",
                                      message: String(format: "Only %.1f GB is free. Services stop working properly when the disk fills up; logs and uploads keep growing.", gigabytes)))
        }
        return alerts.sorted { ($0.severity, $1.title) > ($1.severity, $0.title) }
    }
}

/// Orders Homebrew version strings ("2.4.9" < "2.4.10", "8.4.27_1" > "8.4.27").
enum VersionOrder {
    static func isOlder(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedAscending
    }

    /// The newest version before `current`, from what's installed.
    static func previous(_ installed: [String], before current: String) -> String? {
        installed.filter { isOlder($0, than: current) }.max { isOlder($0, than: $1) }
    }
}
