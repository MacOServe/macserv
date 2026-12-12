#if SYSTEM_SERVICES
import SwiftUI

/// Valkey, installed from Homebrew. It runs as its own hidden account, with a password MacServ
/// makes and keeps in your keychain; apps connect with that password.
@MainActor @Observable
final class ValkeyModule: ServiceModule {
    let id = "valkey"
    let displayName = "Caching"
    let symbolName = "memorychip"
    let summary = """
        Caching, run by Valkey (the open-source continuation of Redis) from Homebrew: a fast in-memory \
        store that apps use for caching, sessions and queues. Every connection needs its password.
        """

    private static let settingsName = "valkey"
    static let keychainAccount = "valkey"
    let label = MSConstants.managedLabelPrefix + "valkey"
    /// Its hidden account (a fixed ID, so it's the same account every time).
    static let accountName = SiteAccounts.name(for: UUID(uuidString: "7A1C0E5D-5E2F-4B8A-9C61-3D0F2A7B9E14")!)

    private(set) var settings: ValkeySettings

    init() {
        settings = SettingsFile.load(ValkeySettings.self, name: Self.settingsName) ?? ValkeySettings()
    }

    func update(_ newSettings: ValkeySettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    let formulae = ["valkey"]

    var password: String? { Keychain.password(for: Self.keychainAccount) }

    func tool(_ name: String, in context: ServiceContext) throws -> String {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return "\(prefix)/opt/valkey/bin/\(name)"
    }

    /// Makes a new password. Apps using the old one must be given the new one.
    func newPassword() throws {
        try Keychain.setPassword(MariaDBSQL.generatePassword(length: 32), for: Self.keychainAccount)
    }

    // MARK: - ServiceModule

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: label, programArguments: [try tool("valkey-server", in: context), ValkeyPaths.config],
                    userName: Self.accountName, groupName: Self.accountName, workingDirectory: ValkeyPaths.dataDirectory)]
    }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        let server = try tool("valkey-server", in: context)
        guard FileManager.default.isExecutableFile(atPath: server) else { throw MacServError("Valkey isn't installed. Click Install.") }
        if password == nil { try newPassword() }
        guard let password else { throw MacServError("Couldn't read Valkey's password from your keychain.") }
        try ValkeySettings.validate(password: password)

        let helper = context.helper
        if getpwnam(Self.accountName) == nil {
            try await helper.createSiteAccount(Self.accountName)
            context.activity.add(displayName, "Made the hidden account \(Self.accountName) for Valkey to run as.")
        }
        try await helper.createDirectory(ValkeyPaths.directory)
        try await helper.createDirectory(ValkeyPaths.dataDirectory, mode: 0o700, owner: Self.accountName, group: Self.accountName)

        let files = [
            ConfigFile(path: ValkeyPaths.config, contents: Data(ValkeyConfigRenderer.render(settings, password: password).utf8),
                       permissions: 0o640, group: Self.accountName),
        ]
        return try await ConfigTransaction.apply(files, store: HelperConfigStore(helper: helper)) {
            try await Self.check(settings, password: password, server: server)
        }
    }

    /// Starts a copy of the configuration with networking off in an empty folder: a bad setting
    /// stops Valkey straight away with "FATAL CONFIG FILE ERROR"; a good one keeps running.
    nonisolated static func check(_ settings: ValkeySettings, password: String, server: String) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-valkey-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let config = scratch + "/valkey.conf"
        try Data(ValkeyConfigRenderer.render(settings, password: password, dataDirectory: scratch).utf8).write(to: URL(fileURLWithPath: config))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: server)
        process.arguments = [config, "--port", "0", "--unixsocket", scratch + "/v.sock", "--save", ""]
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
            if let reply = try? await command(["PING"], in: context), reply.contains("PONG") { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("Valkey is running but isn't answering.")
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        for formula in ["valkey", "redis"] where await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.\(formula)") {
            conflicts.append(ServiceConflict(
                id: "brew-services-\(formula)",
                message: "Homebrew's own \(formula) service is running (started with “brew services”). MacServ runs Valkey itself.",
                fixTitle: "Stop Homebrew's \(formula) Service",
                fix: { try await context.homebrew.stopService(formula) }
            ))
        }
        if !isRunning, SystemChecks.isPortInUse(settings.port) {
            conflicts.append(ServiceConflict(
                id: "port-\(settings.port)",
                message: "Port \(settings.port) is already in use, probably by Redis or another Valkey. Stop it, or change Valkey's port in Settings."
            ))
        }
        return conflicts
    }

    func logFiles(in context: ServiceContext) -> [String] { [DaemonSpec.logPath(for: label)] }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(ValkeySettingsView(module: self, controller: controller))
    }

    // MARK: - Status

    /// Runs valkey-cli, with the password in its environment (never on the command line).
    func command(_ arguments: [String], in context: ServiceContext) async throws -> String {
        guard let password else { throw MacServError("Valkey's password isn't in your keychain.") }
        let environment = ProcessInfo.processInfo.environment.merging(["REDISCLI_AUTH": password, "VALKEYCLI_AUTH": password]) { $1 }
        let result = try await ProcessRunner.run(try tool("valkey-cli", in: context), ["-h", "127.0.0.1", "-p", "\(settings.port)"] + arguments,
                                                 environment: environment, timeout: .seconds(10))
        guard result.exitCode == 0, !result.stdout.hasPrefix("ERR"), !result.stdout.hasPrefix("NOAUTH") else {
            throw MacServError((result.stdout + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.stdout
    }

    func status(in context: ServiceContext) async -> ValkeyStatus? {
        guard let info = try? await command(["INFO"], in: context) else { return nil }
        return ValkeyStatus.parse(info)
    }
}
#endif
