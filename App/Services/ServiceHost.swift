import Foundation

/// What `ServiceController` needs from whatever runs a service's jobs. In this edition that's the
/// privileged helper (launchd daemons); an edition that runs everything as the user provides its own.
/// `ServiceController` talks only to this and `PackageSource`, so it works with either.
@MainActor
protocol ServiceHost: AnyObject {
    /// True once jobs can be installed and started.
    var isReady: Bool { get }
    func installDaemon(_ spec: DaemonSpec) async throws
    func startDaemon(_ label: String) async throws
    func stopDaemon(_ label: String) async throws
    func restartDaemon(_ label: String) async throws
    func daemonStatus(_ label: String) async throws -> DaemonStatus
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

extension HelperClient: ServiceHost {}
extension Homebrew: PackageSource {}
