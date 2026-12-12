import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    @State private var addresses: [(interface: String, address: String)] = []

    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Edition.productName) Overview").font(.largeTitle.bold())
                    Text(([NetworkInfo.computerName, NetworkInfo.hostName] + addresses.map { "\($0.address) (\($0.interface))" })
                            .joined(separator: "  ·  "))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HelperBanner(selection: $selection)
                AppUpdateBanner()

                if !model.monitor.alerts.isEmpty {
                    Text("Alerts").font(.title2.bold())
                    VStack(spacing: 8) {
                        ForEach(model.monitor.alerts) { alert in
                            AlertRow(alert: alert) { model.monitor.dismiss(alert) }
                        }
                    }
                }

                Text("Services").font(.title2.bold())
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.activeServices) { controller in
                        Button {
                            selection = .service(controller.id)
                        } label: {
                            ServiceCard(controller: controller, latest: model.monitor.samples[controller.id]?.last)
                        }
                        .buttonStyle(.plain)
                    }
                    #if SYSTEM_SERVICES
                    if model.components.isEnabled(.containers) {
                        let running = model.containers.containers.filter { model.containers.state(of: $0)?.isRunning == true }.count
                        OverviewCard(title: "Containers", symbol: "shippingbox", state: model.containers.overallState,
                                     detail: model.containers.containers.isEmpty ? "None yet" : "\(running) of \(model.containers.containers.count) running") {
                            selection = .containers
                        }
                    }
                    if model.components.isEnabled(.fileSharing) {
                        let shares = model.fileSharing.shares.count
                        OverviewCard(title: "File Sharing", symbol: "folder.badge.person.crop", state: model.fileSharing.isEnabled ? .running : .stopped,
                                     detail: (model.fileSharing.isEnabled ? "On" : "Off") + " · \(shares) share\(shares == 1 ? "" : "s")") {
                            selection = .fileSharing
                        }
                    }
                    #endif
                }

                #if SYSTEM_SERVICES
                Text("This Mac").font(.title2.bold())
                LazyVGrid(columns: columns, spacing: 16) {
                    #if SYSTEM_SERVICES
                    let on = BuiltInService.allCases.filter { model.builtIn.isOn($0) }
                    OverviewCard(title: "Built-in Services", symbol: "macwindow.on.rectangle", state: on.isEmpty ? .stopped : .running,
                                 detail: on.isEmpty ? "All off" : on.map(\.shortTitle).joined(separator: ", ") + " on") {
                        selection = .builtIn
                    }
                    #endif
                    let tasks = model.tasks.tasks
                    let failed = model.tasks.failures.count
                    OverviewCard(title: "Scheduled Tasks", symbol: "calendar.badge.clock",
                                 state: tasks.isEmpty ? .stopped : (failed > 0 ? .failed : .running),
                                 detail: tasks.isEmpty ? "None yet" : (failed > 0 ? "\(failed) of \(tasks.count) failed" : "\(tasks.count) task\(tasks.count == 1 ? "" : "s"), all fine")) {
                        selection = .tasks
                    }
                    #if SYSTEM_SERVICES
                    OverviewCard(title: "Power", symbol: "power", state: model.keepAwake.isOn ? .running : .stopped,
                                 detail: model.keepAwake.isOn ? "Preventing sleep" : "Can sleep") {
                        selection = .power
                    }
                    #endif
                }
                #endif

                #if SYSTEM_SERVICES
                Text("Packages").font(.title2.bold())
                HStack {
                    if model.homebrew.isAvailable {
                        let count = model.homebrew.outdatedCount
                        Text(count == 0 ? "All MacServ packages are up to date." : "\(count) package update(s) available.")
                    } else {
                        Text("Homebrew isn't installed yet.")
                    }
                    Spacer()
                    Button("Open Homebrew") { selection = .homebrew }
                }
                #endif
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Overview")
        .task {
            addresses = NetworkInfo.ipv4Addresses()
            #if SYSTEM_SERVICES
            await model.builtIn.refresh()
            #endif
            #if SYSTEM_SERVICES
            await model.tasks.refresh()
            if model.components.isEnabled(.fileSharing) { await model.fileSharing.refresh() }
            #endif
        }
    }
}

/// A card for something that isn't a ServiceController (containers, file sharing, This Mac).
struct OverviewCard: View {
    let title: String
    let symbol: String
    let state: ServiceController.State
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title).frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    HStack(spacing: 6) {
                        StatusDot(state: state)
                        Text(detail).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An alert with its severity shown by icon and word, never colour alone.
struct AlertRow: View {
    let alert: ServerAlert
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: alert.severity.symbol)
                .foregroundStyle(color)
                .font(.title3)
                .accessibilityLabel(alert.severity.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title).font(.headline)
                Text(alert.message).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button("Dismiss", action: dismiss)
                .buttonStyle(.borderless)
                .help("Hide until this happens again")
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var color: Color {
        switch alert.severity {
        case .info: .blue
        case .warning: .orange
        case .critical: .red
        }
    }
}

struct ServiceCard: View {
    let controller: ServiceController
    var latest: MetricSample?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: controller.module.symbolName)
                .font(.title)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.module.displayName).font(.headline)
                StatusBadge(state: controller.state)
                if controller.isRunning, let latest {
                    Text(String(format: "CPU %.1f%% · %.0f MB", latest.cpu, latest.memoryMB))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}
