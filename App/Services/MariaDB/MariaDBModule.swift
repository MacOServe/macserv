#if SYSTEM_SERVICES
import SwiftUI

/// MariaDB (MySQL-compatible database server). Runs as the _mysql user with its data in
/// MacServ's folder. You administer it through its socket as your own Mac account, so there's no
/// root password to store; root (for backups) logs in the same way.
@MainActor @Observable
final class MariaDBModule: ServiceModule {
    let id = "mariadb"
    let displayName = "MariaDB"
    let symbolName = "cylinder.split.1x2"
    let summary = """
        MariaDB database server (MySQL-compatible), installed from Homebrew. Websites' PHP connects \
        to it automatically; other computers can only connect if you allow it.
        """

    private static let settingsName = "mariadb"
    let label = MSConstants.managedLabelPrefix + "mariadb"
    let backupLabel = MSConstants.managedLabelPrefix + "mariadb-backup"
    let jobLabel = MSConstants.managedLabelPrefix + "mariadb-job"

    private(set) var settings: MariaDBSettings
    /// Your Mac account, which is a MariaDB administrator (logging in through the socket).
    let adminName = NSUserName()

    init() {
        settings = SettingsFile.load(MariaDBSettings.self, name: Self.settingsName) ?? MariaDBSettings()
    }

    func update(_ newSettings: MariaDBSettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    var formulae: [String] { [settings.formula] }

    /// MariaDB's system tables exist (the set-up script checked, then wrote its marker).
    var isSetUp: Bool { FileManager.default.fileExists(atPath: MariaDBPaths.setUpMarker) }

    func tool(_ name: String, in context: ServiceContext) throws -> String {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return MariaDBPaths.optDirectory(formula: settings.formula, homebrewPrefix: prefix) + "/bin/" + name
    }

    /// LTS versions first: a database server shouldn't change major version by surprise.
    func availableFormulae(in context: ServiceContext) -> [String] {
        let versioned = context.homebrew.formulae["mariadb"]?.versionedFormulae ?? []
        return (versioned.filter { $0.range(of: MariaDBSettings.formulaPattern, options: .regularExpression) != nil } + ["mariadb"])
            .sorted { a, b in
                if a == "mariadb" { return false }
                if b == "mariadb" { return true }
                return VersionOrder.isOlder(b, than: a)
            }
    }

    // MARK: - ServiceModule

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: label, programArguments: [try tool("mariadbd", in: context), "--defaults-file=\(MariaDBPaths.config)"],
                    userName: "_mysql", groupName: "_mysql")]
    }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        let server = try tool("mariadbd", in: context)
        guard FileManager.default.isExecutableFile(atPath: server) else {
            throw MacServError("\(settings.formula) isn't installed. Click Install.")
        }

        let helper = context.helper
        try await helper.createDirectory(MariaDBPaths.directory)
        try await helper.createDirectory(MariaDBPaths.dataDirectory, mode: 0o750, owner: "_mysql", group: "_mysql")
        try await helper.createDirectory(MariaDBPaths.runDirectory, mode: 0o755, owner: "_mysql", group: "_mysql")
        try await helper.createDirectory(MariaDBPaths.backupsDirectory, mode: 0o750, group: "admin")

        let files = [
            ConfigFile(path: MariaDBPaths.config, contents: Data(MariaDBConfigRenderer.render(settings, homebrewPrefix: prefix).utf8)),
            ConfigFile(path: MariaDBPaths.setupScript,
                       contents: Data(MariaDBSetupScript.render(settings, homebrewPrefix: prefix, adminName: adminName).utf8), permissions: 0o700),
            ConfigFile(path: MariaDBPaths.backupScript,
                       contents: Data(MariaDBBackupScript.render(settings, homebrewPrefix: prefix, runAs: adminName).utf8), permissions: 0o700),
        ]
        let changed = try await ConfigTransaction.apply(files, store: HelperConfigStore(helper: helper)) {
            try await Self.check(settings, server: server, homebrewPrefix: prefix)
        }

        if !isSetUp {
            // The first Stage 6 build used a folder with a space in its path, where set-up
            // broke part-way. Nothing usable can be in it, so clear it away.
            if FileManager.default.fileExists(atPath: MariaDBPaths.retiredDirectory) {
                try? await helper.stopDaemon(label)
                try await helper.removeFile(MariaDBPaths.retiredDirectory)
            }
            context.activity.add(displayName, "Setting up MariaDB's data folder…")
            let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", MariaDBPaths.setupScript],
                                                   wrap: false, helper: helper)
            guard outcome.succeeded, isSetUp else {
                throw MacServError("MariaDB couldn't set up its data folder:\n\(OneShotJob.summary(outcome.output))")
            }
            var updated = settings
            updated.isInitialized = true
            try update(updated)
            context.activity.add(displayName, "Set up MariaDB. Your Mac account (\(adminName)) can manage it without a password.")
        }

        try await scheduleBackups(settings, helper: helper)
        return changed
    }

    /// `mariadbd --help --verbose` reads the whole option file and fails on unknown options. The
    /// copy points at a temporary data folder, because the real one belongs to _mysql.
    nonisolated private static func check(_ settings: MariaDBSettings, server: String, homebrewPrefix: String) async throws {
        let scratch = "/tmp/macserv-db-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: scratch + "/data", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let text = MariaDBConfigRenderer.render(settings, homebrewPrefix: homebrewPrefix,
                                                paths: (scratch + "/data", scratch + "/s.sock", scratch + "/p.pid"))
        try Data(text.utf8).write(to: URL(fileURLWithPath: scratch + "/my.cnf"))
        let result = try await ProcessRunner.run(server, ["--defaults-file=\(scratch)/my.cnf", "--help", "--verbose"])
        guard result.exitCode == 0 else {
            let errors = result.stderr.split(separator: "\n").filter { $0.contains("[ERROR]") }.joined(separator: "\n")
            throw MacServError("MariaDB rejected the configuration:\n\(errors.isEmpty ? result.stderr : errors)")
        }
    }

    private func scheduleBackups(_ settings: MariaDBSettings, helper: HelperClient) async throws {
        if settings.backupsEnabled {
            let spec = DaemonSpec(label: backupLabel, programArguments: ["/bin/sh", MariaDBPaths.backupScript, "backup"],
                                  keepAlive: false, runAtLoad: false,
                                  calendarInterval: ["Hour": settings.backupHour, "Minute": settings.backupMinute])
            // Reinstalled each time, so a changed time takes effect.
            try await helper.removeDaemon(backupLabel)
            try await helper.installDaemon(spec)
            try await helper.startDaemon(backupLabel)
        } else {
            try await helper.removeDaemon(backupLabel)
        }
    }

    func healthCheck(in context: ServiceContext) async throws {
        let admin = try tool("mariadb-admin", in: context)
        for _ in 0..<10 {
            if let result = try? await ProcessRunner.run(admin, ["--defaults-file=\(MariaDBPaths.config)", "ping"]), result.exitCode == 0 { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("MariaDB is running but isn't accepting connections.")
    }

    /// After a new version: mariadb-upgrade updates MariaDB's own tables to match it.
    func afterUpgrade(in context: ServiceContext) async throws {
        // As your account (which logs in through the socket), not root: the program is Homebrew's.
        let outcome = try await OneShotJob.run(label: jobLabel, arguments: [
            try tool("mariadb-upgrade", in: context), "--defaults-file=\(MariaDBPaths.config)", "-u", adminName,
        ], userName: adminName, helper: context.helper)
        guard outcome.succeeded else {
            throw MacServError("mariadb-upgrade failed:\n\(OneShotJob.summary(outcome.output))")
        }
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        let names = Set(["mariadb", "mysql", settings.formula] + (context.homebrew.formulae["mariadb"]?.versionedFormulae ?? []))
        for formula in names.sorted() where await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.\(formula)") {
            conflicts.append(ServiceConflict(
                id: "brew-services-\(formula)",
                message: "Homebrew's own \(formula) service is running (started with “brew services”). MacServ runs MariaDB itself.",
                fixTitle: "Stop Homebrew's \(formula) Service",
                fix: { try await context.homebrew.stopService(formula) }
            ))
        }
        if !isRunning, SystemChecks.isPortInUse(settings.port) {
            conflicts.append(ServiceConflict(
                id: "port-\(settings.port)",
                message: "Port \(settings.port) is already in use, probably by another MySQL or MariaDB. Stop it, or change MariaDB's port in Settings."
            ))
        }
        return conflicts
    }

    func logFiles(in context: ServiceContext) -> [String] {
        [DaemonSpec.logPath(for: label), DaemonSpec.logPath(for: backupLabel), DaemonSpec.logPath(for: jobLabel)]
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(MariaDBSettingsView(module: self, controller: controller))
    }

    // MARK: - Administration (as your Mac account, through the socket)

    /// Runs SQL, sent through standard input so passwords never appear in a process listing.
    @discardableResult
    func query(_ sql: String, in context: ServiceContext) async throws -> String {
        let result = try await ProcessRunner.run(
            try tool("mariadb", in: context),
            ["--defaults-file=\(MariaDBPaths.config)", "--batch", "--skip-column-names"],
            input: Data(sql.utf8)
        )
        guard result.exitCode == 0 else {
            let message = result.stderr.split(separator: "\n").last { $0.hasPrefix("ERROR") }.map(String.init) ?? result.stderr
            throw MacServError(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.stdout
    }

    struct Database: Identifiable, Equatable {
        let name: String
        let bytes: Int64
        let tables: Int
        var id: String { name }
    }

    struct User: Identifiable, Equatable {
        let name: String
        let host: String
        /// Database → access.
        var access: [String: MariaDBSQL.Access]
        var id: String { "\(name)@\(host)" }
    }

    func databases(in context: ServiceContext) async throws -> [Database] {
        MariaDBSQL.rows(try await query(MariaDBSQL.listDatabases, in: context)).compactMap { row in
            guard row.count >= 3, !MariaDBSQL.systemDatabases.contains(row[0]) else { return nil }
            return Database(name: row[0], bytes: Int64(row[1]) ?? 0, tables: Int(row[2]) ?? 0)
        }
    }

    func users(in context: ServiceContext) async throws -> [User] {
        var users = MariaDBSQL.rows(try await query(MariaDBSQL.listUsers, in: context)).compactMap { row -> User? in
            guard row.count >= 2, !row[0].isEmpty, !MariaDBSQL.isSystemUser(row[0], adminName: adminName) else { return nil }
            return User(name: row[0], host: row[1], access: [:])
        }
        for row in MariaDBSQL.rows(try await query(MariaDBSQL.listGrants, in: context)) where row.count >= 5 {
            guard let index = users.firstIndex(where: { $0.name == row[1] && $0.host == row[2] }) else { continue }
            let database = row[0].replacingOccurrences(of: "\\_", with: "_")
            users[index].access[database] = row[4] == "Y" ? .full : (row[3] == "Y" ? .readOnly : MariaDBSQL.Access.none)
        }
        return users
    }

    /// Creates a database, optionally with its own user (same name, this Mac only) and a new
    /// password, which is returned so it can be shown once.
    func createDatabase(_ name: String, withUser: Bool, in context: ServiceContext) async throws -> (user: String, password: String)? {
        try MariaDBSQL.validate(database: name)
        var sql = MariaDBSQL.createDatabase(name)
        var credentials: (String, String)?
        if withUser {
            let password = MariaDBSQL.generatePassword()
            try MariaDBSQL.validate(user: name)
            sql += "\n" + MariaDBSQL.createUser(name, host: "localhost", password: password)
            sql += "\n" + MariaDBSQL.setAccess(.full, database: name, user: name, host: "localhost")
            credentials = (name, password)
        }
        try await query(sql, in: context)
        context.activity.add(displayName, "Created the database \(name)\(withUser ? " and its user \(name)" : "").")
        return credentials
    }

    func dropDatabase(_ name: String, in context: ServiceContext) async throws {
        try MariaDBSQL.validate(database: name)
        try await query(MariaDBSQL.dropDatabase(name), in: context)
        context.activity.add(displayName, "Deleted the database \(name).")
    }

    func createUser(_ name: String, host: String, password: String, database: String?, access: MariaDBSQL.Access, in context: ServiceContext) async throws {
        try MariaDBSQL.validate(user: name)
        try MariaDBSQL.validate(host: host)
        try MariaDBSQL.validate(password: password)
        guard !MariaDBSQL.isSystemUser(name, adminName: adminName) else { throw MacServError("“\(name)” is reserved.") }
        var sql = MariaDBSQL.createUser(name, host: host, password: password)
        if let database, access != .none {
            try MariaDBSQL.validate(database: database)
            sql += "\n" + MariaDBSQL.setAccess(access, database: database, user: name, host: host)
        }
        try await query(sql, in: context)
        context.activity.add(displayName, "Created the database user \(name).")
    }

    func setPassword(_ user: User, password: String, in context: ServiceContext) async throws {
        try MariaDBSQL.validate(password: password)
        try await query(MariaDBSQL.setPassword(user.name, host: user.host, password: password), in: context)
    }

    func setAccess(_ access: MariaDBSQL.Access, database: String, for user: User, in context: ServiceContext) async throws {
        try MariaDBSQL.validate(database: database)
        try await query(MariaDBSQL.setAccess(access, database: database, user: user.name, host: user.host), in: context)
    }

    func dropUser(_ user: User, in context: ServiceContext) async throws {
        guard !MariaDBSQL.isSystemUser(user.name, adminName: adminName) else { throw MacServError("“\(user.name)” is reserved.") }
        try await query(MariaDBSQL.dropUser(user.name, host: user.host), in: context)
        context.activity.add(displayName, "Deleted the database user \(user.name).")
    }

    /// Questions and connections, for the graphs.
    func status(in context: ServiceContext) async -> MariaDBStatus? {
        guard let output = try? await query(MariaDBSQL.status, in: context) else { return nil }
        return MariaDBStatus.parse(output)
    }

    // MARK: - Backups

    func backups() -> [MariaDBBackup] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(atPath: MariaDBPaths.backupsDirectory)) ?? []
        return folders.compactMap { name -> MariaDBBackup? in
            guard let date = MariaDBBackup.date(fromFolderName: name) else { return nil }
            let folder = "\(MariaDBPaths.backupsDirectory)/\(name)"
            let files = (try? manager.contentsOfDirectory(atPath: folder)) ?? []
            let bytes = files.reduce(Int64(0)) { total, file in
                total + ((try? manager.attributesOfItem(atPath: "\(folder)/\(file)")[.size] as? Int64) ?? 0)
            }
            let databases = files.filter { $0.hasSuffix(".sql.gz") && $0 != "users.sql.gz" }
                .map { String($0.dropLast(".sql.gz".count)) }.sorted()
            return MariaDBBackup(folder: folder, date: date, databases: databases, bytes: bytes)
        }
        .sorted { $0.date > $1.date }
    }

    func backUpNow(in context: ServiceContext) async throws {
        context.activity.add(displayName, "Backing up all databases…")
        let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", MariaDBPaths.backupScript, "backup"],
                                               wrap: false, helper: context.helper, timeout: 6 * 3600)
        guard outcome.succeeded else { throw MacServError("The backup failed:\n\(OneShotJob.summary(outcome.output))") }
        context.activity.add(displayName, "Backup finished.")
    }

    /// Replaces a database with its copy in a backup, after saving its current contents.
    func restore(_ database: String, from backup: MariaDBBackup, in context: ServiceContext) async throws {
        let file = "\(backup.folder)/\(database).sql.gz"
        guard backup.databases.contains(database), (file as NSString).deletingLastPathComponent == backup.folder,
              backup.folder.hasPrefix(MariaDBPaths.backupsDirectory + "/") else {
            throw MacServError("That backup doesn't contain \(database).")
        }
        context.activity.add(displayName, "Restoring \(database) from \(backup.name)…")
        let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", MariaDBPaths.backupScript, "restore", file],
                                               wrap: false, helper: context.helper, timeout: 6 * 3600)
        guard outcome.succeeded else { throw MacServError("The restore failed:\n\(OneShotJob.summary(outcome.output))") }
        context.activity.add(displayName, OneShotJob.summary(outcome.output, lines: 3))
    }

    func deleteBackup(_ backup: MariaDBBackup, in context: ServiceContext) async throws {
        guard backup.folder.hasPrefix(MariaDBPaths.backupsDirectory + "/"), !backup.name.contains("/") else { return }
        try await context.helper.removeFile(backup.folder)
    }
}
#endif
