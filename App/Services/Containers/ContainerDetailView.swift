#if SYSTEM_SERVICES
import SwiftUI

/// One container's page: what it's doing, where to reach it, what it keeps, and what can be
/// done with it.
struct ContainerDetailView: View {
    let container: ManagedContainer
    let onBack: () -> Void
    let onEdit: () -> Void
    let onLogs: () -> Void
    let onDelete: () -> Void

    @Environment(AppModel.self) private var model
    /// Erasing data is behind a padlock, like System Settings.
    @State private var unlocked = false
    @State private var confirmingErase = false
    @State private var tab: Tab = .overview

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", graphs = "Graphs", logs = "Logs"
        var id: Self { self }
    }

    private var store: ContainerStore { model.containers }
    private var state: ContainerState? { store.state(of: container) }
    private var running: Bool { state?.isRunning == true }
    private var busy: Bool { store.busy.contains(container.id) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) { Label("Containers", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Spacer()
                Picker("Show", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Text(container.name).font(.headline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            switch tab {
            case .overview: overview
            case .graphs:
                ContainerGraphs(title: container.name, samples: store.history[container.name] ?? [], memoryLimitMB: container.memoryMB)
            case .logs:
                ContainerLogsView(source: .container(container))
            }
        }
    }

    private var overview: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox").font(.largeTitle)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(container.name).font(.title2.bold())
                        HStack(spacing: 6) {
                            StatusDot(state: running ? .running : (container.keepRunning && state != nil ? .failed : .stopped))
                            Text(running ? "Running" : (state == nil ? "Not created yet" : "Stopped")).foregroundStyle(.secondary)
                            if busy { ProgressView().controlSize(.small) }
                        }
                    }
                    Spacer()
                }
                actions
            }

            if running {
                Section("Now") {
                    if let cpu = store.cpuPercent[container.name] {
                        LabeledContent("CPU", value: String(format: "%.1f%% (of %d CPU%@)", cpu, container.cpus, container.cpus == 1 ? "" : "s"))
                    }
                    if let stats = store.stats[container.name] {
                        LabeledContent("Memory", value: String(format: "%.0f MB used of %d MB", stats.memoryBytes / 1_048_576, container.memoryMB))
                        LabeledContent("Processes", value: "\(stats.processes)")
                    }
                }
            }

            Section("Network") {
                LabeledContent("Network", value: container.network)
                LabeledContent("Address") {
                    Text(state?.address.map { "\($0) (changes when it restarts)" } ?? "Assigned when it starts")
                        .textSelection(.enabled)
                }
                if container.ports.isEmpty {
                    Text("No ports published. Add one in Edit to reach it from this Mac or behind a website.")
                        .foregroundStyle(.secondary)
                }
                ForEach(container.ports) { port in
                    LabeledContent("Port \(port.containerPort)/\(port.proto)") {
                        HStack {
                            Text("\(port.access == .thisMac ? "127.0.0.1" : "every address"):\(port.hostPort)")
                                .textSelection(.enabled)
                            if port.proto == "tcp" {
                                Button("Open in Browser") {
                                    if let url = URL(string: "http://127.0.0.1:\(port.hostPort)/") { NSWorkspace.shared.open(url) }
                                }
                                .disabled(!running)
                            }
                        }
                    }
                }
            }

            Section {
                if container.mounts.isEmpty {
                    Label("Nothing is kept: everything inside the container goes when it's replaced. Edit it to add a volume or folder.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                ForEach(container.mounts) { mount in
                    LabeledContent(mount.containerPath) {
                        HStack {
                            Text(mount.kind == .volume ? "Volume \(mount.volumeName)" : mount.hostPath)
                                .lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                            if let volume = store.volumes.first(where: { $0.name == mount.volumeName }), mount.kind == .volume,
                               let bytes = store.usedBytes(volume) {
                                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).foregroundStyle(.secondary)
                            }
                            if mount.readOnly { Text("read only").foregroundStyle(.secondary) }
                            Button("Show in Finder") { store.showInFinder(mount) }
                        }
                    }
                }
                if !container.mounts.isEmpty {
                    HStack {
                        Button {
                            unlocked.toggle()
                        } label: {
                            Image(systemName: unlocked ? "lock.open" : "lock")
                        }
                        .buttonStyle(.borderless)
                        .help(unlocked ? "Lock" : "Click the lock to allow erasing data")
                        Text(unlocked ? "Erasing is unlocked." : "Click the lock to erase this container's data.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Erase Data…", role: .destructive) { confirmingErase = true }
                            .disabled(!unlocked || busy)
                    }
                }
            } header: {
                Text("Kept data")
            } footer: {
                Text("Volumes and folders survive the container being replaced or deleted. A volume is a disk image managed by Apple's container tool; Show in Finder shows its file.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Image and options") {
                LabeledContent("Image", value: container.image)
                if !container.arguments.isEmpty { LabeledContent("Command", value: container.arguments.joined(separator: " ")) }
                LabeledContent("Resources", value: "\(container.cpus) CPU\(container.cpus == 1 ? "" : "s"), \(container.memoryMB) MB memory")
                LabeledContent("Keep running", value: container.keepRunning ? "Yes" : "No")
                if container.intelWithRosetta { LabeledContent("Architecture", value: "Intel (amd64), with Rosetta") }
                if !container.user.isEmpty { LabeledContent("User", value: container.user) }
                if !container.workingDirectory.isEmpty { LabeledContent("Working folder", value: container.workingDirectory) }
                if container.useInit { LabeledContent("Init process", value: "Yes") }
                if container.readOnlyRoot { LabeledContent("System disk", value: "Read only") }
                if !container.environment.isEmpty {
                    LabeledContent("Environment", value: container.environment.map(\.name).joined(separator: ", "))
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Erase \(container.name)'s data?", isPresented: $confirmingErase) {
            Button("Erase Data", role: .destructive) {
                unlocked = false
                Task { await store.eraseData(container) }
            }
        } message: {
            Text("Its volumes are deleted and its folders moved to the Trash (not folders you chose for it, or ones it may only read), then it's recreated empty. Volumes can't be recovered.")
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            if running {
                Button("Stop") { Task { await store.stop(container) } }
                Button("Restart") { Task { await store.restart(container) } }
            } else {
                Button("Start") { Task { await store.start(container) } }
            }
            Button("Shell") { store.openShell(container) }
                .disabled(!running)
                .help("Open Terminal inside the container")
            Button("Logs…", action: onLogs)
            Button("Edit…", action: onEdit)
            Spacer()
            Menu("More") {
                Button("Force Stop") { Task { await store.forceStop(container) } }
                    .disabled(!running)
                Divider()
                Button("Delete…", role: .destructive, action: onDelete)
            }
            .fixedSize()
        }
        .disabled(busy)
    }
}

/// Containers › Settings: defaults for new containers, and disk space.
struct ContainerSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ContainerDefaults()
    @State private var error: String?
    @State private var choosingFolder = false
    @State private var dockerOn = false
    @State private var dockerAnswers: Bool?
    @State private var dockerWorking = false
    @State private var dockerError: String?

    var body: some View {
        let store = model.containers
        VStack(alignment: .leading, spacing: 12) {
            Text("Container Settings").font(.headline)
            Form {
                Section {
                    Stepper("CPUs: \(draft.cpus)", value: $draft.cpus, in: 1...16)
                    Picker("Memory", selection: $draft.memoryMB) {
                        ForEach([256, 512, 1024, 2048, 4096, 8192, 16_384], id: \.self) { mb in
                            Text(mb < 1024 ? "\(mb) MB" : "\(mb / 1024) GB").tag(mb)
                        }
                    }
                    Toggle("Keep running", isOn: $draft.keepRunning)
                    Picker("Keep data in", selection: $draft.dataKind) {
                        Text("Volumes").tag(ManagedContainer.Mount.Kind.volume)
                        Text("Folders on this Mac").tag(ManagedContainer.Mount.Kind.folder)
                    }
                    if draft.dataKind == .folder {
                        LabeledContent("Folders go in") {
                            HStack {
                                Text(draft.folderBase).lineLimit(1).truncationMode(.middle)
                                Button("Choose…") { choosingFolder = true }
                            }
                        }
                    }
                } header: {
                    Text("New containers")
                } footer: {
                    Text("Check Image puts the data an image declares in volumes, or in folders named after the container (\(draft.folderBase)/name/…), which you can open, copy and back up in the Finder.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Toggle("Docker-compatible API (socktainer)", isOn: Binding(get: { dockerOn }, set: { on in
                        dockerWorking = true
                        dockerError = nil
                        Task {
                            defer { dockerWorking = false }
                            do { try await store.setDockerAPI(on) } catch { dockerError = error.localizedDescription }
                            dockerOn = store.dockerAPIIsOn
                            dockerAnswers = dockerOn ? await store.dockerAPIAnswers() : nil
                        }
                    }))
                    .disabled(dockerWorking || model.homebrew.isBusy)
                    if dockerWorking { ProgressView().controlSize(.small) }
                    if dockerOn {
                        LabeledContent("Status", value: dockerAnswers == true ? "Answering" : dockerAnswers == false ? "Not answering (see ~/Library/Logs/MacServ/socktainer.log)" : "Checking…")
                        if store.dockerCommand(homebrewPrefix: model.homebrew.prefix) == nil {
                            HStack {
                                Text("The docker command isn't installed.").foregroundStyle(.secondary)
                                Spacer()
                                Button("Install docker and docker compose") {
                                    Task { try? await model.homebrew.install(["docker", "docker-compose"]) }
                                }
                                .disabled(model.homebrew.isBusy)
                            }
                        }
                        Text("In Terminal: docker context use \(DockerAPI.contextName)").font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if let dockerError { Text(dockerError).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
                } header: {
                    Text("Docker-compatible API")
                } footer: {
                    Text("Lets the docker and docker compose commands, and tools made for Docker, run containers here. It runs as you while you're logged in, and anything that can use it can do what you can with containers, including reading your files through them. When it starts, it removes container networks that no container uses.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    if let usage = store.diskUsage {
                        LabeledContent("Images", value: "\(usage.images.total), \(ByteCountFormatter.string(fromByteCount: usage.images.bytes, countStyle: .file))")
                        LabeledContent("Not used by any container", value: ByteCountFormatter.string(fromByteCount: usage.images.reclaimable, countStyle: .file))
                        LabeledContent("Containers", value: "\(usage.containers.total), \(ByteCountFormatter.string(fromByteCount: usage.containers.bytes, countStyle: .file))")
                        LabeledContent("Volumes", value: "\(usage.volumes.total), \(ByteCountFormatter.string(fromByteCount: usage.volumes.bytes, countStyle: .file))")
                    } else {
                        Text(store.systemRunning ? "Checking…" : "Start the container services to see disk space.").foregroundStyle(.secondary)
                    }
                    Button("Remove Unused Images") { Task { await store.removeUnusedImages() } }
                        .disabled(!store.systemRunning || store.operation != nil)
                } header: {
                    Text("Disk space")
                } footer: {
                    Text("Unused images are downloaded again if a container needs them later.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try store.updateDefaults(draft)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560, height: 600)
        .onAppear { draft = store.defaults; dockerOn = store.dockerAPIIsOn }
        .task { if store.dockerAPIIsOn { dockerAnswers = await store.dockerAPIAnswers() } }
        .task { await store.refreshDiskUsage() }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { draft.folderBase = url.path }
        }
    }
}
#endif
