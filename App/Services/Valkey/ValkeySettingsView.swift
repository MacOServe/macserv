#if SYSTEM_SERVICES
import SwiftUI

struct ValkeySettingsView: View {
    let module: ValkeyModule
    let controller: ServiceController

    @State private var draft = ValkeySettings()
    @State private var error: String?
    @State private var savedMessage: String?
    @State private var isSaving = false
    @State private var showPassword = false
    @State private var confirmingNewPassword = false
    @State private var status: ValkeyStatus?

    private var hasChanges: Bool { draft != module.settings }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Address", value: "127.0.0.1")
                    LabeledContent("Port", value: "\(module.settings.port)")
                    LabeledContent("Password") {
                        HStack {
                            if let password = module.password {
                                Text(showPassword ? password : String(repeating: "•", count: 16))
                                    .font(.body.monospaced()).textSelection(.enabled)
                                Button(showPassword ? "Hide" : "Show") { showPassword.toggle() }
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(password, forType: .string)
                                }
                            } else {
                                Text("Made when Valkey first starts").foregroundStyle(.secondary)
                            }
                        }
                    }
                    if module.settings.allowOtherConnections {
                        LabeledContent("From a container", value: PostgreSQLConfigRenderer.containerGateway)
                    }
                } header: {
                    Text("Connecting")
                } footer: {
                    Text("Apps connect with this password (often as a URL: redis://:PASSWORD@127.0.0.1:\(module.settings.port)). It's kept in your keychain. In Terminal: REDISCLI_AUTH=… valkey-cli -p \(module.settings.port)")
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }

                if let status {
                    Section("Now") {
                        LabeledContent("Version", value: status.version)
                        LabeledContent("Connected apps", value: "\(status.clients)")
                        LabeledContent("Keys", value: "\(status.keys)")
                        LabeledContent("Memory used", value: status.memory)
                    }
                }

                Section {
                    Toggle("Allow containers and other computers to connect", isOn: $draft.allowOtherConnections)
                    TextField("Port", value: $draft.port, format: .number.grouping(.never))
                } header: {
                    Text("Network")
                } footer: {
                    Text("Apps on this Mac always can. Containers connect to \(PostgreSQLConfigRenderer.containerGateway), this Mac's address on the container network. Valkey can't tell containers from other computers, so this lets both connect with the password.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("Maximum memory") {
                        HStack(spacing: 6) {
                            TextField("Maximum memory", value: $draft.maxMemoryMB, format: .number.grouping(.never))
                                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                            Text("MB").foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Save to disk", isOn: $draft.saveToDisk)
                } header: {
                    Text("Memory")
                } footer: {
                    Text("When it's full, Valkey drops the least recently used keys, as a cache should. Saving to disk keeps the data through restarts (a snapshot every few minutes while things change).")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Make a New Password…") { confirmingNewPassword = true }
                        .disabled(isSaving)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled).lineLimit(6)
                } else if let savedMessage {
                    Label(savedMessage, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Revert") { draft = module.settings; error = nil }
                    .disabled(!hasChanges || isSaving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasChanges || isSaving)
            }
            .padding(12)
        }
        .onAppear { draft = module.settings }
        .onChange(of: draft) { savedMessage = nil }
        .task(id: controller.isRunning) {
            status = controller.isRunning ? await module.status(in: controller.context) : nil
        }
        .confirmationDialog("Make a new password for Valkey?", isPresented: $confirmingNewPassword) {
            Button("New Password", role: .destructive) { Task { await newPassword() } }
        } message: {
            Text("Valkey restarts with it, and apps using the old password can't connect until you give them the new one.")
        }
    }

    private func save() async {
        error = nil
        savedMessage = nil
        do { try draft.validate() } catch { self.error = error.localizedDescription; return }
        isSaving = true
        defer { isSaving = false }
        let previous = module.settings
        let wasRunning = controller.isRunning
        do { try module.update(draft) } catch { self.error = "Couldn't save settings: \(error.localizedDescription)"; return }
        if await controller.applySettings() {
            savedMessage = wasRunning ? "Saved. Valkey has restarted with the new settings." : "Saved."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }

    private func newPassword() async {
        error = nil
        isSaving = true
        defer { isSaving = false }
        let old = module.password
        do { try module.newPassword() } catch { self.error = error.localizedDescription; return }
        if await controller.applySettings() {
            savedMessage = "Valkey has a new password."
            showPassword = true
        } else {
            if let old { try? Keychain.setPassword(old, for: ValkeyModule.keychainAccount) }
            error = controller.lastError ?? "The new password couldn't be applied."
        }
    }
}
#endif
