import SwiftUI

/// What a service module gets to work with.
@MainActor
struct ServiceContext {
    let activity: ActivityLog
    /// What `ServiceController` runs jobs and finds software through.
    let host: any ServiceHost
    let packages: any PackageSource

    #if SYSTEM_SERVICES
    let homebrew: Homebrew
    let helper: HelperClient
    let certificates: CertificateStore

    init(homebrew: Homebrew, helper: HelperClient, activity: ActivityLog, certificates: CertificateStore) {
        self.homebrew = homebrew
        self.helper = helper
        self.activity = activity
        self.certificates = certificates
        host = helper
        packages = homebrew
    }
    #else
    init(host: any ServiceHost, packages: any PackageSource, activity: ActivityLog) {
        self.host = host
        self.packages = packages
        self.activity = activity
    }
    #endif
}

/// Something that stops a service from running properly (another program on its port, a
/// clashing built-in service…), optionally with a one-click fix.
struct ServiceConflict: Identifiable {
    let id: String
    let message: String
    var fixTitle: String? = nil
    var fix: (@MainActor () async throws -> Void)? = nil
    /// False for warnings that shouldn't stop the service starting (one website's PHP, say).
    var blocksStart = true
    /// False for notes that belong on the service's own page but aren't worth an alert in
    /// Overview (such as setup that isn't finished while nothing depends on it yet).
    var alerts = true
}

/// One manageable service (Apache, MariaDB, Samba…).
///
/// A module describes *what* to install, configure and run; `ServiceController` does the
/// installing, starting and stopping the same way for every module.
@MainActor
protocol ServiceModule: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var symbolName: String { get }
    var summary: String { get }

    /// Homebrew formulae the service needs.
    var formulae: [String] { get }

    /// The launchd jobs that make up the service.
    func daemons(in context: ServiceContext) throws -> [DaemonSpec]

    /// Writes the service's configuration and checks it, rolling back if the check fails
    /// (normally via `ConfigTransaction`). Called before every start and restart, on Save, and
    /// when the app launches. Returns true if any file changed.
    @discardableResult
    func applyConfiguration(in context: ServiceContext) async throws -> Bool

    /// False while the service still needs setting up before its configuration can be applied
    /// (Sign-in, until its sign-in page has an address). An upgrade then only checks the
    /// packages, so a service nobody uses can't make its formulae roll back.
    var isSetUp: Bool { get }

    /// True if `reload` can pick up new configuration without dropping connections.
    var supportsGracefulReload: Bool { get }
    func reload(in context: ServiceContext) async throws

    /// Problems that would stop the service starting. `isRunning` is false when it's stopped,
    /// so a module can check for other programs on its ports.
    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict]

    /// Log files to offer in the Logs tab.
    func logFiles(in context: ServiceContext) -> [String]

    func makeSettingsView(controller: ServiceController) -> AnyView

    /// Addresses the service can be reached at, shown with an Open button on the Overview tab.
    var addresses: [URL] { get }

    /// After a start or upgrade, once launchd reports the jobs running: checks the service
    /// actually works (for Apache, that it answers a request). Throws if not.
    func healthCheck(in context: ServiceContext) async throws

    /// After an upgrade has passed its health check (MariaDB updates its own tables here).
    func afterUpgrade(in context: ServiceContext) async throws

    /// The settings item an address belongs to (for Apache, its website), if it can be edited.
    func editTarget(for url: URL) -> UUID?
    /// Asks the settings view to open that item; the caller then switches to the Settings tab.
    func requestEdit(_ target: UUID)
}

extension ServiceModule {
    var isSetUp: Bool { true }
    var addresses: [URL] { [] }
    var supportsGracefulReload: Bool { false }
    func reload(in context: ServiceContext) async throws {}
    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] { [] }
    func healthCheck(in context: ServiceContext) async throws {}
    func afterUpgrade(in context: ServiceContext) async throws {}
    func editTarget(for url: URL) -> UUID? { nil }
    func requestEdit(_ target: UUID) {}
}
