#if SIGN_IN
import Security
import SwiftUI

/// Sign-in for websites and apps: Authelia (built by MacServ) and a Caddy that protected
/// websites go through. Both run as one hidden account. People are managed here, with
/// passwords set in MacServ; each protected website chooses which groups may use it.
@MainActor @Observable
final class SignInModule: ServiceModule {
    let id = "signin"
    let displayName = "Sign-in"
    let symbolName = "person.badge.key"
    let summary = """
        Sign-in for websites and apps (Authelia): people sign in once with a password, plus a \
        one-time code or passkey where a website asks for it. Choose which websites need it in \
        Web › Sites.
        """

    private static let settingsName = "signin"
    let autheliaLabel = MSConstants.managedLabelPrefix + "signin-authelia"
    let gateLabel = MSConstants.managedLabelPrefix + "signin-gate"
    /// The account both run as (a fixed ID, so it's the same account every time).
    static let accountName = SiteAccounts.name(for: UUID(uuidString: "5A1E5D2C-3B7F-4C19-A8E2-6F0D41C93B27")!)

    private(set) var settings: SignInSettings
    /// Web's websites, for the ones that need sign-in.
    var websites: () -> [WebSite] = { [] }
    /// Shown while Authelia builds.
    private(set) var buildStatus: String?

    init() {
        settings = SettingsFile.load(SignInSettings.self, name: Self.settingsName) ?? SignInSettings()
    }

    func update(_ newSettings: SignInSettings) throws {
        try newSettings.validate()
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    /// Go builds Authelia; Caddy is the gate.
    let formulae = ["go", "caddy"]

    var protectedSites: [ProtectedSite] { ProtectedSite.from(websites()) }

    func binary(in context: ServiceContext) throws -> String {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return SignInPaths.binary(homebrewPrefix: prefix)
    }

    private func caddy(in context: ServiceContext) throws -> String {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return "\(prefix)/opt/caddy/bin/caddy"
    }

    // MARK: - ServiceModule

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        var secrets: [String: String] = [:]
        for secret in SignInPaths.secrets { secrets[secret.variable] = SignInPaths.secret(secret.file) }
        if settings.email?.needsPassword == true {
            secrets[SignInPaths.emailPasswordVariable] = SignInPaths.secret(SignInPaths.emailPasswordFile)
        }
        return [
            DaemonSpec(label: autheliaLabel, programArguments: [try binary(in: context), "--config", SignInPaths.config],
                       userName: Self.accountName, groupName: Self.accountName, workingDirectory: SignInPaths.dataDirectory,
                       environment: secrets),
            DaemonSpec(label: gateLabel, programArguments: [try caddy(in: context), "run", "--config", SignInPaths.caddyfile, "--adapter", "caddyfile"],
                       userName: Self.accountName, groupName: Self.accountName, workingDirectory: SignInPaths.dataDirectory,
                       environment: ["HOME": SignInPaths.caddyData, "XDG_DATA_HOME": SignInPaths.caddyData, "XDG_CONFIG_HOME": SignInPaths.caddyData]),
        ]
    }

    var isSetUp: Bool { settings.isSetUp }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        guard !settings.portalDomain.isEmpty else {
            throw MacServError("Choose the sign-in page's address first (Sign-in › Settings › General).")
        }
        let caddy = try caddy(in: context)
        guard FileManager.default.isExecutableFile(atPath: caddy) else { throw MacServError("Caddy isn't installed. Click Install.") }
        let authelia = try binary(in: context)
        if !FileManager.default.isExecutableFile(atPath: authelia) {
            try await build(version: nil, in: context)
        }

        let helper = context.helper
        if getpwnam(Self.accountName) == nil {
            try await helper.createSiteAccount(Self.accountName)
            context.activity.add(displayName, "Made the hidden account \(Self.accountName) for Sign-in to run as.")
        }
        try await helper.createDirectory(SignInPaths.directory)
        // Others may look up a file by name (so MacServ can see a secret exists) but not list
        // the folder; the secrets themselves are readable by root and Sign-in's account only.
        try await helper.createDirectory(SignInPaths.secretsDirectory, mode: 0o751, group: Self.accountName)
        try await helper.createDirectory(SignInPaths.dataDirectory, mode: 0o700, owner: Self.accountName, group: Self.accountName)
        try await helper.createDirectory(SignInPaths.caddyData, mode: 0o700, owner: Self.accountName, group: Self.accountName)
        // Made once and never read by MacServ: Authelia reads them through the environment.
        // (A new storage key would make the saved second factors unreadable.)
        for secret in SignInPaths.secrets where !Self.exists(SignInPaths.secret(secret.file)) {
            try await helper.writeFile(SignInPaths.secret(secret.file), contents: Data(SignInBuilder.randomSecret().utf8), mode: 0o640, group: Self.accountName)
        }

        if settings.email?.needsPassword == true, !Self.exists(SignInPaths.secret(SignInPaths.emailPasswordFile)) {
            throw MacServError("Enter the mail server's password in Sign-in › Settings › Email, or turn email off.")
        }

        let sites = protectedSites
        let files = [
            ConfigFile(path: SignInPaths.config, contents: Data(SignInRenderer.autheliaConfig(settings, sites: sites).utf8),
                       permissions: 0o640, group: Self.accountName),
            ConfigFile(path: SignInPaths.users, contents: Data(SignInRenderer.users(settings.users).utf8),
                       permissions: 0o640, group: Self.accountName),
            ConfigFile(path: SignInPaths.caddyfile, contents: Data(SignInRenderer.caddyfile(sites: sites).utf8)),
        ]
        return try await ConfigTransaction.apply(files, store: HelperConfigStore(helper: helper)) {
            try await SignInBuilder.check(settings, sites: sites, authelia: authelia, caddy: caddy)
        }
    }

    // MARK: - Email

    /// Sends Authelia's messages through a mail server (or, with nil, back to the messages
    /// file). A new password is written for Authelia only: MacServ never reads it back.
    func setEmail(_ email: SignInEmail?, password: String?, in context: ServiceContext) async throws {
        var updated = settings
        updated.email = email
        try updated.validate()
        let path = SignInPaths.secret(SignInPaths.emailPasswordFile)
        if let email, email.needsPassword {
            if let password, !password.isEmpty {
                try SignInEmail.validate(password: password)
                try await context.helper.createDirectory(SignInPaths.directory)
                try await context.helper.createDirectory(SignInPaths.secretsDirectory, mode: 0o751, group: Self.accountName)
                try await context.helper.writeFile(path, contents: Data(password.utf8), mode: 0o640, group: Self.accountName)
            } else if !Self.exists(path) {
                throw MacServError("Enter the mail server's password.")
            }
        } else if Self.exists(path) {
            try await context.helper.removeFile(path)
        }
        try update(updated)
    }

    /// True if the file exists, even where it can't be read. Anything other than "no such
    /// file" (such as no permission to look) counts as existing, so a secret is never replaced
    /// by mistake: a new storage key would make saved second factors unreadable.
    nonisolated static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || errno != ENOENT
    }

    func healthCheck(in context: ServiceContext) async throws {
        for _ in 0..<20 {
            let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "--max-time", "2", "http://127.0.0.1:\(SignInPorts.authelia)/api/health"],
                                                      timeout: .seconds(5))
            if result?.stdout.contains("OK") == true { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("Authelia is running but isn't answering. Its log may say why.")
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        if await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.caddy") {
            conflicts.append(ServiceConflict(
                id: "brew-services-caddy",
                message: "Homebrew's own Caddy service is running (started with “brew services”). Sign-in runs its own Caddy.",
                fixTitle: "Stop Homebrew's Caddy Service",
                fix: { try await context.homebrew.stopService("caddy") }))
        }
        if !isRunning {
            for port in [SignInPorts.authelia, SignInPorts.gate] where SystemChecks.isPortInUse(port) {
                conflicts.append(ServiceConflict(id: "port-\(port)", message: "Port \(port) is already in use; Sign-in needs it."))
            }
        }
        if settings.portalDomain.isEmpty {
            // Only a problem once a website needs sign-in: until then it's setup still to do.
            let waiting = protectedSites.map(\.name)
            conflicts.append(ServiceConflict(
                id: "no-portal",
                message: waiting.isEmpty
                    ? "Choose the sign-in page's address in Settings › General."
                    : "Choose the sign-in page's address in Settings › General: until then nobody can reach \(waiting.joined(separator: ", ")).",
                alerts: !waiting.isEmpty))
        }
        let outside = protectedSites.filter { !$0.domains.contains(where: settings.covers) }
        if !settings.portalDomain.isEmpty, !outside.isEmpty {
            conflicts.append(ServiceConflict(
                id: "outside-domain",
                message: "\(outside.map(\.name).joined(separator: ", ")) isn't under \(settings.cookieDomain), so nobody can sign in to it. Protected websites must share the sign-in page's domain."))
        }
        return conflicts
    }

    func logFiles(in context: ServiceContext) -> [String] {
        [DaemonSpec.logPath(for: autheliaLabel), DaemonSpec.logPath(for: gateLabel)]
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(SignInSettingsView(module: self, controller: controller))
    }

    var addresses: [URL] {
        settings.portalDomain.isEmpty ? [] : [URL(string: "https://\(settings.portalDomain)/")].compactMap { $0 }
    }

    // MARK: - Building Authelia

    /// Builds Authelia (the newest version unless one is given) and puts it in place. If it was
    /// running, it's restarted by the caller applying settings.
    func build(version requested: String?, in context: ServiceContext) async throws {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        let go = "\(prefix)/opt/go/bin/go"
        guard FileManager.default.isExecutableFile(atPath: go) else { throw MacServError("Go isn't installed. Click Install.") }
        buildStatus = "Finding Authelia's newest version…"
        defer { buildStatus = nil }
        let version: String
        if let requested { version = requested } else { version = try await SignInBuilder.latestVersion() }
        try SignInBuild.validate(version: version)
        context.activity.add(displayName, "Building Authelia \(version)…")
        buildStatus = "Building Authelia \(version) (a minute or two)…"
        let output = SignInPaths.binary(homebrewPrefix: prefix)
        try await SignInBuilder.buildAuthelia(version: version, go: go, output: output)
        var updated = settings
        updated.builtVersion = version
        try update(updated)
        context.activity.add(displayName, "Built Authelia \(version).")
    }

    // MARK: - People

    /// bcrypt with Apache's htpasswd; the password goes in through standard input.
    func hashPassword(_ password: String, for name: String, in context: ServiceContext) async throws -> String {
        guard password.count >= 10, password.count <= 200, !password.contains(where: \.isNewline) else {
            throw MacServError("Use a password of 10 to 200 characters.")
        }
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        let result = try await ProcessRunner.run("\(prefix)/opt/httpd/bin/htpasswd", ["-niBC", "12", name], input: Data((password + "\n").utf8),
                                                 timeout: .seconds(30))
        let line = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.exitCode == 0, let separator = line.firstIndex(of: ":") else { throw MacServError("Couldn't set the password.") }
        return String(line[line.index(after: separator)...])
    }

    /// Saves people and writes Authelia's list of them (which it reloads by itself).
    func savePeople(_ users: [SignInUser], in context: ServiceContext) async throws {
        var updated = settings
        updated.users = users
        try updated.validate()
        try update(updated)
        if FileManager.default.fileExists(atPath: SignInPaths.directory) {
            try await context.helper.writeFile(SignInPaths.users, contents: Data(SignInRenderer.users(users).utf8), mode: 0o640, group: Self.accountName)
        }
    }

    /// The messages Authelia would have emailed (codes for setting up a second factor), newest first.
    func messages(in context: ServiceContext) async throws -> [String] {
        let text = try await context.helper.readSignInMessages()
        return text.components(separatedBy: "\nDate: ").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { $0.hasPrefix("Date: ") ? $0 : "Date: " + $0 }.reversed()
    }
}
#endif
