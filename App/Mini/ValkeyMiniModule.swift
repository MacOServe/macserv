#if !SYSTEM_SERVICES
import AppKit
import Darwin
import SwiftUI

/// Valkey (an in-memory store for caching, sessions and queues), for the sandboxed edition: the
/// server inside the app runs as a child of it, on this Mac, and every connection needs a password.
@MainActor @Observable
final class ValkeyMiniModule: ServiceModule {
    let id = "valkey"
    let displayName = "Caching"
    let symbolName = "memorychip"
    let summary = "Caching, run by Valkey (the open-source continuation of Redis): a fast in-memory store that apps use for caching, sessions and queues. Every connection needs its password."

    static let label = "com.macserv.mini.valkey"
    private static let settingsName = "valkey"

    private(set) var settings: ValkeySettings
    private(set) var password: String?

    init() {
        settings = SettingsFile.load(ValkeySettings.self, name: Self.settingsName) ?? ValkeySettings()
        password = try? String(contentsOf: Self.passwordFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The server is only there when the app was built with it (Mini/fetch-valkey.sh).
    nonisolated static var serverPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/valkey-server").path }
    static var isBundled: Bool { FileManager.default.isExecutableFile(atPath: serverPath) }

    nonisolated static var directory: URL { SettingsFile.directory.appendingPathComponent("valkey") }
    nonisolated static var dataDirectory: String { directory.appendingPathComponent("data").path }
    static var config: String { directory.appendingPathComponent("valkey.conf").path }
    private static var passwordFile: URL { directory.appendingPathComponent("password") }

    func update(_ newSettings: ValkeySettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    /// Makes a new password (kept in the app's own folder, readable only by you). Apps using the old one need the new one.
    func newPassword() throws {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw MacServError("Couldn't make a password.") }
        let made = String(bytes.map { letters[Int($0) % letters.count] })
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(made.utf8).write(to: Self.passwordFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.passwordFile.path)
        password = made
    }

    // MARK: ServiceModule

    var formulae: [String] { [] }

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: Self.label, programArguments: [Self.serverPath, Self.config], workingDirectory: Self.dataDirectory)]
    }

    @discardableResult
    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        try settings.validate()
        guard Self.isBundled else { throw MacServError("This copy of MacServ Mini was built without Valkey.") }
        if password == nil { try newPassword() }
        guard let password else { throw MacServError("Couldn't make Valkey's password.") }
        try ValkeySettings.validate(password: password)
        try await context.host.createDirectory(Self.dataDirectory, mode: 0o700, owner: nil, group: nil)
        let text = ValkeyConfigRenderer.render(settings, password: password, dataDirectory: Self.dataDirectory)
        let existing = FileManager.default.contents(atPath: Self.config)
        guard existing != Data(text.utf8) else { return false }
        try await Self.check(text)
        try await context.host.writeFile(Self.config, contents: Data(text.utf8), mode: 0o600)
        return true
    }

    /// Starts a copy of the configuration with networking off in an empty folder: a bad setting stops Valkey straight away.
    nonisolated private static func check(_ config: String) async throws {
        let scratch = NSTemporaryDirectory() + "macserv-valkey-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let file = scratch + "/valkey.conf"
        try Data(config.replacingOccurrences(of: ValkeyMiniModule.dataDirectory, with: scratch).utf8).write(to: URL(fileURLWithPath: file))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: serverPath)
        process.arguments = [file, "--port", "0", "--unixsocket", scratch + "/v.sock", "--save", ""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        for _ in 0..<15 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        let failed = !process.isRunning && process.terminationStatus != 0
        await ProcessRunner.stop(process)
        if failed {
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.contains("requirepass") }.suffix(6).joined(separator: "\n")
            throw MacServError("Valkey rejected the configuration:\n\(lines)")
        }
    }

    func healthCheck(in context: ServiceContext) async throws {
        for _ in 0..<10 {
            if (try? await command(["PING"])) == "PONG" { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("Valkey is running but isn't answering.")
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        guard !isRunning, SystemChecks.isPortInUse(settings.port) else { return [] }
        return [ServiceConflict(id: "port-\(settings.port)",
                                message: "Port \(settings.port) is already in use, probably by Redis or another Valkey. Stop it, or change Valkey's port in Settings.")]
    }

    func logFiles(in context: ServiceContext) -> [String] { [UserServiceHost.logPath(for: Self.label)] }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(ValkeyMiniView(module: self, controller: controller))
    }

    // MARK: Talking to it

    /// Sends one command (after signing in) and returns its reply as text. Plain sockets, so no tool is needed inside the app.
    func command(_ arguments: [String]) async throws -> String {
        guard let password else { throw MacServError("Valkey has no password yet.") }
        let port = settings.port
        return try await Task.detached { try ValkeyClient.run(arguments, port: port, password: password) }.value
    }

    func status() async -> ValkeyStatus? {
        guard let info = try? await command(["INFO"]) else { return nil }
        return ValkeyStatus.parse(info)
    }
}

struct ValkeyMiniView: View {
    let module: ValkeyMiniModule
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
                                Text(showPassword ? password : String(repeating: "•", count: 16)).font(.body.monospaced()).textSelection(.enabled)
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
                } header: {
                    Text("Connecting")
                } footer: {
                    Text("Apps connect with this password, often as a URL: redis://:PASSWORD@127.0.0.1:\(module.settings.port)")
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
                    Toggle("Allow other computers on the network to connect", isOn: $draft.allowOtherConnections)
                    TextField("Port", value: $draft.port, format: .number.grouping(.never))
                } header: {
                    Text("Network")
                } footer: {
                    Text("Apps on this Mac always can. Other computers need the password too.").foregroundStyle(.secondary)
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
                    Text("When it's full, Valkey drops the least recently used keys, as a cache should. Saving to disk keeps the data through restarts.")
                        .foregroundStyle(.secondary)
                }
                Section { Button("Make a New Password…") { confirmingNewPassword = true }.disabled(isSaving) }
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
                Button("Revert") { draft = module.settings; error = nil }.disabled(!hasChanges || isSaving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent).disabled(!hasChanges || isSaving)
            }
            .padding(12)
        }
        .onAppear { draft = module.settings }
        .onChange(of: draft) { savedMessage = nil }
        .task(id: controller.isRunning) { status = controller.isRunning ? await module.status() : nil }
        .confirmationDialog("Make a new password for Valkey?", isPresented: $confirmingNewPassword) {
            Button("New Password", role: .destructive) { Task { await newPassword() } }
        } message: {
            Text("Valkey restarts with it, and apps using the old password can't connect until you give them the new one.")
        }
    }

    private func save() async {
        error = nil; savedMessage = nil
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
        do { try module.newPassword() } catch { self.error = error.localizedDescription; return }
        if await controller.applySettings() { savedMessage = "Valkey has a new password."; showPassword = true }
        else { error = controller.lastError ?? "The new password couldn't be applied." }
    }
}
#endif
