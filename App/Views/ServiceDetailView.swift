import SwiftUI

/// A request to open a service's page on a particular tab (and, for Web, at a particular website), made from another page.
@MainActor
enum ServiceNavigation {
    private static var request: (service: String, tab: ServiceDetailView.Tab)?
    /// The website the Web settings page should scroll to.
    static var site: UUID?

    static func open(_ service: String, tab: ServiceDetailView.Tab, site: UUID? = nil, selection: Binding<SidebarItem?>) {
        request = (service, tab)
        self.site = site
        selection.wrappedValue = .service(service)
    }

    static func take(for service: String) -> ServiceDetailView.Tab? {
        guard let request, request.service == service else { return nil }
        self.request = nil
        return request.tab
    }
}

struct ServiceDetailView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        /// Web only: PHP's own page, embedded.
        case php = "PHP"
        case settings = "Settings"
        // Graphs sit beside Logs: the two you look at together when something's wrong.
        case graphs = "Graphs"
        case logs = "Logs"
        var id: Self { self }
    }

    @Environment(AppModel.self) private var model
    let controller: ServiceController
    @Binding var selection: SidebarItem?
    /// Shown inside another service's page (PHP inside Web): a smaller header, no PHP tab.
    var embedded = false
    @State private var tab: Tab

    init(controller: ServiceController, selection: Binding<SidebarItem?>, embedded: Bool = false, initialTab: Tab = .overview) {
        self.controller = controller
        self._selection = selection
        self.embedded = embedded
        self._tab = State(initialValue: ServiceNavigation.take(for: controller.id) ?? initialTab)
    }

    /// PHP, when this is Web's page and PHP is switched on in Components.
    private var php: ServiceController? {
        guard !embedded, controller.id == "apache", model.components.isEnabled(.php) else { return nil }
        return model.controller(id: "php")
    }

    private var tabs: [Tab] { Tab.allCases.filter { $0 != .php || php != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(embedded ? 10 : 16)
            Picker("Section", selection: $tab) {
                ForEach(tabs) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
            Divider()
            Group {
                switch tab {
                case .overview: overview
                case .php:
                    if let php {
                        ServiceDetailView(controller: php, selection: $selection, embedded: true).id("php")
                    }
                case .graphs: MetricsView(controller: controller)
                case .settings: controller.module.makeSettingsView(controller: controller)
                case .logs: LogView(paths: controller.module.logFiles(in: model.context))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle(embedded ? "Web" : controller.module.displayName)
        .task {
            while !Task.isCancelled {
                // The monitor refreshes status every 5 seconds; this adds the slower clash checks.
                await controller.refreshStatus()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: controller.module.symbolName)
                .font(embedded ? .title2 : .largeTitle)
                .frame(width: embedded ? 30 : 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.module.displayName).font(embedded ? .headline : .title2.bold())
                StatusBadge(state: controller.state)
            }
            Spacer()
            actions
        }
    }

    @ViewBuilder private var actions: some View {
        let busy = controller.isWorking || model.packages.isBusy
        if !controller.isPackageInstalled {
            Button("Install") { Task { await controller.install() } }
                .disabled(busy || !model.packages.isAvailable)
        } else {
            let helperReady = model.host.isReady
            let running = controller.state == .running || controller.state == .partiallyRunning
            HStack {
                Button("Start") { Task { await controller.start() } }
                    .disabled(busy || !helperReady || running)
                Button("Stop") { Task { await controller.stop() } }
                    .disabled(busy || !helperReady || controller.state == .stopped)
                Button("Restart") { Task { await controller.restart() } }
                    .disabled(busy || !helperReady)
            }
        }
    }

    private var overview: some View {
        Form {
            #if SYSTEM_SERVICES
            if !model.helper.isReady {
                Section { HelperBanner(selection: $selection) }
            }
            #endif
            if !controller.conflicts.isEmpty {
                Section("Needs attention") {
                    ForEach(controller.conflicts) { conflict in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(conflict.message).textSelection(.enabled)
                            Spacer()
                            if let title = conflict.fixTitle {
                                Button(title) { Task { await controller.resolve(conflict) } }
                                    .disabled(controller.isWorking)
                            }
                        }
                    }
                }
            }
            if let error = controller.lastError {
                Section("Last error") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            if !controller.module.addresses.isEmpty {
                Section("Address") {
                    ForEach(controller.module.addresses, id: \.self) { url in
                        LabeledContent {
                            HStack {
                                if let target = controller.module.editTarget(for: url) {
                                    Button("Edit…") {
                                        controller.module.requestEdit(target)
                                        tab = .settings
                                    }
                                    .help("Change this website's settings")
                                }
                                Button("Open in Browser") { NSWorkspace.shared.open(url) }
                                    .disabled(controller.state != .running)
                            }
                        } label: {
                            Text(url.absoluteString).textSelection(.enabled)
                        }
                    }
                }
            }
            if controller.isRunning, let latest = model.monitor.samples[controller.id]?.last {
                Section("Live") {
                    LabeledContent("CPU", value: String(format: "%.1f%% of one core", latest.cpu))
                    LabeledContent("Memory", value: String(format: "%.0f MB in %d process%@", latest.memoryMB, latest.processes, latest.processes == 1 ? "" : "es"))
                    if let rate = latest.requestsPerSecond {
                        LabeledContent("Requests", value: String(format: "%.1f per second", rate))
                    }
                    if let queries = latest.queriesPerSecond {
                        LabeledContent("Queries", value: String(format: "%.1f per second", queries))
                    }
                    if let connections = latest.connections {
                        LabeledContent("Connections", value: "\(connections)")
                    }
                    if let busy = latest.busyWorkers {
                        LabeledContent("Busy workers", value: "\(busy)")
                    }
                    Button("Show Graphs") { tab = .graphs }
                }
            }
            Section("About") {
                Text(controller.module.summary)
            }
            #if SYSTEM_SERVICES
            packages
            #endif
            Section("Processes") {
                if controller.daemonStatuses.isEmpty {
                    Text(model.host.isReady ? "No information yet." : "Enable the helper to see process status.")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.daemonStatuses.keys.sorted(), id: \.self) { label in
                    if let status = controller.daemonStatuses[label] {
                        LabeledContent(label) {
                            Text(Self.describe(status)).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var packages: some View {
        let homebrew = model.packages
        let outdated = controller.outdatedFormulae
        let rollback = controller.rollbackVersions
        let busy = controller.isWorking || homebrew.isBusy
        Section {
            ForEach(controller.module.formulae, id: \.self) { name in
                let formula = homebrew.formulae[name]
                LabeledContent(name) {
                    HStack {
                        if let active = homebrew.activeVersion(name) ?? formula?.installedVersion {
                            if outdated.contains(name), let latest = formula?.latestVersion {
                                Text("\(active) (\(latest) available)")
                            } else {
                                Text(active)
                            }
                        } else {
                            Text("Not installed").foregroundStyle(.secondary)
                        }
                        if formula?.isPinned == true {
                            Label("Pinned", systemImage: "pin.fill").foregroundStyle(.secondary)
                            Button("Unpin") { Task { try? await homebrew.unpin(name) } }
                                .disabled(busy)
                                .help("Let upgrades include \(name) again")
                        }
                    }
                }
            }
            if !outdated.isEmpty || !rollback.isEmpty {
                HStack {
                    if !outdated.isEmpty {
                        Button("Upgrade") { Task { await controller.safeUpgrade() } }
                            .disabled(busy)
                    }
                    if !rollback.isEmpty {
                        Button("Roll Back to " + rollback.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) {
                            Task { await controller.rollBack() }
                        }
                        .disabled(busy)
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
            }
        } header: {
            Text("Packages")
        } footer: {
            Text(outdated.isEmpty && rollback.isEmpty
                 ? "Up to date as of the last check (Homebrew › Check for Updates; MacServ also checks daily)."
                 : "Upgrade keeps the current version, checks the configuration with the new one and, if the service is running, restarts it and checks it answers. If anything fails, it goes straight back. Roll Back returns to the kept version and pins it until you unpin it.")
                .foregroundStyle(.secondary)
        }
    }

    private static func describe(_ status: DaemonStatus) -> String {
        switch status.state {
        case .notInstalled: "Not set up"
        case .stopped: "Stopped"
        case .loaded: "Not running" + (status.lastExitStatus.map { " — last exit: \($0)" } ?? "")
        case .running: "Running" + (status.pid.map { " (pid \($0))" } ?? "")
        }
    }
}
