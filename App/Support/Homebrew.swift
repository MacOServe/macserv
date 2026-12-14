#if SYSTEM_SERVICES
import Foundation
import Observation

/// Runs Homebrew on the user's behalf. Homebrew refuses to run as root, so this always
/// runs as the logged-in user; only service control goes through the privileged helper.
@MainActor @Observable
final class Homebrew {
    static let candidatePaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    static let installCommand =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    private(set) var brewPath: String?
    private(set) var version: String?
    private(set) var formulae: [String: HomebrewFormula] = [:]
    private(set) var isBusy = false
    private(set) var lastChecked: Date?
    /// Outdated packages MacServ doesn't use (found by Check for Updates). MacServ leaves these alone.
    private(set) var otherOutdated: [String] = []

    private let activity: ActivityLog

    init(activity: ActivityLog) {
        self.activity = activity
    }

    var isAvailable: Bool { brewPath != nil }

    /// e.g. /opt/homebrew
    var prefix: String? {
        brewPath.map { (($0 as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent }
    }

    /// Outdated and not pinned (pinned formulae are held back on purpose).
    var outdatedCount: Int { formulae.values.filter { $0.isOutdated && !$0.isPinned }.count }

    /// Homebrew settings that suit running from an app rather than a terminal.
    nonisolated static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_COLOR"] = "1"
        environment["HOMEBREW_NO_EMOJI"] = "1"
        // Updating the package index is an explicit action ("Check for Updates"), never a side effect.
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        return environment
    }

    func detect() async {
        brewPath = Self.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let brewPath else {
            version = nil
            activity.add("Homebrew", "Homebrew isn't installed.", isError: true)
            return
        }
        if let result = try? await ProcessRunner.run(brewPath, ["--version"], environment: Self.environment) {
            version = result.stdout.split(separator: "\n").first.map(String.init)
        }
    }

    /// Reloads what's installed and what's outdated for the given formulae.
    func refresh(_ names: [String]) async {
        guard let brewPath, !names.isEmpty else { return }
        do {
            let result = try await ProcessRunner.run(brewPath, ["info", "--json=v2"] + names, environment: Self.environment)
            guard result.exitCode == 0 else {
                activity.add("Homebrew", "brew info failed: \(result.stderr)", isError: true)
                return
            }
            for formula in try HomebrewInfo.parse(Data(result.stdout.utf8)) {
                formulae[formula.name] = formula
            }
        } catch {
            activity.add("Homebrew", "Couldn't read package information: \(error.localizedDescription)", isError: true)
        }
    }

    func install(_ names: [String]) async throws {
        try await runStreaming(["install"] + names, title: "Installing \(names.joined(separator: ", "))")
        await refresh(names)
    }

    /// With `keepPrevious`, the version being replaced stays installed so it can be rolled back
    /// to (Homebrew normally deletes it straight away).
    func upgrade(_ names: [String], keepPrevious: Bool = false) async throws {
        var extra: [String: String] = [:]
        if keepPrevious { extra["HOMEBREW_NO_INSTALL_CLEANUP"] = "1" }
        try await runStreaming(["upgrade"] + names, title: "Upgrading \(names.joined(separator: ", "))", extraEnvironment: extra)
        await refresh(names)
    }

    // MARK: - Versions and rollback

    private func cellar(_ name: String) -> String? { prefix.map { "\($0)/Cellar/\(name)" } }

    /// Every version of a formula in Homebrew's Cellar, oldest first.
    func installedVersions(_ name: String) -> [String] {
        guard let cellar = cellar(name) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: cellar)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { VersionOrder.isOlder($0, than: $1) }
    }

    /// The version services actually run: what opt/<name> points to.
    func activeVersion(_ name: String) -> String? {
        guard let prefix,
              let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "\(prefix)/opt/\(name)") else { return nil }
        return (target as NSString).lastPathComponent
    }

    /// The version a rollback would go back to, if one is still installed.
    func rollbackVersion(_ name: String) -> String? {
        guard let active = activeVersion(name) else { return nil }
        return VersionOrder.previous(installedVersions(name), before: active)
    }

    /// Removes versions older than the active one (what Homebrew does after a normal upgrade).
    func removeOldVersions(_ name: String) async throws {
        try await runStreaming(["cleanup", name], title: "Removing old versions of \(name)")
    }

    /// Goes back to the previous installed version: removes the active (newer) version, points
    /// Homebrew back at the previous one, and pins the formula so upgrades leave it there until
    /// you unpin it.
    func rollBack(_ name: String) async throws {
        guard let brewPath, let prefix, let cellar = cellar(name),
              let active = activeVersion(name), let previous = rollbackVersion(name) else {
            throw MacServError("There's no earlier version of \(name) to go back to.")
        }
        let isKegOnly = formulae[name]?.isKegOnly ?? false
        activity.add("Homebrew", "Rolling \(name) back from \(active) to \(previous)…")
        if !isKegOnly {
            _ = try await ProcessRunner.run(brewPath, ["unlink", name], environment: Self.environment)
        }
        let newer = "\(cellar)/\(active)"
        guard (newer as NSString).deletingLastPathComponent == cellar, !active.contains("/"), active != previous else {
            throw MacServError("Unexpected version folder for \(name).")
        }
        try FileManager.default.removeItem(atPath: newer)
        if isKegOnly {
            // `brew link` refuses keg-only formulae, so point opt/<name> at the previous version directly.
            let opt = "\(prefix)/opt/\(name)"
            try? FileManager.default.removeItem(atPath: opt)
            try FileManager.default.createSymbolicLink(atPath: opt, withDestinationPath: "../Cellar/\(name)/\(previous)")
        } else {
            try await runStreaming(["link", "--overwrite", name], title: "Linking \(name) \(previous)")
        }
        try await runStreaming(["pin", name], title: "Pinning \(name) at \(previous)")
        await refresh([name])
        activity.add("Homebrew", "\(name) is back at \(previous) and pinned, so upgrades skip it until you unpin it.")
    }

    func unpin(_ name: String) async throws {
        try await runStreaming(["unpin", name], title: "Unpinning \(name)")
        await refresh([name])
    }

    /// Stops a service started with `brew services` (as this user).
    func stopService(_ name: String) async throws {
        try await runStreaming(["services", "stop", name], title: "Stopping Homebrew's \(name) service")
    }

    /// Fetches the latest package index, then re-checks the given formulae.
    func checkForUpdates(_ names: [String]) async throws {
        try await runStreaming(["update"], title: "Checking for updates")
        lastChecked = Date()
        await refresh(names)
        await refreshOtherOutdated(managed: Set(names))
    }

    /// Everything Homebrew could upgrade on this Mac that MacServ doesn't use.
    private func refreshOtherOutdated(managed: Set<String>) async {
        guard let brewPath,
              let result = try? await ProcessRunner.run(brewPath, ["outdated", "--json=v2"], environment: Self.environment),
              result.exitCode == 0,
              let json = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] else { return }
        let names = ["formulae", "casks"].flatMap { key in
            ((json[key] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        }
        otherOutdated = names.filter { !managed.contains($0) }.sorted()
    }

    private func runStreaming(_ arguments: [String], title: String, extraEnvironment: [String: String] = [:]) async throws {
        guard let brewPath else { throw MacServError("Homebrew isn't installed.") }
        guard !isBusy else { throw MacServError("Homebrew is already busy. Try again when it has finished.") }
        isBusy = true
        defer { isBusy = false }

        activity.add("Homebrew", title + "…")
        let activity = self.activity
        let result = try await ProcessRunner.run(brewPath, arguments, environment: Self.environment.merging(extraEnvironment) { $1 }) { line in
            Task { @MainActor in activity.add("brew", line) }
        }
        guard result.exitCode == 0 else {
            throw MacServError("brew \(arguments[0]) failed (exit code \(result.exitCode)). See Activity for details.")
        }
        activity.add("Homebrew", title + " — done.")
    }
}
#endif
