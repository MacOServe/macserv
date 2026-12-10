import Foundation

/// Whether the server comes back by itself after a restart or a power cut. Native services
/// (launchd daemons) always do; container apps only run while someone is logged in, because
/// Apple's container services are per-user. Everything here is read without root.
struct StartupReadiness: Equatable, Sendable {
    /// The account macOS logs in to by itself at start-up, if any.
    var autoLoginUser: String?
    /// A management profile (MDM) doesn't allow automatic login.
    var autoLoginBlockedByProfile = false
    /// FileVault is on: the disk must be unlocked with a password at start-up, so macOS turns
    /// automatic login off.
    var fileVaultOn = false
    /// MacServ opens when that account logs in (it keeps the containers running).
    var opensAtLogin = false
    /// The Mac starts up again by itself after a power cut (nil: this Mac can't, such as a laptop).
    var restartsAfterPowerFailure: Bool?

    /// Logged in as `user` after a restart, with MacServ open: containers come back.
    func containersComeBack(for user: String) -> Bool {
        autoLoginUser == user && opensAtLogin && !fileVaultOn && !autoLoginBlockedByProfile
    }

    /// What's in the way, in the order to fix it.
    func problems(for user: String) -> [String] {
        var problems: [String] = []
        if autoLoginBlockedByProfile {
            problems.append("A management profile on this Mac doesn't allow automatic login; ask whoever manages it.")
        } else if fileVaultOn {
            problems.append("FileVault is on, so someone has to type a password at start-up before anything logs in.")
        } else if autoLoginUser != user {
            problems.append(autoLoginUser.map { "Automatic login is set to \($0), not \(user)." } ?? "Automatic login is off.")
        }
        if !opensAtLogin { problems.append("MacServ doesn't open when you log in.") }
        return problems
    }

    // MARK: - Reading

    static let loginWindowPreferences = "/Library/Preferences/com.apple.loginwindow.plist"
    static let managedPreferences = "/Library/Managed Preferences"

    /// Reads everything but `opensAtLogin`, which the app knows itself.
    static func read() async -> StartupReadiness {
        var readiness = StartupReadiness()
        readiness.autoLoginUser = autoLoginUser(in: NSDictionary(contentsOfFile: loginWindowPreferences) as? [String: Any])
        let managed = ((try? FileManager.default.contentsOfDirectory(atPath: managedPreferences)) ?? [])
            .filter { $0.hasSuffix(".plist") }
            .compactMap { NSDictionary(contentsOfFile: managedPreferences + "/" + $0) as? [String: Any] }
        readiness.autoLoginBlockedByProfile = managed.contains(where: blocksAutoLogin)
        if let status = try? await ProcessRunner.run("/usr/bin/fdesetup", ["status"], timeout: .seconds(10)) {
            readiness.fileVaultOn = fileVaultOn(status.stdout)
        }
        if let pmset = try? await ProcessRunner.run("/usr/bin/pmset", ["-g"], timeout: .seconds(10)) {
            readiness.restartsAfterPowerFailure = autoRestart(pmset.stdout)
        }
        return readiness
    }

    static func autoLoginUser(in loginWindow: [String: Any]?) -> String? {
        guard let name = loginWindow?["autoLoginUser"] as? String, !name.isEmpty else { return nil }
        return name
    }

    /// Profiles turn automatic login off with this key (in com.apple.loginwindow or MCX).
    static func blocksAutoLogin(_ preferences: [String: Any]) -> Bool {
        ["com.apple.login.mcx.DisableAutoLoginClient", "DisableAutoLoginClient"].contains { preferences[$0] as? Bool == true }
    }

    /// `fdesetup status`: "FileVault is On." (also while it's still encrypting).
    static func fileVaultOn(_ output: String) -> Bool {
        output.contains("FileVault is On")
    }

    /// `pmset -g`: an "autorestart 1" line, or nil where the Mac has no such setting.
    static func autoRestart(_ output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.first == "autorestart", words.count >= 2 { return words[1] == "1" }
        }
        return nil
    }
}
