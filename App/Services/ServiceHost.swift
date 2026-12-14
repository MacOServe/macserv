import Foundation

/// What `ServiceController` needs from whatever runs a service's jobs. In this edition that's the
/// privileged helper (launchd daemons); an edition that runs everything as the user provides its own.
/// `ServiceController` talks only to this and `PackageSource`, so it works with either.
@MainActor
protocol ServiceHost: AnyObject, Sendable {
    /// True once jobs can be installed and started.
    var isReady: Bool { get }
    func installDaemon(_ spec: DaemonSpec) async throws
    func removeDaemon(_ label: String) async throws
    func startDaemon(_ label: String) async throws
    func stopDaemon(_ label: String) async throws
    func restartDaemon(_ label: String) async throws
    func daemonStatus(_ label: String) async throws -> DaemonStatus

    // Files the service's configuration and scripts live in. The helper writes them as root; an
    // edition that runs as the user writes them itself. `owner` and `group` are for root's use.
    func writeFile(_ path: String, contents: Data, mode: Int, group: String?) async throws
    func createDirectory(_ path: String, mode: Int, owner: String?, group: String?) async throws
    func removeFile(_ path: String) async throws
    func readConfigFile(_ path: String) async throws -> Data?
}

extension ServiceHost {
    func writeFile(_ path: String, contents: Data, mode: Int = 0o644) async throws {
        try await writeFile(path, contents: contents, mode: mode, group: nil)
    }
}

/// What `ServiceController` needs from whatever supplies a service's software: Homebrew here; an
/// edition that bundles its software reports everything installed and never outdated.
@MainActor
protocol PackageSource: AnyObject {
    var isAvailable: Bool { get }
    var formulae: [String: HomebrewFormula] { get }
    /// True while it's installing, upgrading or checking.
    var isBusy: Bool { get }
    func unpin(_ name: String) async throws
    func install(_ names: [String]) async throws
    func upgrade(_ names: [String], keepPrevious: Bool) async throws
    func activeVersion(_ name: String) -> String?
    func rollbackVersion(_ name: String) -> String?
    func removeOldVersions(_ name: String) async throws
    func rollBack(_ name: String) async throws
}

#if SYSTEM_SERVICES
extension HelperClient: ServiceHost {}
extension Homebrew: PackageSource {}
#endif
