#if SYSTEM_SERVICES
import Foundation
import Observation
import ServiceManagement
import Synchronization

/// Registers the privileged helper with launchd and talks to it over XPC.
@MainActor @Observable
final class HelperClient {
    enum Registration: Equatable {
        case unknown, notRegistered, requiresApproval, enabled, notFound
    }

    private(set) var registration: Registration = .unknown
    private(set) var reportedProtocolVersion: Int?
    private(set) var lastError: String?

    private let activity: ActivityLog
    @ObservationIgnored private let service = SMAppService.daemon(plistName: MSConstants.helperPlistName)
    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var holdOffUntil: Date?
    /// While an outdated helper is being replaced: when MacServ will try the new one.
    private(set) var replacementDeadline: Date?
    /// Helpers from this protocol version on can be asked to quit.
    private static let firstQuittableVersion = 7

    init(activity: ActivityLog) {
        self.activity = activity
    }

    var isReady: Bool {
        registration == .enabled && reportedProtocolVersion == MSConstants.helperProtocolVersion
    }

    var isOutdated: Bool {
        registration == .enabled && reportedProtocolVersion.map { $0 != MSConstants.helperProtocolVersion } == true
    }

    /// macOS says the helper is enabled, but it doesn't answer. Happens when a rebuilt, unsigned
    /// development copy of the helper replaces the approved one: macOS withdraws the approval and
    /// launchd can no longer start it. `repair()` re-registers it.
    private(set) var isUnresponsive = false

    @ObservationIgnored private var isRefreshing = false

    /// Nil for an ad-hoc signed development build.
    let teamIdentifier = CodeSigning.teamIdentifierOfCurrentProcess()

    // MARK: - Registration

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        registration = switch service.status {
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .enabled: .enabled
        case .notFound: .notFound
        @unknown default: .unknown
        }
        guard registration == .enabled else {
            reportedProtocolVersion = nil
            isUnresponsive = false
            return
        }
        // An older helper is still running: stay disconnected long enough for it to exit (it quits
        // after 30 idle seconds), so launchd starts the new one from this app bundle next time.
        if let holdOffUntil, Date() < holdOffUntil { return }
        do {
            let version = try await protocolVersion()
            reportedProtocolVersion = version
            lastError = nil
            isUnresponsive = false
            if version == MSConstants.helperProtocolVersion {
                replacementDeadline = nil
            } else {
                // Newer helpers quit when asked; older ones exit after 30 idle seconds.
                let canQuit = version >= Self.firstQuittableVersion
                if canQuit { try? await quitHelper() }
                connection?.invalidate()
                connection = nil
                let wait: TimeInterval = canQuit ? 2 : 35
                holdOffUntil = Date().addingTimeInterval(wait)
                replacementDeadline = holdOffUntil
                activity.add("Helper", canQuit
                    ? "Replacing the older helper (version \(version))…"
                    : "An older helper (version \(version)) is running; waiting about \(Int(wait)) seconds for it to quit so the new one can start.")
            }
        } catch {
            reportedProtocolVersion = nil
            isUnresponsive = true
            lastError = error.localizedDescription
            // Drop the connection so the next check starts afresh.
            connection?.invalidate()
            connection = nil
        }
    }

    /// Unregisters and re-registers the helper, so macOS picks up the current copy.
    /// macOS may ask for approval again in System Settings.
    func repair() async {
        activity.add("Helper", "Repairing the helper…")
        connection?.invalidate()
        connection = nil
        try? await service.unregister()
        try? await Task.sleep(for: .seconds(1))
        holdOffUntil = nil
        await register()
    }

    func register() async {
        do {
            try service.register()
            activity.add("Helper", "Registered the privileged helper.")
        } catch {
            // Registration "fails" with a needs-approval error until the user allows it in System Settings.
            lastError = error.localizedDescription
            activity.add("Helper", "Helper registration: \(error.localizedDescription)", isError: true)
        }
        await refresh()
    }

    func unregister() async {
        do {
            try await service.unregister()
            activity.add("Helper", "Unregistered the privileged helper.")
        } catch {
            lastError = error.localizedDescription
            activity.add("Helper", "Couldn't unregister the helper: \(error.localizedDescription)", isError: true)
        }
        connection?.invalidate()
        connection = nil
        await refresh()
    }

    /// What to tell the user whenever the helper needs their approval. After an update macOS can
    /// leave the switch off while still reporting the helper as enabled, and only the user can turn it on.
    static let allowInBackgroundInstructions = """
        macOS needs your permission for MacServ's helper. In System Settings › General › \
        Login Items & Extensions, find MacServ under “Allow in the Background” and turn it on. \
        If it's already on, turn it off and on again. MacServ notices as soon as you have.
        """

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Operations

    /// A quick "are you there?" check, so a helper that can't start is noticed within seconds.
    func protocolVersion() async throws -> Int {
        try await call(timeout: .seconds(5)) { helper, finish in
            helper.protocolVersion { finish(.success($0)) }
        }
    }

    private func quitHelper() async throws {
        try await call(timeout: .seconds(5)) { helper, finish in
            helper.quit { finish(.success(())) }
        }
    }

    func installDaemon(_ spec: DaemonSpec) async throws {
        let data = try JSONEncoder().encode(spec)
        try await callVoid { $0.installDaemon(specJSON: data, reply: $1) }
    }

    func removeDaemon(_ label: String) async throws {
        try await callVoid { $0.removeDaemon(label: label, reply: $1) }
    }

    func startDaemon(_ label: String) async throws {
        try await callVoid { $0.startDaemon(label: label, reply: $1) }
    }

    func stopDaemon(_ label: String) async throws {
        try await callVoid { $0.stopDaemon(label: label, reply: $1) }
    }

    func restartDaemon(_ label: String) async throws {
        try await callVoid { $0.restartDaemon(label: label, reply: $1) }
    }

    func signalDaemon(_ label: String, signal: Int32) async throws {
        try await callVoid { $0.signalDaemon(label: label, signal: signal, reply: $1) }
    }

    func disableSystemService(_ label: String) async throws {
        try await callVoid { $0.disableSystemService(label: label, reply: $1) }
    }

    // MARK: File Sharing

    func setFileSharing(enabled: Bool) async throws {
        try await callVoid { $0.setFileSharing(enabled: enabled, reply: $1) }
    }

    func saveShare(_ spec: ShareSpec) async throws {
        let data = try JSONEncoder().encode(spec)
        try await callVoid { $0.saveShare(specJSON: data, reply: $1) }
    }

    func removeShare(_ name: String) async throws {
        try await callVoid { $0.removeShare(name: name, reply: $1) }
    }

    func setShareAccess(path: String, access: ShareAccess) async throws {
        let data = try JSONEncoder().encode(access)
        try await callVoid(timeout: Self.folderTimeout) { $0.setShareAccess(path: path, accessJSON: data, reply: $1) }
    }

    func setSMBServerSettings(_ settings: SMBServerSettings) async throws {
        let data = try JSONEncoder().encode(settings)
        try await callVoid { $0.setSMBServerSettings(settingsJSON: data, reply: $1) }
    }

    // MARK: Built-in services

    func setBuiltInService(_ service: BuiltInService, enabled: Bool) async throws {
        try await callVoid { $0.setBuiltInService(name: service.rawValue, enabled: enabled, reply: $1) }
    }

    func setContentCacheLimit(bytes: Int64) async throws {
        try await callVoid { $0.setContentCacheLimit(bytes: bytes, reply: $1) }
    }

    func flushContentCache() async throws {
        try await callVoid { $0.flushContentCache(reply: $1) }
    }

    func setPrinterShared(_ name: String, shared: Bool) async throws {
        try await callVoid { $0.setPrinterShared(name: name, shared: shared, reply: $1) }
    }

    #if TEST_ADDRESSES
    func setLocalHostNames(_ names: [String]) async throws {
        let data = try JSONEncoder().encode(names)
        try await callVoid { $0.setLocalHostNames(namesJSON: data, reply: $1) }
    }

    #endif

    #if SIGN_IN
    func readSignInMessages() async throws -> String {
        try await call { helper, finish in
            helper.readSignInMessages { data, error in
                if let error { finish(.failure(MacServError(error))) } else { finish(.success(String(decoding: data ?? Data(), as: UTF8.self))) }
            }
        }
    }
    #endif

    // MARK: Website accounts

    func createSiteAccount(_ name: String) async throws {
        try await callVoid { $0.createSiteAccount(name: name, reply: $1) }
    }

    func enableSystemService(_ label: String) async throws {
        try await callVoid { $0.enableSystemService(label: label, reply: $1) }
    }

    func restorePowerDefaults() async throws {
        try await callVoid { $0.restorePowerDefaults(reply: $1) }
    }

    /// nil if the helper is older than protocol 20 or doesn't answer.
    func hasFullDiskAccess() async -> Bool? {
        try? await call(timeout: .seconds(10)) { helper, finish in
            helper.hasFullDiskAccess { finish(.success($0)) }
        }
    }

    /// Makes Apache's group (a hidden account of the same name) if it isn't there yet.
    func ensureApacheGroup() async throws {
        if getgrnam(SiteAccounts.apacheGroup) == nil { try await createSiteAccount(SiteAccounts.apacheGroup) }
    }

    func deleteSiteAccount(_ name: String) async throws {
        try await callVoid { $0.deleteSiteAccount(name: name, reply: $1) }
    }

    func prepareSiteFolder(_ path: String, account: String, admin: String, webServerCanRead: Bool = true) async throws {
        try await callVoid(timeout: Self.folderTimeout) { $0.prepareSiteFolder(path: path, account: account, admin: admin, webServerCanRead: webServerCanRead, reply: $1) }
    }

    // MARK: Power

    func applyPowerSettings(_ settings: PowerSettings) async throws {
        let data = try JSONEncoder().encode(settings)
        try await callVoid { $0.applyPowerSettings(settingsJSON: data, reply: $1) }
    }

    func setPowerSchedule(_ schedule: PowerSchedule) async throws {
        let data = try JSONEncoder().encode(schedule)
        try await callVoid { $0.setPowerSchedule(scheduleJSON: data, reply: $1) }
    }

    func scheduleRestart(_ date: String) async throws {
        try await callVoid { $0.scheduleRestart(date: date, reply: $1) }
    }

    func cancelScheduledRestart(_ date: String) async throws {
        try await callVoid { $0.cancelScheduledRestart(date: date, reply: $1) }
    }

    // MARK: Accounts and groups

    func createSharingAccount(_ spec: NewAccountSpec, password: String) async throws {
        let data = try JSONEncoder().encode(spec)
        try await callVoid { $0.createSharingAccount(specJSON: data, password: Data(password.utf8), reply: $1) }
    }

    func setSharingAccountPassword(_ shortName: String, password: String) async throws {
        try await callVoid { $0.setSharingAccountPassword(shortName: shortName, password: Data(password.utf8), reply: $1) }
    }

    func deleteSharingAccount(_ shortName: String) async throws {
        try await callVoid { $0.deleteSharingAccount(shortName: shortName, reply: $1) }
    }

    func enableSMB(_ shortName: String, password: String) async throws {
        try await callVoid { $0.enableSMB(shortName: shortName, password: Data(password.utf8), reply: $1) }
    }

    func smbAccounts(_ names: [String]) async throws -> [String] {
        let data = try JSONEncoder().encode(names)
        return try await call { helper, finish in
            helper.smbAccounts(namesJSON: data) { result, error in
                if let error {
                    finish(.failure(MacServError(error)))
                } else if let result, let names = try? JSONDecoder().decode([String].self, from: result) {
                    finish(.success(names))
                } else {
                    finish(.failure(MacServError("The helper sent back a list MacServ couldn't read.")))
                }
            }
        }
    }

    func createGroup(_ spec: NewAccountSpec) async throws {
        let data = try JSONEncoder().encode(spec)
        try await callVoid { $0.createGroup(specJSON: data, reply: $1) }
    }

    func deleteGroup(_ name: String) async throws {
        try await callVoid { $0.deleteGroup(name: name, reply: $1) }
    }

    func setGroupMembers(_ name: String, members: [String]) async throws {
        let data = try JSONEncoder().encode(members)
        try await callVoid { $0.setGroupMembers(name: name, membersJSON: data, reply: $1) }
    }

    /// Lets `group` (the web server's) read a certificate's private key.
    func shareKey(_ path: String, group: String) async throws {
        try await callVoid { $0.shareKey(path: path, group: group, reply: $1) }
    }

    func writeFile(_ path: String, contents: Data, mode: Int = 0o644, group: String? = nil) async throws {
        try await callVoid { $0.writeFile(path: path, contents: contents, mode: mode, group: group, reply: $1) }
    }

    func createDirectory(_ path: String, mode: Int = 0o755, owner: String? = nil, group: String? = nil) async throws {
        try await callVoid { $0.createDirectory(path: path, mode: mode, owner: owner, group: group, reply: $1) }
    }

    /// nil if there's no such file.
    func readConfigFile(_ path: String) async throws -> Data? {
        try await call { helper, finish in
            helper.readConfigFile(path: path) { data, error in
                if let error { finish(.failure(MacServError(error))) } else { finish(.success(data)) }
            }
        }
    }

    func removeFile(_ path: String) async throws {
        try await callVoid { $0.removeFile(path: path, reply: $1) }
    }

    func daemonStatus(_ label: String) async throws -> DaemonStatus {
        try await call { helper, finish in
            helper.daemonStatus(label: label) { data, error in
                if let error {
                    finish(.failure(MacServError(error)))
                } else if let data, let status = try? JSONDecoder().decode(DaemonStatus.self, from: data) {
                    finish(.success(status))
                } else {
                    finish(.failure(MacServError("The helper sent back a status MacServ couldn't read.")))
                }
            }
        }
    }

    // MARK: - XPC plumbing

    private static let callTimeout: Duration = .seconds(60)
    /// For work over a whole folder (permissions on a large share can take a while).
    private static let folderTimeout: Duration = .seconds(3600)

    private func callVoid(
        timeout: Duration = callTimeout,
        _ body: (MacServHelperProtocol, @escaping @Sendable (String?) -> Void) -> Void
    ) async throws {
        try await call(timeout: timeout) { helper, finish in
            body(helper) { error in
                finish(error.map { .failure(MacServError($0)) } ?? .success(()))
            }
        }
    }

    private func call<T: Sendable>(
        timeout: Duration = callTimeout,
        _ body: (MacServHelperProtocol, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        let connection = currentConnection()
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = Mutex(false)
            let finish: @Sendable (Result<T, Error>) -> Void = { result in
                let first = resumed.withLock { alreadyResumed in
                    defer { alreadyResumed = true }
                    return !alreadyResumed
                }
                if first { continuation.resume(with: result) }
            }
            Task {
                try? await Task.sleep(for: timeout)
                finish(.failure(MacServError("The helper didn't respond in time.")))
            }
            // XPC calls these handlers on its own queue. They must be @Sendable: written inside this
            // @MainActor class without it, Swift would treat them as main-actor code and trap at runtime.
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                finish(.failure(error))
            }
            guard let helper = proxy as? MacServHelperProtocol else {
                finish(.failure(MacServError("Couldn't reach the helper.")))
                return
            }
            body(helper, finish)
        }
    }

    private func currentConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(machServiceName: MSConstants.helperLabel, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: MacServHelperProtocol.self)
        // Only talk to our own helper (pinned to our team when the build has one).
        connection.setCodeSigningRequirement(CodeSigning.requirement(forIdentifier: MSConstants.helperBundleIdentifier))
        let identifier = ObjectIdentifier(connection)
        connection.invalidationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                if let self, let current = self.connection, ObjectIdentifier(current) == identifier {
                    self.connection = nil
                }
            }
        }
        connection.resume()
        self.connection = connection
        return connection
    }
}
#endif
