#if SYSTEM_SERVICES
import SwiftUI

/// macOS's own sharing services, and shortcuts to its admin utilities.
struct BuiltInView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    @State private var limitGB = 0

    private var store: BuiltInStore { model.builtIn }
    private var host: String { ProcessInfo.processInfo.hostName }

    var body: some View {
        Form {
            if !model.helper.isReady {
                Section { HelperBanner(selection: .constant(nil)) }
            }
            if let error = store.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled) }
            }

            Section {
                serviceToggle(.contentCaching)
                if let cache = store.cache {
                    LabeledContent("Cached", value: "\(bytes(cache.used)) used · \(bytes(cache.free)) free")
                }
                Picker("Size limit", selection: $limitGB) {
                    Text("No limit").tag(0)
                    ForEach([25, 50, 100, 200, 500], id: \.self) { Text("\($0) GB").tag($0) }
                }
                .onChange(of: limitGB) { _, value in
                    let current = Int((store.cache?.limit ?? 0) / 1_000_000_000)
                    if value != current { Task { await store.setCacheLimit(gigabytes: value) } }
                }
                Button("Empty Cache") { Task { await store.flushCache() } }
                    .disabled(!model.helper.isReady || (store.cache?.used ?? 0) == 0)
            } header: {
                Text("Content Caching")
            } footer: {
                footer("Keeps copies of Apple software updates, apps and iCloud content that Apple devices on your network download, so each is fetched from the internet once.")
            }

            Section {
                let shares = model.fileSharing.shares.filter { model.fileSharing.timeMachine.contains($0.path) }
                let sharing = model.fileSharing.isEnabled
                LabeledContent("Backups to this Mac") {
                    HStack {
                        StatusDot(state: sharing && !shares.isEmpty ? .running : .stopped)
                        Text(!sharing ? "File Sharing is off"
                             : shares.isEmpty ? "No Time Machine shares yet"
                             : shares.map(\.name).joined(separator: ", "))
                    }
                }
                if !model.components.isEnabled(.fileSharing) {
                    Text("Turn on File Sharing in Settings › Components to let other Macs back up here.").foregroundStyle(.secondary)
                } else if !sharing || shares.isEmpty {
                    HStack {
                        Text(!sharing ? "Turn on File Sharing, then share a folder as a Time Machine backup destination."
                             : "In File Sharing, share a folder and tick Time Machine backup destination.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open File Sharing") { selection = .fileSharing }
                    }
                }
                LabeledContent("This Mac's own backups") {
                    HStack {
                        if store.backupRunning { ProgressView().controlSize(.small); Text("Backing up now") }
                        else { Text(store.backupDestinations.isEmpty ? "Not set up" : "To " + store.backupDestinations.joined(separator: ", ")) }
                    }
                }
                HStack {
                    Spacer()
                    Button("Open Time Machine Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } header: {
                Text("Time Machine")
            } footer: {
                footer("Other Macs on your network can back up to a shared folder here, ideally on a large external disk. Help › Back up Macs with Time Machine shows how. A server should be backed up too.")
            }

            Section {
                serviceToggle(.remoteLogin)
                if store.isOn(.remoteLogin) {
                    LabeledContent("Connect with", value: "ssh \(NSUserName())@\(host)  ·  sftp \(NSUserName())@\(host)")
                        .textSelection(.enabled)
                }
                LabeledContent("Who can log in", value: store.sshUsers.map { $0.isEmpty ? "Nobody yet" : $0.joined(separator: ", ") } ?? "Every account with a login shell")
            } header: {
                Text("Remote Login")
            } footer: {
                footer("SSH gives a command line on this Mac, and SFTP transfers files. Sharing-only accounts can't use them. To limit it to certain people, use System Settings › General › Sharing › Remote Login (i).")
            }

            Section {
                serviceToggle(.screenSharing)
                if store.isOn(.screenSharing) {
                    LabeledContent("Connect with", value: "vnc://\(host)").textSelection(.enabled)
                }
            } header: {
                Text("Screen Sharing")
            } footer: {
                footer("Other Macs see and control this Mac's screen with the Screen Sharing app (Finder › Go › Connect to Server › vnc://…), logging in with an account on this Mac.")
            }

            Section {
                serviceToggle(.printerSharing)
                if store.isOn(.printerSharing) {
                    ForEach(store.printers) { printer in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(printer.description)
                                Text([printer.model, printer.location, printer.status].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Share", isOn: Binding(
                                get: { printer.shared },
                                set: { shared in Task { await store.setShared(printer, shared) } }
                            ))
                            .disabled(!model.helper.isReady || store.isWorking)
                        }
                    }
                    if store.printers.isEmpty { Text("No printers are set up on this Mac.").foregroundStyle(.secondary) }
                }
                HStack {
                    Spacer()
                    Button("Open Printers & Scanners") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Print-Scanner-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } header: {
                Text("Printer Sharing")
            } footer: {
                footer(store.isOn(.printerSharing)
                       ? "Shares the printers switched on here with computers on your network."
                       : "Turn on Printer Sharing to choose which of this Mac's printers other computers can use.")
            }

            Section {
                LabeledContent("Firewall") {
                    HStack {
                        StatusDot(state: store.firewallOn == true ? .running : .stopped)
                        Text(store.firewallOn == nil ? "Checking…" : store.firewallOn! ? "On" : "Off")
                        if store.firewallStealth { Text("· stealth mode").foregroundStyle(.secondary) }
                        if store.firewallBlockAll { Text("· blocking all incoming connections").foregroundStyle(.orange) }
                    }
                }
                HStack {
                    Spacer()
                    Button("Open Firewall Settings") {
                        let firewall = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!
                        if !NSWorkspace.shared.open(firewall), let network = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                            NSWorkspace.shared.open(network)
                        }
                    }
                }
            } header: {
                Text("Firewall")
            } footer: {
                footer("macOS's firewall controls which apps may accept incoming connections. With it on, macOS asks the first time a server (such as Apache or MariaDB) listens; allow the ones you use. Blocking all incoming connections stops your services working for other computers.")
            }

            Section {
                utility("Directory Utility", symbol: "person.text.rectangle", bundleID: "com.apple.DirectoryUtility",
                        summary: "Directory servers, and the root account")
                utility("Keychain Access", symbol: "key", bundleID: "com.apple.keychainaccess",
                        summary: "Certificates and passwords stored on this Mac")
                utility("Activity Monitor", symbol: "waveform.path.ecg", bundleID: "com.apple.ActivityMonitor",
                        summary: "Every process, with CPU, memory, disk and network use")
                utility("Console", symbol: "text.alignleft", bundleID: "com.apple.Console",
                        summary: "macOS's logs and crash reports")
                utility("Disk Utility", symbol: "internaldrive", bundleID: "com.apple.DiskUtility",
                        summary: "Disks, volumes and repairs")
                utility("Terminal", symbol: "terminal", bundleID: "com.apple.Terminal",
                        summary: "A command line on this Mac")
            } header: {
                Text("Utilities")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Built-in Services")
        .task {
            await store.refresh()
            if model.components.isEnabled(.fileSharing) { await model.fileSharing.refresh() }
            limitGB = Int((store.cache?.limit ?? 0) / 1_000_000_000)
        }
    }

    private func serviceToggle(_ service: BuiltInService) -> some View {
        HStack {
            StatusDot(state: store.isOn(service) ? .running : .stopped)
            Text(service.title).font(.headline)
            Spacer()
            if store.isWorking { ProgressView().controlSize(.small) }
            Toggle(service.title, isOn: Binding(
                get: { store.isOn(service) },
                set: { on in Task { await store.set(service, on: on) } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .disabled(!model.helper.isReady || store.isWorking)
        }
    }

    private func utility(_ name: String, symbol: String, bundleID: String, summary: String) -> some View {
        HStack {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open") { BuiltInStore.open(bundleID) }
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
#endif
