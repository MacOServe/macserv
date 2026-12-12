#if DASHBOARD
#if !SYSTEM_SERVICES
import Darwin
import Foundation
import Observation
import SwiftUI
import SystemConfiguration

/// The web dashboard for the sandboxed edition. Same page as the full edition's, served by the app's
/// own Caddy from a folder in the app's container. The app writes the status the page shows while it
/// runs (there's no job to do it when the app is closed), so the page says when it's gone stale.
@MainActor @Observable
final class MiniDashboard {
    private static let settingsName = "dashboard-mini"

    private(set) var settings: DashboardSettings
    private(set) var lastError: String?
    private(set) var isWorking = false

    init() {
        settings = SettingsFile.load(DashboardSettings.self, name: Self.settingsName) ?? DashboardSettings()
        if settings.port == 80 { settings.port = 8090 }   // 80 is the full edition's default
    }

    static var site: URL { SettingsFile.directory.appendingPathComponent("dashboard/www", isDirectory: true) }
    static var live: URL { site.appendingPathComponent("live", isDirectory: true) }

    var isOn: Bool { settings.isOn }

    /// The address other devices on the network can use (this Mac's Bonjour name).
    func address() -> URL? {
        guard isOn else { return nil }
        let host = (SCDynamicStoreCopyLocalHostName(nil) as String?).flatMap(DashboardPaths.bonjourDomain(localHostName:)) ?? "localhost"
        return URL(string: "http://\(host):\(settings.port)/")
    }

    func turnOn(port: Int, title: String, model: AppModel) async {
        guard !isWorking else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        do {
            try DashboardSettings.validate(title: title)
            guard (1024...65535).contains(port) else { throw MacServError("Use a port from 1024 to 65535.") }
            guard let web = model.controller(id: "caddy"), let module = web.module as? CaddyModule else { throw MacServError("Web isn't available.") }
            if module.sites.contains(where: { $0.port == port }) { throw MacServError("Another website already uses port \(port).") }
            var updated = settings
            updated.port = port
            updated.title = title
            try FileManager.default.createDirectory(at: Self.live, withIntermediateDirectories: true)
            updated.websiteID = try module.addInternalSite(folder: Self.site, port: port)
            settings = updated
            try save()
            try writeFiles(model: model)
            guard await web.applySettings() else { throw MacServError(web.lastError ?? "The dashboard's website couldn't be set up.") }
            if !web.isRunning { await web.start() }
            model.activity.add("Dashboard", "The dashboard is at \(address()?.absoluteString ?? "this Mac"), for this Mac and the local network.")
        } catch {
            lastError = error.localizedDescription
            await removeSite(model: model)
        }
    }

    func turnOff(model: AppModel) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        await removeSite(model: model)
        try? FileManager.default.removeItem(at: Self.site.deletingLastPathComponent())
        model.activity.add("Dashboard", "The dashboard is off.")
    }

    private func removeSite(model: AppModel) async {
        if let id = settings.websiteID, let web = model.controller(id: "caddy"), let module = web.module as? CaddyModule {
            try? module.removeSite(id)
            _ = await web.applySettings()
        }
        settings.websiteID = nil
        try? save()
    }

    /// Rewrites the page, its tiles and the status. Called as the monitor runs.
    func refresh(model: AppModel) async {
        guard isOn, !isWorking else { return }
        do { try writeFiles(model: model) } catch { lastError = error.localizedDescription }
    }

    private func save() throws { try SettingsFile.save(settings, name: Self.settingsName) }

    // MARK: Files

    private func writeFiles(model: AppModel) throws {
        try FileManager.default.createDirectory(at: Self.live, withIntermediateDirectories: true)
        try Data(DashboardRenderer.page().utf8).write(to: Self.site.appendingPathComponent("index.html"), options: .atomic)
        try Data(DashboardRenderer.script().utf8).write(to: Self.site.appendingPathComponent("dashboard.js"), options: .atomic)
        var content = Self.content(model: model, settings: settings)
        content.updated = ISO8601DateFormatter().string(from: Date())
        try content.json().write(to: Self.site.appendingPathComponent("macserv.json"), options: .atomic)
        let tiles = content.tiles
        let services = Self.serviceStates(model: model)
        Task {
            let states = await Self.tileStates(tiles)
            let status = DashboardStatus.current(services: services, tiles: states)
            try? JSONEncoder().encode(status).write(to: Self.live.appendingPathComponent("status.json"), options: .atomic)
        }
    }

    static func content(model: AppModel, settings: DashboardSettings) -> DashboardContent {
        var content = DashboardContent(title: settings.title.isEmpty ? (Host.current().localizedName ?? "Server") : settings.title)
        let host = (SCDynamicStoreCopyLocalHostName(nil) as String?).flatMap(DashboardPaths.bonjourDomain(localHostName:)) ?? "localhost"
        if let module = model.controller(id: "caddy")?.module as? CaddyModule {
            // Only websites shared on the network get a tile: the page is for other devices.
            for site in module.sites where site.isEnabled && !module.isInternal(site) && site.address.isEmpty {
                let name = site.domainName.isEmpty ? URL(fileURLWithPath: site.documentRoot).lastPathComponent : site.domainName
                content.tiles.append(.init(id: site.id.uuidString.lowercased(), name: name, url: "http://\(host):\(site.port)/",
                                           group: .websites, kind: "Website", colour: DashboardContent.colour(for: name)))
            }
        }
        content.tiles.sort { $0.name.lowercased() < $1.name.lowercased() }
        for controller in model.activeServices {
            content.services.append(.init(id: controller.id, name: controller.module.displayName))
        }
        content.alerts = model.monitor.alerts.map { alert in
            let level = switch alert.severity {
            case .info: "info"
            case .warning: "warning"
            case .critical: "critical"
            }
            return DashboardContent.Alert(level: level, title: alert.title, message: alert.message)
        }
        return content
    }

    static func serviceStates(model: AppModel) -> [String: String] {
        var states: [String: String] = [:]
        for controller in model.activeServices {
            states[controller.id] = switch controller.state {
            case .running: "running"
            case .partiallyRunning: "partly"
            default: "stopped"
            }
        }
        return states
    }

    /// "up" if the website answers with anything but a server error, as the full edition's status job checks.
    static func tileStates(_ tiles: [DashboardContent.Tile]) async -> [String: String] {
        var states: [String: String] = [:]
        for tile in tiles {
            guard let port = URL(string: tile.url)?.port, let url = URL(string: "http://127.0.0.1:\(port)/") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 2)
            request.httpMethod = "GET"
            if let (_, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse {
                states[tile.id] = http.statusCode < 500 ? "up" : "down"
            } else {
                states[tile.id] = "down"
            }
        }
        return states
    }
}

/// What the page reads from `live/status.json`.
struct DashboardStatus: Codable, Equatable, Sendable {
    struct Memory: Codable, Equatable, Sendable { var total: Int64; var used: Int64 }
    struct Disk: Codable, Equatable, Sendable { var total: Int64; var free: Int64 }
    var time: Int
    var boot: Int
    var load: [Double]
    var cpus: Int
    var memory: Memory
    var disk: Disk
    var services: [String: String]
    var tiles: [String: String]

    static func current(services: [String: String], tiles: [String: String]) -> DashboardStatus {
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &boot, &size, nil, 0)
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return DashboardStatus(
            time: Int(Date().timeIntervalSince1970), boot: Int(boot.tv_sec), load: load,
            cpus: ProcessInfo.processInfo.activeProcessorCount,
            memory: Memory(total: Int64(ProcessInfo.processInfo.physicalMemory), used: usedMemory()),
            disk: Disk(total: Int64(values?.volumeTotalCapacity ?? 0), free: values?.volumeAvailableCapacityForImportantUsage ?? 0),
            services: services, tiles: tiles)
    }

    /// In use as Activity Monitor counts it: app memory, wired and compressed.
    private static func usedMemory() -> Int64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = Int64(stats.internal_page_count) - Int64(stats.purgeable_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return pages * Int64(getpagesize())
    }
}

struct MiniDashboardSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var port = 8090
    @State private var title = ""

    var body: some View {
        let dashboard = model.dashboard
        Form {
            Section {
                Text("A page of tiles for your websites, with this Mac's status, that any device on your local network can open. It's kept up to date while MacServe Mini is open, so let it open at login.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TextField("Title", text: $title, prompt: Text(Host.current().localizedName ?? "Server")).disabled(dashboard.isOn)
                Stepper("Port \(port)", value: $port, in: 1024...65535).disabled(dashboard.isOn)
                if dashboard.isOn {
                    if let url = dashboard.address() { Link(url.absoluteString, destination: url) }
                    Button("Turn Off") { Task { await dashboard.turnOff(model: model) } }.disabled(dashboard.isWorking)
                } else {
                    Button("Turn On") { Task { await dashboard.turnOn(port: port, title: title, model: model) } }.disabled(dashboard.isWorking)
                }
                if let error = dashboard.lastError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
        .onAppear { port = dashboard.settings.port; title = dashboard.settings.title }
    }
}
#endif
#endif
