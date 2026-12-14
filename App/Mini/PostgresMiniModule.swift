#if !SYSTEM_SERVICES
import AppKit
import Darwin
import SwiftUI

/// PostgreSQL, for the sandboxed edition: the server inside the app runs as a child of it, on this Mac,
/// with its data in the app's own folder. One administrator ("postgres") with a password; apps connect over TCP.
@MainActor @Observable
final class PostgresMiniModule: ServiceModule {
    let id = "postgresql"
    let displayName = "PostgreSQL"
    let symbolName = "cylinder.split.1x2.fill"
    let summary = "PostgreSQL database server, built into this app, for apps that need one. Only this Mac can connect unless you allow other computers. Every connection needs the password."

    static let label = "com.macserv.mini.postgresql"
    private static let settingsName = "postgresql"

    private(set) var settings: PostgreSQLSettings
    private(set) var password: String?

    init() {
        settings = SettingsFile.load(PostgreSQLSettings.self, name: Self.settingsName) ?? PostgreSQLSettings()
        password = try? String(contentsOf: Self.passwordFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static var home: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/postgres") }
    nonisolated static var serverPath: String { home.appendingPathComponent("bin/postgres").path }
    nonisolated static var initdbPath: String { home.appendingPathComponent("bin/initdb").path }
    static var isBundled: Bool { FileManager.default.isExecutableFile(atPath: serverPath) }

    nonisolated static var directory: URL { SettingsFile.directory.appendingPathComponent("postgresql") }
    nonisolated static var dataDirectory: String { directory.appendingPathComponent("data").path }
    static var config: String { directory.appendingPathComponent("postgresql.conf").path }
    static var hba: String { directory.appendingPathComponent("pg_hba.conf").path }
    private static var passwordFile: URL { directory.appendingPathComponent("password") }

    func update(_ newSettings: PostgreSQLSettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    /// The administrator's password, made once. Changing it later is done in SQL (ALTER USER), so it isn't remade here.
    private func makePassword() throws {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw MacServError("Couldn't make a password.") }
        let made = String(bytes.map { letters[Int($0) % letters.count] })
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: Self.passwordFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data(made.utf8).write(to: Self.passwordFile)
        password = made
    }

    private var isInitialized: Bool { FileManager.default.fileExists(atPath: Self.dataDirectory + "/PG_VERSION") }

    // MARK: ServiceModule

    var formulae: [String] { [] }

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: Self.label, programArguments: [Self.serverPath, "-c", "config_file=\(Self.config)"],
                    workingDirectory: Self.directory.path,
                    // Without a locale, macOS's libraries start a thread during start-up and PostgreSQL stops.
                    environment: ["LC_ALL": "C"])]
    }

    @discardableResult
    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        do { return try await apply(in: context) } catch {
            // The Logs tab keeps the reason, too.
            let log = UserServiceHost.logPath(for: Self.label)
            try? FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: log) { try? Data((error.localizedDescription + "\n").utf8).write(to: URL(fileURLWithPath: log)) }
            throw error
        }
    }

    private func apply(in context: ServiceContext) async throws -> Bool {
        try settings.validate()
        guard Self.isBundled else { throw MacServError("This copy of MacServ Mini was built without PostgreSQL.") }
        if password == nil { try makePassword() }
        guard let password else { throw MacServError("Couldn't make PostgreSQL's password.") }
        try await context.host.createDirectory(Self.directory.path, mode: 0o700, owner: nil, group: nil)
        if !isInitialized { try await initialize(password: password) }
        let files: [(String, String)] = [(Self.config, Self.configText(settings)), (Self.hba, Self.hbaText(settings))]
        var changed = false
        for (path, text) in files where FileManager.default.contents(atPath: path) != Data(text.utf8) {
            try await context.host.writeFile(path, contents: Data(text.utf8), mode: 0o600)
            changed = true
        }
        return changed
    }

    /// Makes the data folder, with the administrator "postgres" and its password (given in a file, never on a command line).
    private func initialize(password: String) async throws {
        let pwfile = Self.directory.appendingPathComponent("initial-password")
        // Made private from the start (a plain write follows the process's umask, which may let others read it).
        FileManager.default.createFile(atPath: pwfile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data((password + "\n").utf8).write(to: pwfile)
        defer { try? FileManager.default.removeItem(at: pwfile) }
        let result = try await ProcessRunner.run(Self.initdbPath,
            ["-D", Self.dataDirectory, "-U", "postgres", "--pwfile=\(pwfile.path)", "--auth-host=scram-sha-256", "--auth-local=reject",
             "-E", "UTF8", "--locale=C.UTF-8"],
            environment: ["LC_ALL": "C", "PATH": "/usr/bin:/bin"], timeout: .seconds(120))
        guard result.exitCode == 0 else {
            // Kept in the Logs tab too, for the full text.
            let log = UserServiceHost.logPath(for: Self.label)
            try? FileManager.default.createDirectory(atPath: (log as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? Data((result.stderr + result.stdout).utf8).write(to: URL(fileURLWithPath: log))
            try? FileManager.default.removeItem(atPath: Self.dataDirectory)
            throw MacServError("PostgreSQL couldn't set up its data folder:\n\((result.stderr + result.stdout).trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))")
        }
    }

    nonisolated static func configText(_ settings: PostgreSQLSettings) -> String {
        """
        # Generated by MacServ Mini. Don't edit this file: it's rewritten whenever settings change.
        data_directory = \(PostgresConfigQuote.quoted(dataDirectory))
        hba_file = \(PostgresConfigQuote.quoted(directory.appendingPathComponent("pg_hba.conf").path))
        listen_addresses = '\(settings.allowNetwork ? "*" : "localhost")'
        port = \(settings.port)
        unix_socket_directories = ''
        max_connections = \(settings.maxConnections)
        shared_buffers = \(settings.sharedBuffersMB)MB
        password_encryption = scram-sha-256
        # The sandbox allows neither System V nor POSIX shared memory names, so memory is mapped from files.
        shared_memory_type = mmap
        dynamic_shared_memory_type = mmap
        log_destination = 'stderr'
        logging_collector = off
        log_line_prefix = '%m [%p] %q%u@%d '

        """
    }

    nonisolated static func hbaText(_ settings: PostgreSQLSettings) -> String {
        var lines = ["# Generated by MacServ Mini. Don't edit this file: it's rewritten whenever settings change.",
                     "host    all       all   127.0.0.1/32  scram-sha-256",
                     "host    all       all   ::1/128       scram-sha-256"]
        if settings.allowNetwork {
            lines += ["host    all       all   0.0.0.0/0     scram-sha-256", "host    all       all   ::/0          scram-sha-256"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Asks PostgreSQL for an encrypted connection (SSLRequest) and waits for its one-letter answer: proof it speaks the protocol.
    nonisolated static func answers(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return false }
        let request: [UInt8] = [0, 0, 0, 8, 0x04, 0xD2, 0x16, 0x2F]
        guard send(fd, request, request.count, 0) == request.count else { return false }
        var reply: UInt8 = 0
        return recv(fd, &reply, 1, 0) == 1 && (reply == UInt8(ascii: "N") || reply == UInt8(ascii: "S"))
    }

    func healthCheck(in context: ServiceContext) async throws {
        let port = settings.port
        for _ in 0..<20 {
            if await Task.detached(operation: { Self.answers(port: port) }).value { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("PostgreSQL is running but isn't answering.")
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        guard !isRunning, SystemChecks.isPortInUse(settings.port) else { return [] }
        return [ServiceConflict(id: "port-\(settings.port)",
                                message: "Port \(settings.port) is already in use, probably by another PostgreSQL. Stop it, or change the port in Settings.")]
    }

    func logFiles(in context: ServiceContext) -> [String] { [UserServiceHost.logPath(for: Self.label)] }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(PostgresMiniView(module: self, controller: controller))
    }
}

struct PostgresMiniView: View {
    let module: PostgresMiniModule
    let controller: ServiceController

    @State private var draft = PostgreSQLSettings()
    @State private var error: String?
    @State private var savedMessage: String?
    @State private var isSaving = false
    @State private var showPassword = false

    private var hasChanges: Bool { draft != module.settings }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Address", value: "127.0.0.1")
                    LabeledContent("Port", value: "\(module.settings.port)")
                    LabeledContent("User", value: "postgres")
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
                                Text("Made when PostgreSQL first starts").foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Connecting")
                } footer: {
                    Text("Apps connect with a URL like postgresql://postgres:PASSWORD@127.0.0.1:\(module.settings.port)/postgres. Make a database for each app with a client such as psql, TablePlus or Postico, then sign in as postgres.")
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Section {
                    Toggle("Allow other computers on the network to connect", isOn: $draft.allowNetwork)
                    TextField("Port", value: $draft.port, format: .number.grouping(.never))
                } header: {
                    Text("Network")
                } footer: {
                    Text("Apps on this Mac always can. Other computers need the password too.").foregroundStyle(.secondary)
                }
                Section("Performance") {
                    TextField("Maximum connections", value: $draft.maxConnections, format: .number.grouping(.never))
                    LabeledContent("Shared buffers") {
                        HStack(spacing: 6) {
                            TextField("Shared buffers", value: $draft.sharedBuffersMB, format: .number.grouping(.never))
                                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                            Text("MB").foregroundStyle(.secondary)
                        }
                    }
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
                Button("Revert") { draft = module.settings; error = nil }.disabled(!hasChanges || isSaving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent).disabled(!hasChanges || isSaving)
            }
            .padding(12)
        }
        .onAppear { draft = module.settings }
        .onChange(of: draft) { savedMessage = nil }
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
            savedMessage = wasRunning ? "Saved. PostgreSQL has restarted with the new settings." : "Saved."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }
}
#endif
