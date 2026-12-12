#if SYSTEM_SERVICES
import SwiftUI

/// Server Admin's File Sharing: the SMB server, its shares, and who can use them.
struct FileSharingView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ShareSpec?
    @State private var serverDraft = SMBServerSettings()
    @State private var removing: ShareInfo?
    @State private var choosingFolder = false

    private var store: FileSharingStore { model.fileSharing }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "folder.badge.person.crop").font(.largeTitle).frame(width: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("File Sharing").font(.title2.bold())
                        HStack(spacing: 6) {
                            StatusDot(state: store.isEnabled ? .running : .stopped)
                            Text(store.isEnabled ? "On: other computers can connect with SMB" : "Off").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.isWorking { ProgressView().controlSize(.small) }
                    Toggle("File Sharing", isOn: Binding(
                        get: { store.isEnabled },
                        set: { on in Task { await store.setEnabled(on) } }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!model.helper.isReady || store.isWorking)
                }
                if !model.helper.isReady {
                    Text("MacServ needs its helper to change File Sharing.").foregroundStyle(.secondary)
                }
                if let error = store.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
                }
            } footer: {
                Text("Uses macOS's own SMB server, as macOS Server did. Macs connect with Finder › Go › Connect to Server (smb://\(ProcessInfo.processInfo.hostName)); Windows computers with \\\\\(store.server.netBIOSName.isEmpty ? "this-mac" : store.server.netBIOSName).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if store.shares.isEmpty {
                    Text("Nothing is shared yet.").foregroundStyle(.secondary)
                }
                ForEach(store.shares) { share in
                    ShareRow(share: share, access: store.access[share.path] ?? [], timeMachine: store.timeMachine.contains(share.path),
                             onEdit: { editing = spec(for: share) },
                             onRemove: { removing = share })
                }
                Button("Add Share…") { choosingFolder = true }
                    .disabled(!model.helper.isReady)
            } header: {
                Text("Shares")
            } footer: {
                Text("A share makes a folder available over the network. Access to its files also follows the folder's own permissions; MacServ adds or removes read-only and read & write access for the users and groups you choose.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                TextField("Computer name for Windows", text: $serverDraft.netBIOSName, prompt: Text("MACSERVER"))
                TextField("Workgroup", text: $serverDraft.workgroup, prompt: Text("WORKGROUP"))
                TextField("Description", text: $serverDraft.serverDescription)
                HStack {
                    Spacer()
                    Button("Revert") { serverDraft = store.server }
                        .disabled(serverDraft == store.server)
                    Button("Save") { Task { _ = await store.saveServer(serverDraft) } }
                        .disabled(serverDraft == store.server || store.isWorking || !model.helper.isReady)
                }
            } header: {
                Text("Server")
            } footer: {
                Text("The computer name (up to 15 characters) and workgroup are what Windows computers see when browsing the network.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("File Sharing")
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                var spec = ShareSpec()
                spec.path = url.path
                spec.name = url.lastPathComponent
                editing = spec
            }
        }
        .sheet(item: Binding(get: { editing.map(EditingShare.init) }, set: { editing = $0?.spec })) { item in
            ShareEditor(spec: item.spec, access: store.access[item.spec.path] ?? [])
        }
        .confirmationDialog("Stop sharing \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { share in
            Button("Stop Sharing", role: .destructive) { Task { await store.remove(share) } }
        } message: { share in
            Text("The folder and its files stay on this Mac (\(share.path)); it's just no longer available over the network.")
        }
        .task {
            await store.refresh()
            serverDraft = store.server
        }
    }

    private func spec(for share: ShareInfo) -> ShareSpec {
        ShareSpec(originalName: share.name, name: share.name, path: share.path, readOnly: share.readOnly,
                  guestAccess: share.guestAccess, encrypted: share.encrypted, timeMachine: store.timeMachine.contains(share.path))
    }
}

/// Wraps a ShareSpec for `.sheet(item:)`.
private struct EditingShare: Identifiable {
    let spec: ShareSpec
    var id: String { (spec.originalName ?? "new") + spec.path }
}

private struct ShareRow: View {
    let share: ShareInfo
    let access: [ShareAccess]
    let timeMachine: Bool
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: timeMachine ? "clock.arrow.circlepath" : "folder")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(share.name).font(.headline)
                Text(share.path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text(details).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Edit…", action: onEdit)
            Button(role: .destructive, action: onRemove) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Stop sharing this folder")
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        var parts: [String] = []
        parts.append(share.readOnly ? "Read only" : "Read & write")
        if share.guestAccess { parts.append("Guests allowed") }
        if share.encrypted { parts.append("Encrypted") }
        if timeMachine { parts.append("Time Machine") }
        if !access.isEmpty {
            parts.append(access.map { "\($0.name) (\($0.level == .readWrite ? "write" : "read"))" }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

private struct ShareEditor: View {
    @State var spec: ShareSpec
    @State var access: [ShareAccess]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var isSaving = false
    @State private var choosingFolder = false

    private var store: FileSharingStore { model.fileSharing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(spec.originalName == nil ? "New Share" : "Share").font(.headline)
            Form {
                Section {
                    TextField("Name", text: $spec.name)
                    LabeledContent("Folder") {
                        HStack {
                            Text(spec.path).lineLimit(1).truncationMode(.middle)
                            Button("Choose…") { choosingFolder = true }
                        }
                    }
                    Toggle("Read only for everyone", isOn: $spec.readOnly)
                    Toggle("Allow guests (no password)", isOn: $spec.guestAccess)
                    Toggle("Require encryption (SMB 3)", isOn: $spec.encrypted)
                    Toggle("Time Machine backup destination", isOn: $spec.timeMachine)
                } footer: {
                    Text("Guests can open the share without logging in, with the access the folder gives everyone. Encryption protects files on the network; very old computers can't connect to encrypted shares. Time Machine lets Macs on the network back up here.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    if access.isEmpty {
                        Text("No one has been given access by MacServ. The folder's owner can still use it.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach($access) { $entry in
                        HStack {
                            Image(systemName: entry.kind == .user ? "person" : "person.2")
                                .foregroundStyle(.secondary)
                            Text(entry.name)
                            Spacer()
                            Picker("Access", selection: $entry.level) {
                                Text("Read only").tag(ShareAccess.Level.readOnly)
                                Text("Read & write").tag(ShareAccess.Level.readWrite)
                            }
                            .labelsHidden()
                            .fixedSize()
                            Button { access.removeAll { $0.id == entry.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help("Remove their access")
                        }
                    }
                    Menu("Add User or Group") {
                        Section("Users") {
                            ForEach(store.users.filter { name in !access.contains { $0.kind == .user && $0.name == name } }, id: \.self) { name in
                                Button(name) { access.append(ShareAccess(kind: .user, name: name, level: .readWrite)) }
                            }
                        }
                        Section("Groups") {
                            ForEach(store.groups.filter { name in !access.contains { $0.kind == .group && $0.name == name } }, id: \.self) { name in
                                Button(name) { access.append(ShareAccess(kind: .group, name: name, level: .readOnly)) }
                            }
                        }
                    }
                    .fixedSize()
                } header: {
                    Text("Access")
                } footer: {
                    Text("Applies to the folder and everything in it, including files added later. People log in with their account name and password; make sharing-only accounts, and let accounts use File Sharing, in Users & Groups.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving || spec.name.isEmpty || spec.path.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 620)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { spec.path = url.path }
        }
    }

    private func save() async {
        error = nil
        spec.name = spec.name.trimmingCharacters(in: .whitespaces)
        do {
            try spec.validate()
            for entry in access { try entry.validate() }
        } catch {
            self.error = error.localizedDescription
            return
        }
        isSaving = true
        defer { isSaving = false }
        if await store.save(spec, access: access) {
            dismiss()
        } else {
            error = store.lastError
        }
    }
}
#endif
