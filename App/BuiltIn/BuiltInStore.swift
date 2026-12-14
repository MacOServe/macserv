#if SYSTEM_SERVICES
import AppKit
import Observation

/// macOS's own sharing services: reading their state needs no special rights; switching them
/// goes through the helper.
@MainActor @Observable
final class BuiltInStore {
    struct Printer: Identifiable, Equatable {
        let name: String
        let description: String
        let shared: Bool
        var model = ""
        var location = ""
        /// CUPS printer-state: 3 idle, 4 printing, 5 stopped.
        var state = 3
        var id: String { name }

        var status: String {
            switch state {
            case 4: "Printing"
            case 5: "Stopped"
            default: "Ready"
            }
        }
    }

    private(set) var enabled: [BuiltInService: Bool] = [:]
    private(set) var cache: ContentCacheStatus?
    private(set) var printers: [Printer] = []
    /// People allowed to use SSH, if limited to a list (nil: every account).
    private(set) var sshUsers: [String]?
    /// This Mac's own Time Machine destinations (names), and whether a backup is running.
    private(set) var backupDestinations: [String] = []
    private(set) var backupRunning = false
    /// macOS's application firewall.
    private(set) var firewallOn: Bool?
    private(set) var firewallStealth = false
    private(set) var firewallBlockAll = false
    private(set) var isWorking = false
    private(set) var lastError: String?

    private let helper: HelperClient
    private let activity: ActivityLog

    init(helper: HelperClient, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
    }

    func isOn(_ service: BuiltInService) -> Bool { enabled[service] ?? false }

    func refresh() async {
        var states: [BuiltInService: Bool] = [:]
        for service in BuiltInService.allCases {
            if let job = service.launchdJob {
                let result = try? await ProcessRunner.run("/bin/launchctl", ["print", "system/\(job.label)"], timeout: .seconds(5))
                states[service] = result?.exitCode == 0
            }
        }
        if let result = try? await ProcessRunner.run("/usr/bin/AssetCacheManagerUtil", ["-j", "status"], timeout: .seconds(10)) {
            cache = ContentCacheStatus.parse(Data(result.stdout.utf8))
            states[.contentCaching] = cache?.activated ?? false
        }
        if let result = try? await ProcessRunner.run("/usr/sbin/cupsctl", [], timeout: .seconds(5)) {
            states[.printerSharing] = result.stdout.contains("_share_printers=1")
        }
        enabled = states

        var found: [Printer] = []
        if let list = try? await ProcessRunner.run("/usr/bin/lpstat", ["-p"], timeout: .seconds(5)) {
            for name in PrinterNames.parse(lpstat: list.stdout) {
                let options = (try? await ProcessRunner.run("/usr/bin/lpoptions", ["-p", name], timeout: .seconds(5)))?.stdout ?? ""
                found.append(Printer(name: name, description: Self.option("printer-info", in: options) ?? name,
                                     shared: options.contains("printer-is-shared=true"),
                                     model: Self.option("printer-make-and-model", in: options) ?? "",
                                     location: Self.option("printer-location", in: options) ?? "",
                                     state: Self.option("printer-state", in: options).flatMap { Int($0) } ?? 3))
            }
        }
        printers = found

        if let info = try? await ProcessRunner.run("/usr/bin/tmutil", ["destinationinfo"], timeout: .seconds(10)) {
            backupDestinations = Self.destinations(info.stdout)
        }
        if let status = try? await ProcessRunner.run("/usr/bin/tmutil", ["status"], timeout: .seconds(10)) {
            backupRunning = status.stdout.contains("Running = 1")
        }

        let firewall = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        if let state = try? await ProcessRunner.run(firewall, ["--getglobalstate"], timeout: .seconds(5)) {
            firewallOn = state.stdout.contains("State = 1") || state.stdout.contains("State = 2")
        }
        firewallStealth = (try? await ProcessRunner.run(firewall, ["--getstealthmode"], timeout: .seconds(5)))?.stdout.contains("is on") ?? false
        firewallBlockAll = (try? await ProcessRunner.run(firewall, ["--getblockall"], timeout: .seconds(5)))?.stdout.contains("enabled") ?? false

        let group = try? await ProcessRunner.run("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_ssh", "GroupMembership"], timeout: .seconds(5))
        if let group, group.exitCode == 0 {
            sshUsers = group.stdout.replacingOccurrences(of: "GroupMembership:", with: "").split(separator: " ").map(String.init)
        } else {
            sshUsers = nil
        }
    }

    /// "Name : Backups" lines from `tmutil destinationinfo`.
    static func destinations(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "Name" else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
    }

    /// `printer-info='Broadcast Copier'` from lpoptions output.
    private static func option(_ key: String, in text: String) -> String? {
        guard let range = text.range(of: " \(key)=") ?? (text.hasPrefix("\(key)=") ? text.range(of: "\(key)=") : nil) else { return nil }
        let rest = text[range.upperBound...]
        if rest.hasPrefix("'"), let end = rest.dropFirst().firstIndex(of: "'") {
            return String(rest[rest.index(after: rest.startIndex)..<end])
        }
        return rest.split(separator: " ").first.map(String.init)
    }

    func set(_ service: BuiltInService, on: Bool) async {
        await perform("\(on ? "Turning on" : "Turning off") \(service.title)") {
            try await self.helper.setBuiltInService(service, enabled: on)
        }
    }

    func setCacheLimit(gigabytes: Int) async {
        await perform("Setting the content cache limit") {
            try await self.helper.setContentCacheLimit(bytes: Int64(gigabytes) * 1_000_000_000)
        }
    }

    func flushCache() async {
        await perform("Emptying the content cache") {
            try await self.helper.flushContentCache()
        }
    }

    func setShared(_ printer: Printer, _ shared: Bool) async {
        await perform("\(shared ? "Sharing" : "Not sharing") \(printer.description)") {
            try await self.helper.setPrinterShared(printer.name, shared: shared)
        }
    }

    /// Opens one of macOS's utilities.
    static func open(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func perform(_ title: String, _ body: @escaping () async throws -> Void) async {
        isWorking = true
        lastError = nil
        activity.add("This Mac", "\(title)…")
        do {
            try await body()
            activity.add("This Mac", "\(title) — done.")
        } catch {
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("This Mac", lastError!, isError: true)
        }
        isWorking = false
        await refresh()
    }
}
#endif
