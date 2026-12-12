#if SYSTEM_SERVICES
import SwiftUI

/// Linux containers run with Apple's `container` tool: MacServ's containers, their state and
/// addresses, and the networks they use.
struct ContainersView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ManagedContainer?
    @State private var showingNetworks = false
    @State private var showingVolumes = false
    @State private var showingLogs: ManagedContainer?
    @State private var deleting: ManagedContainer?
    @State private var showingSettings = false
    /// The container whose page is showing (nil: the list).
    @State private var selected: UUID?
    @State private var tab: PageTab = .containers

    enum PageTab: String, CaseIterable, Identifiable {
        case containers = "Containers", graphs = "Graphs", logs = "Logs"
        var id: Self { self }
    }

    private var store: ContainerStore { model.containers }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16)
            if let operation = store.operation {
                OperationBar(operation: operation)
            }
            if selected == nil, store.isInstalled, !store.containers.isEmpty {
                Picker("Show", selection: $tab) {
                    ForEach(PageTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 10)
            }
            Divider()
            if !store.isInstalled {
                ContentUnavailableView {
                    Label("Apple's container tool isn't installed", systemImage: "shippingbox")
                } description: {
                    Text("It runs Linux containers in lightweight virtual machines on this Mac (Apple silicon, macOS 26 or later).")
                } actions: {
                    Button("Install") { Task { try? await model.homebrew.install(["container"]); await store.refresh() } }
                        .disabled(model.homebrew.isBusy)
                }
            } else if store.containers.isEmpty {
                ContentUnavailableView {
                    Label("No containers yet", systemImage: "shippingbox")
                } description: {
                    Text("Add a container from an image such as nginx:alpine. To put it on the web, add a website in Web › Settings › Sites that serves it.")
                } actions: {
                    Button("Add Container…") { editing = store.newContainer() }
                }
            } else if let id = selected, let container = store.containers.first(where: { $0.id == id }) {
                // (The container's own page has its own tabs.)
                ContainerDetailView(container: container,
                                    onBack: { selected = nil },
                                    onEdit: { editing = container },
                                    onLogs: { showingLogs = container },
                                    onDelete: { deleting = container })
            } else if tab == .graphs {
                ContainerGraphs(title: "All containers", samples: store.totalHistory, memoryLimitMB: store.containers.reduce(0) { $0 + $1.memoryMB })
            } else if tab == .logs {
                ContainerLogsView(source: .system)
            } else {
                List {
                    ForEach(store.containers) { container in
                        ContainerRow(container: container,
                                     state: store.state(of: container),
                                     cpu: store.cpuPercent[container.name],
                                     memory: store.stats[container.name]?.memoryBytes,
                                     isBusy: store.busy.contains(container.id))
                            .contentShape(Rectangle())
                            .onTapGesture { selected = container.id }
                    }
                }
            }
            if let error = store.lastError {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .navigationTitle("Containers")
        .toolbar {
            ToolbarItemGroup {
                Button { showingSettings = true } label: { Label("Container Settings", systemImage: "gearshape") }
                    .help("Defaults for new containers, and disk space")
                    .disabled(!store.isInstalled)
                Button { showingVolumes = true } label: { Label("Volumes", systemImage: "externaldrive") }
                    .help("Volumes keep containers' data")
                    .disabled(!store.systemRunning)
                Button { showingNetworks = true } label: { Label("Networks", systemImage: "network") }
                    .help("Container networks")
                    .disabled(!store.systemRunning)
                Button { editing = store.newContainer() } label: { Label("Add Container", systemImage: "plus") }
                    .help("Add a container")
                    .disabled(!store.isInstalled)
            }
        }
        .sheet(item: $editing) { container in
            ContainerEditor(container: container, networks: store.networks.map(\.name),
                            others: store.containers.filter { $0.id != container.id }) { updated in
                Task { await store.apply(updated) }
            }
        }
        .sheet(isPresented: $showingNetworks) { NetworksSheet() }
        .sheet(isPresented: $showingVolumes) { VolumesSheet() }
        .sheet(isPresented: $showingSettings) { ContainerSettingsSheet() }
        .sheet(item: $showingLogs) { container in LogsSheet(container: container) }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { container in
            Button("Delete Container, Keep Its Data", role: .destructive) { selected = nil; Task { await store.delete(container) } }
            if !container.volumeNames.isEmpty {
                Button("Delete Container and Its Volumes", role: .destructive) { selected = nil; Task { await store.delete(container, deleteVolumes: true) } }
            }
        } message: { container in
            Text(container.volumeNames.isEmpty
                 ? "The container is removed. Folders it used on this Mac, and their data, are kept."
                 : "The container is removed. Its volumes (\(container.volumeNames.joined(separator: ", "))) are kept unless you delete them too, which can't be undone. Folders on this Mac are always kept.")
        }
        .task {
            while !Task.isCancelled {
                await store.refresh()
                await store.refreshStats()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "shippingbox").font(.largeTitle).frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Containers").font(.title2.bold())
                HStack(spacing: 6) {
                    StatusDot(state: store.systemNotResponding ? .failed : (store.systemRunning ? .running : .stopped))
                    Text(store.systemNotResponding ? "Container services aren't responding"
                         : store.systemRunning ? "Container services running" : "Container services stopped")
                        .foregroundStyle(store.systemNotResponding ? .red : .secondary)
                }
            }
            Spacer()
            if store.isInstalled {
                if store.systemNotResponding {
                    Button("Restart Services") { Task { await store.restartSystem() } }
                        .buttonStyle(.borderedProminent)
                        .help("Unloads Apple's container services and starts them again")
                } else if store.systemRunning {
                    Button("Stop Services") { Task { await store.stopSystem() } }
                        .help("Stops every container, then Apple's container services")
                        .disabled(store.operation != nil)
                } else {
                    Button("Start Services") { Task { await store.startSystem() } }
                        .disabled(store.operation != nil)
                }
            }
        }
    }

}

private struct ContainerRow: View {
    let container: ManagedContainer
    let state: ContainerState?
    let cpu: Double?
    let memory: Double?
    let isBusy: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let running = state?.isRunning == true
        HStack(spacing: 10) {
            Image(systemName: running ? "circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(running ? .green : .secondary)
                .accessibilityLabel(running ? "Running" : "Not running")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(container.name).font(.headline)
                    Text(container.image).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(summary(running: running)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if isBusy { ProgressView().controlSize(.small) }
            if running {
                Button("Stop") { Task { await model.containers.stop(container) } }.disabled(isBusy)
            } else {
                Button("Start") { Task { await model.containers.start(container) } }.disabled(isBusy)
            }
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .help("Click to see \(container.name)'s details")
    }

    private func summary(running: Bool) -> String {
        var parts: [String] = [running ? "Running" : (state == nil ? "Not created yet" : "Stopped")]
        if running, let address = state?.address { parts.append(address) }
        if running, let cpu { parts.append(String(format: "CPU %.0f%%", cpu)) }
        if running, let memory { parts.append(String(format: "%.0f of %d MB", memory / 1_048_576, container.memoryMB)) }
        if let port = container.ports.first { parts.append("port \(port.hostPort)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Editor

private struct ContainerEditor: View {
    @State var container: ManagedContainer
    let networks: [String]
    let others: [ManagedContainer]
    let onSave: (ManagedContainer) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var command = ""
    @State private var choosingFolderFor: UUID?
    @State private var isChecking = false
    @State private var checkMessage: String?
    @State private var confirmingDataLoss: [String]?

    /// An existing container (changing it replaces it, so unkept data would be lost).
    private var exists: Bool { model.containers.state(of: container) != nil }
    private var imageDescription: ImageDescription? { model.containers.imageDescriptions[container.image.trimmingCharacters(in: .whitespaces)] }
    private var unkept: [String] { imageDescription.map { container.unkeptDataPaths($0) } ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(others.count == 0 && container.image.isEmpty ? "New Container" : "Container").font(.headline)
            Form {
                Section {
                    TextField("Name", text: $container.name, prompt: Text("ghost"))
                    HStack {
                        TextField("Image", text: $container.image, prompt: Text("ghost:5-alpine"))
                        Button("Check Image") { Task { await checkImage() } }
                            .disabled(container.image.trimmingCharacters(in: .whitespaces).isEmpty || isChecking)
                            .help("Download the image and add volumes and ports for what it declares")
                        if isChecking { ProgressView().controlSize(.small) }
                    }
                    if let checkMessage {
                        Text(checkMessage).font(.callout).foregroundStyle(.secondary)
                    }
                    TextField("Command (optional)", text: $command, prompt: Text("The image's own"))
                } footer: {
                    Text("Images come from Docker Hub unless the name includes a registry (ghcr.io/…). The name is also its hostname. Check Image reads where the image keeps its data and which ports it uses.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach($container.ports) { $port in
                        HStack(spacing: 8) {
                            Text("Container port").foregroundStyle(.secondary)
                            TextField("Container port", value: $port.containerPort, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 70)
                            Picker("Protocol", selection: $port.proto) { Text("TCP").tag("tcp"); Text("UDP").tag("udp") }
                                .labelsHidden().fixedSize()
                            Text("on this Mac").foregroundStyle(.secondary)
                            TextField("Port on this Mac", value: $port.hostPort, format: .number.grouping(.never))
                                .labelsHidden()
                                .frame(width: 70)
                            Picker("Reachable from", selection: $port.access) {
                                ForEach(ManagedContainer.Port.Access.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Spacer(minLength: 0)
                            removeButton { container.ports.removeAll { $0.id == port.id } }
                        }
                    }
                    Button("Add Port") {
                        var port = ManagedContainer.Port()
                        port.hostPort = ManagedContainer.nextFreePort(after: others + [container])
                        container.ports.append(port)
                    }
                } header: {
                    Text("Ports")
                } footer: {
                    Text("“This Mac only” is for apps you put behind a website (Web › Sites › Serves: an app), which adds HTTPS and port 80/443. Ports on this Mac must be 1024 or above.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    ForEach($container.mounts) { $mount in
                        HStack {
                            Picker("", selection: $mount.kind) {
                                ForEach(ManagedContainer.Mount.Kind.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            if mount.kind == .volume {
                                TextField("Volume name", text: $mount.volumeName, prompt: Text("\(container.name)-data"))
                            } else {
                                TextField("Folder on this Mac", text: $mount.hostPath, prompt: Text("/Users/Shared/ghost"))
                                Button("Choose…") { choosingFolderFor = mount.id }
                            }
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField("In the container", text: $mount.containerPath, prompt: Text("/var/lib/ghost/content"))
                            Toggle("Read only", isOn: $mount.readOnly).toggleStyle(.checkbox)
                            removeButton { container.mounts.removeAll { $0.id == mount.id } }
                        }
                    }
                    if !unkept.isEmpty {
                        HStack {
                            Label("The image keeps data in \(unkept.joined(separator: ", ")), which isn't kept: it's lost whenever the container is replaced.",
                                  systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button(model.containers.defaults.dataKind == .volume ? "Keep in Volumes" : "Keep in Folders") {
                                if let imageDescription { _ = container.adopt(ImageDescription(dataPaths: imageDescription.dataPaths), others: others, storage: model.containers.defaults) }
                            }
                        }
                        .font(.callout)
                    }
                    HStack {
                        Button("Add Volume") {
                            container.mounts.append(.init(kind: .volume, volumeName: "\(container.name)-data"))
                        }
                        Button("Add Folder") { container.mounts.append(.init(kind: .folder)) }
                    }
                } header: {
                    Text("Kept data")
                } footer: {
                    Text(container.mounts.isEmpty
                         ? "Nothing in this container is kept: it's replaced whenever you change these settings, and everything inside it goes. Put the app's data in a volume or a folder."
                         : "Volumes and folders survive the container being replaced or deleted. A volume is managed by Apple's container tool (see Volumes); a folder is one you can open in the Finder.")
                        .foregroundStyle(container.mounts.isEmpty ? .orange : .secondary)
                }

                Section("Environment") {
                    ForEach($container.environment) { $variable in
                        HStack {
                            TextField("Name", text: $variable.name, prompt: Text("DATABASE_URL")).frame(width: 180)
                            TextField("Value", text: $variable.value)
                            removeButton { container.environment.removeAll { $0.id == variable.id } }
                        }
                    }
                    Button("Add Variable") { container.environment.append(.init()) }
                }

                Section {
                    Toggle("Intel (amd64) image, run with Rosetta", isOn: $container.intelWithRosetta)
                    TextField("Run as user", text: $container.user, prompt: Text("The image's own (or 1000:1000)"))
                    TextField("Working folder", text: $container.workingDirectory, prompt: Text("The image's own"))
                    Toggle("Init process (passes on signals, tidies finished processes)", isOn: $container.useInit)
                    Toggle("Read-only system disk (only kept data can be written)", isOn: $container.readOnlyRoot)
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Most images need none of these. Rosetta runs images built only for Intel Macs and PCs; they're slower than native ones.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Picker("Network", selection: $container.network) {
                        ForEach(Array(Set(networks + [container.network])).sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    Stepper("CPUs: \(container.cpus)", value: $container.cpus, in: 1...16)
                    Picker("Memory", selection: $container.memoryMB) {
                        ForEach([256, 512, 1024, 2048, 4096, 8192, 16_384], id: \.self) { mb in
                            Text(mb < 1024 ? "\(mb) MB" : "\(mb / 1024) GB").tag(mb)
                        }
                    }
                    Toggle("Keep running", isOn: $container.keepRunning)
                } header: {
                    Text("Running")
                } footer: {
                    Text("Each container is a small virtual machine with a fixed amount of memory; an app that needs more than it has slows to a crawl rather than failing. Keep running starts it when MacServ starts and again if it stops. Containers run while you're logged in to this Mac.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and Start") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 820, height: 700)
        .onAppear { command = container.arguments.joined(separator: " ") }
        .confirmationDialog("Replace \(container.name) and lose its data?", isPresented: Binding(
            get: { confirmingDataLoss != nil }, set: { if !$0 { confirmingDataLoss = nil } }
        ), presenting: confirmingDataLoss) { _ in
            Button("Keep the Data, Then Save") {
                if let imageDescription { _ = container.adopt(ImageDescription(dataPaths: imageDescription.dataPaths), others: others, storage: model.containers.defaults) }
                finishSave()
            }
            Button("Replace Anyway", role: .destructive) { finishSave() }
        } message: { paths in
            Text("Saving replaces the container. The image keeps data in \(paths.joined(separator: ", ")), and that isn't in a volume or folder, so it would be lost. New volumes start empty.")
        }
        .fileImporter(isPresented: Binding(get: { choosingFolderFor != nil }, set: { if !$0 { choosingFolderFor = nil } }),
                      allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result, let id = choosingFolderFor,
               let index = container.mounts.firstIndex(where: { $0.id == id }) {
                container.mounts[index].hostPath = url.path
            }
        }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("Remove")
    }

    private func tidy() {
        container.name = container.name.trimmingCharacters(in: .whitespaces).lowercased()
        container.image = container.image.trimmingCharacters(in: .whitespaces)
        container.arguments = command.split(separator: " ").map(String.init)
    }

    /// Downloads the image and adds a volume for each data path and a port for each port it declares.
    private func checkImage() async {
        tidy()
        error = nil
        isChecking = true
        defer { isChecking = false }
        do {
            let description = try await model.containers.describeImage(container.image)
            let added = container.adopt(description, others: others, storage: model.containers.defaults)
            checkMessage = added.isEmpty
                ? (description.dataPaths.isEmpty && description.ports.isEmpty
                   ? "The image doesn't declare any data folders or ports; check its documentation for where it keeps data."
                   : "Everything the image declares is already set up.")
                : "Added " + added.joined(separator: ", ") + ". Review them, then save."
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        tidy()
        do {
            try container.validate(otherContainers: others)
        } catch {
            self.error = error.localizedDescription
            return
        }
        // A new container: check the image first, so its data is kept from the start.
        if !exists && imageDescription == nil {
            Task {
                await checkImage()
                if error == nil, checkMessage?.hasPrefix("Added") != true { finishSave() }
            }
            return
        }
        if exists && !unkept.isEmpty {
            confirmingDataLoss = unkept
            return
        }
        finishSave()
    }

    private func finishSave() {
        onSave(container)
        dismiss()
    }
}

// MARK: - Networks

private struct NetworksSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isPrivate = true
    @State private var subnet = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Container Networks").font(.headline)
            Form {
                Section {
                    ForEach(model.containers.networks) { network in
                        HStack {
                            Image(systemName: network.isPrivate ? "lock.shield" : "globe")
                            VStack(alignment: .leading) {
                                Text(network.name).font(.headline)
                                Text("\(network.isPrivate ? "Private" : "NAT (can reach the internet)") · \(network.subnet)")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !network.isBuiltIn {
                                Button(role: .destructive) {
                                    Task {
                                        do { try await model.containers.deleteNetwork(network) } catch { self.error = error.localizedDescription }
                                    }
                                } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section {
                    TextField("Name", text: $name, prompt: Text("backend"))
                    Picker("Type", selection: $isPrivate) {
                        Text("Private: only this Mac and its containers").tag(true)
                        Text("NAT: containers can reach the internet").tag(false)
                    }
                    TextField("Subnet (optional)", text: $subnet, prompt: Text("192.168.70.0/24"))
                    Button("Create Network") {
                        Task {
                            do {
                                try await model.containers.createNetwork(name: name, isPrivate: isPrivate, subnet: subnet)
                                name = ""; subnet = ""; error = nil
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(name.isEmpty)
                } header: {
                    Text("New network")
                } footer: {
                    Text("Every container gets its own address on its network, which this Mac can always reach. Containers on a private network can't reach the internet or other networks, which suits databases and internal services. A container joins one network, chosen in its settings.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 560, height: 560)
    }
}

private struct LogsSheet: View {
    let container: ManagedContainer
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = "Loading…"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Logs for \(container.name)").font(.headline)
            ScrollView {
                Text(text.isEmpty ? "No output yet." : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            HStack {
                Button("Refresh") { Task { text = await model.containers.logs(container) } }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 520)
        .task { text = await model.containers.logs(container) }
    }
}

/// What MacServ is doing with containers, with a running timer. After 15 seconds on one
/// container it offers Force Stop; for the services, Restart Services.
private struct OperationBar: View {
    let operation: ContainerStore.Operation
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(operation.started))
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("\(operation.title)… \(seconds) s").monospacedDigit()
                Spacer()
                if seconds >= 15 {
                    if let id = operation.containerID, let container = model.containers.containers.first(where: { $0.id == id }) {
                        Button("Force Stop") { Task { await model.containers.forceStop(container) } }
                            .help("Kill \(container.name)'s VM straight away")
                    } else if operation.title != "Restarting container services" {
                        Button("Restart Services") { Task { await model.containers.restartSystem() } }
                            .help("Unload Apple's container services, end every container's VM, and start again")
                    }
                }
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.background.secondary)
        }
    }
}

// MARK: - Volumes

private struct VolumesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var deleting: ContainerVolume?

    var body: some View {
        let store = model.containers
        VStack(alignment: .leading, spacing: 12) {
            Text("Volumes").font(.headline)
            Form {
                Section {
                    if store.volumes.isEmpty { Text("No volumes yet.").foregroundStyle(.secondary) }
                    ForEach(store.volumes) { volume in
                        let users = store.users(of: volume)
                        HStack {
                            Image(systemName: "externaldrive")
                            VStack(alignment: .leading) {
                                Text(volume.name).font(.headline)
                                Text([store.usedBytes(volume).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " used" },
                                      users.isEmpty ? "Not used by MacServ's containers" : "Used by " + users.joined(separator: ", ")]
                                        .compactMap { $0 }.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { deleting = volume } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .disabled(!users.isEmpty)
                                .help(users.isEmpty ? "Delete this volume and everything in it" : "A container uses this volume")
                        }
                    }
                } footer: {
                    Text("A volume keeps a container's data when the container is replaced or deleted. Each is a disk image that only takes the space actually used. Volumes made outside MacServ are listed too.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 560, height: 460)
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { volume in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await model.containers.deleteVolume(volume) } catch { self.error = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("Everything in it is deleted. This can't be undone.")
        }
        .task { await model.containers.refresh() }
    }
}

// MARK: - Graphs and logs

/// CPU and memory over time, one measure per chart.
struct ContainerGraphs: View {
    let title: String
    let samples: [MetricSample]
    let memoryLimitMB: Int
    @State private var range: TimeInterval = 900

    var body: some View {
        let cutoff = Date().addingTimeInterval(-range)
        let shown = samples.filter { $0.time >= cutoff }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Picker("Time range", selection: $range) {
                        Text("15 minutes").tag(TimeInterval(900))
                        Text("1 hour").tag(TimeInterval(3600))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Text("\(title) · updated every 10 seconds while MacServ is open")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if shown.isEmpty {
                    ContentUnavailableView("No readings yet", systemImage: "chart.xyaxis.line",
                                           description: Text("Graphs fill in while containers are running."))
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    MetricChart(title: "CPU", unit: "% of one core", range: range, format: "%.1f%%",
                                points: shown.map { .init(time: $0.time, value: $0.cpu) }, minimumTop: 10)
                    MetricChart(title: "Memory", unit: "MB used (of \(memoryLimitMB) MB allowed)", range: range, format: "%.0f MB",
                                points: shown.map { .init(time: $0.time, value: $0.memoryMB) }, minimumTop: 64)
                    MetricChart(title: "Processes", unit: "running", range: range, format: "%.0f",
                                points: shown.map { .init(time: $0.time, value: Double($0.processes)) }, minimumTop: 5)
                }
            }
            .padding(20)
        }
    }
}

/// A container's output, or the container services' own log, refreshed every few seconds.
struct ContainerLogsView: View {
    enum Source: Equatable {
        case system
        case container(ManagedContainer)
    }

    let source: Source
    @Environment(AppModel.self) private var model
    @State private var text = "Loading…"
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(source == .system ? "Apple's container services (last hour)" : "Output of the container (last 300 lines)")
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Keep updating", isOn: $follow)
                Button("Refresh") { Task { await load() } }
            }
            .padding(10)
            Divider()
            ScrollView {
                Text(text.isEmpty ? "No output yet." : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .defaultScrollAnchor(.bottom)
        }
        .task(id: follow) {
            await load()
            while follow, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await load()
            }
        }
    }

    private func load() async {
        switch source {
        case .system: text = await model.containers.systemLogs()
        case .container(let container): text = await model.containers.logs(container)
        }
    }
}
#endif
