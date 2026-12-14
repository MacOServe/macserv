#if SYSTEM_SERVICES
import SwiftUI

/// PostgreSQL. Runs as macOS's own _postgres account with its data in MacServ's folder. You
/// administer it through its socket as your own Mac account (the administrator role, made when
/// it's set up), so there's no password to store; root (for backups) logs in the same way.
@MainActor @Observable
final class PostgreSQLModule: ServiceModule {
    let id = "postgresql"
    let displayName = "PostgreSQL"
    let symbolName = "cylinder.split.1x2.fill"
    let summary = """
        PostgreSQL database server, installed from Homebrew, for apps that need it. Only this Mac \
        can connect unless you allow containers or other computers.
        """

    private static let settingsName = "postgresql"
    let label = MSConstants.managedLabelPrefix + "postgresql"
    let backupLabel = MSConstants.managedLabelPrefix + "postgresql-backup"
    let jobLabel = MSConstants.managedLabelPrefix + "postgresql-job"

    private(set) var settings: PostgreSQLSettings
    /// Your Mac account, which is PostgreSQL's administrator (logging in through the socket).
    let adminName = NSUserName()

    init() {
        settings = SettingsFile.load(PostgreSQLSettings.self, name: Self.settingsName) ?? PostgreSQLSettings()
    }

    func update(_ newSettings: PostgreSQLSettings) throws {
        settings = newSettings
        try SettingsFile.save(newSettings, name: Self.settingsName)
    }

    var formulae: [String] { [settings.formula] }

    var isSetUp: Bool { FileManager.default.fileExists(atPath: PostgreSQLPaths.setUpMarker) }

    func tool(_ name: String, in context: ServiceContext) throws -> String {
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        return PostgreSQLPaths.binDirectory(formula: settings.formula, homebrewPrefix: prefix) + "/" + name
    }

    /// Newest first.
    func availableFormulae(in context: ServiceContext) -> [String] {
        let versioned = (context.homebrew.formulae["postgresql@18"]?.versionedFormulae ?? []) + [settings.formula, "postgresql@18", "postgresql@17"]
        return Set(versioned.filter { $0.range(of: PostgreSQLSettings.formulaPattern, options: .regularExpression) != nil })
            .sorted { VersionOrder.isOlder($1, than: $0) }
    }

    // MARK: - ServiceModule

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: label, programArguments: [try tool("postgres", in: context), "-c", "config_file=\(PostgreSQLPaths.config)"],
                    userName: "_postgres", groupName: "_postgres", workingDirectory: PostgreSQLPaths.directory,
                    // Without a locale, macOS's libraries start a thread during start-up and
                    // PostgreSQL stops ("postmaster became multithreaded").
                    environment: ["LC_ALL": "C"])]
    }

    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        let settings = self.settings
        try settings.validate()
        guard let prefix = context.homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
        let server = try tool("postgres", in: context)
        guard FileManager.default.isExecutableFile(atPath: server) else {
            throw MacServError("\(settings.formula) isn't installed. Click Install.")
        }

        let helper = context.helper
        try await helper.createDirectory(PostgreSQLPaths.directory)
        try await helper.createDirectory(PostgreSQLPaths.dataDirectory, mode: 0o700, owner: "_postgres", group: "_postgres")
        try await helper.createDirectory(PostgreSQLPaths.runDirectory, mode: 0o755, owner: "_postgres", group: "_postgres")
        try await helper.createDirectory(PostgreSQLPaths.backupsDirectory, mode: 0o750, group: "admin")

        let files = [
            ConfigFile(path: PostgreSQLPaths.config, contents: Data(PostgreSQLConfigRenderer.config(settings).utf8)),
            ConfigFile(path: PostgreSQLPaths.hbaFile, contents: Data(PostgreSQLConfigRenderer.hba(settings).utf8)),
            ConfigFile(path: PostgreSQLPaths.identFile, contents: Data(PostgreSQLConfigRenderer.ident(adminName: adminName).utf8)),
            ConfigFile(path: PostgreSQLPaths.setupScript,
                       contents: Data(PostgreSQLSetupScript.render(settings, homebrewPrefix: prefix, adminName: adminName).utf8), permissions: 0o700),
            ConfigFile(path: PostgreSQLPaths.backupScript,
                       contents: Data(PostgreSQLBackupScript.render(settings, homebrewPrefix: prefix, adminName: adminName, runAs: "_postgres").utf8), permissions: 0o700),
        ]
        let changed = try await ConfigTransaction.apply(files, store: HelperConfigStore(helper: helper)) {
            try await Self.check(settings, server: server)
        }

        if !isSetUp {
            context.activity.add(displayName, "Setting up PostgreSQL's data folder…")
            let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", PostgreSQLPaths.setupScript],
                                                   wrap: false, helper: helper)
            guard outcome.succeeded, isSetUp else {
                throw MacServError("PostgreSQL couldn't set up its data folder:\n\(OneShotJob.summary(outcome.output))")
            }
            var updated = settings
            updated.isInitialized = true
            try update(updated)
            context.activity.add(displayName, "Set up PostgreSQL. Your Mac account (\(adminName)) can manage it without a password.")
        }

        try await scheduleBackups(settings, helper: helper)
        return changed
    }

    /// `postgres -C` reads the whole configuration and fails on unknown or invalid settings. The
    /// copy points at an empty folder, because the real data folder belongs to _postgres.
    nonisolated static func check(_ settings: PostgreSQLSettings, server: String) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-pg-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: scratch + "/data", withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let paths = PostgreSQLConfigRenderer.Paths(data: scratch + "/data", hba: scratch + "/pg_hba.conf",
                                                   ident: scratch + "/pg_ident.conf", run: scratch)
        try Data(PostgreSQLConfigRenderer.config(settings, paths: paths).utf8).write(to: URL(fileURLWithPath: scratch + "/postgresql.conf"))
        let result = try await ProcessRunner.run(server, ["-C", "shared_buffers", "-c", "config_file=\(scratch)/postgresql.conf"],
                                                 timeout: .seconds(20))
        guard result.exitCode == 0 else {
            throw MacServError("PostgreSQL rejected the configuration:\n\(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func scheduleBackups(_ settings: PostgreSQLSettings, helper: HelperClient) async throws {
        if settings.backupsEnabled {
            let spec = DaemonSpec(label: backupLabel, programArguments: ["/bin/sh", PostgreSQLPaths.backupScript, "backup"],
                                  keepAlive: false, runAtLoad: false,
                                  calendarInterval: ["Hour": settings.backupHour, "Minute": settings.backupMinute])
            try await helper.removeDaemon(backupLabel)
            try await helper.installDaemon(spec)
            try await helper.startDaemon(backupLabel)
        } else {
            try await helper.removeDaemon(backupLabel)
        }
    }

    func healthCheck(in context: ServiceContext) async throws {
        let ready = try tool("pg_isready", in: context)
        for _ in 0..<15 {
            if let result = try? await ProcessRunner.run(ready, ["-h", PostgreSQLPaths.runDirectory, "-p", "\(settings.port)", "-q"],
                                                         timeout: .seconds(5)),
               result.exitCode == 0 { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw MacServError("PostgreSQL is running but isn't accepting connections.")
    }

    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        var conflicts: [ServiceConflict] = []
        let names = Set(["postgresql", settings.formula] + (context.homebrew.formulae["postgresql@18"]?.versionedFormulae ?? []))
        for formula in names.sorted() where await SystemChecks.isLaunchdJobLoaded("gui/\(getuid())/homebrew.mxcl.\(formula)") {
            conflicts.append(ServiceConflict(
                id: "brew-services-\(formula)",
                message: "Homebrew's own \(formula) service is running (started with “brew services”). MacServ runs PostgreSQL itself.",
                fixTitle: "Stop Homebrew's \(formula) Service",
                fix: { try await context.homebrew.stopService(formula) }
            ))
        }
        if !isRunning, SystemChecks.isPortInUse(settings.port) {
            conflicts.append(ServiceConflict(
                id: "port-\(settings.port)",
                message: "Port \(settings.port) is already in use, probably by another PostgreSQL (such as Postgres.app). Stop it, or change PostgreSQL's port in Settings."
            ))
        }
        return conflicts
    }

    func logFiles(in context: ServiceContext) -> [String] {
        [DaemonSpec.logPath(for: label), DaemonSpec.logPath(for: backupLabel), DaemonSpec.logPath(for: jobLabel)]
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(PostgreSQLSettingsView(module: self, controller: controller))
    }

    // MARK: - Administration (as your Mac account, through the socket)

    /// Runs SQL, sent through standard input so passwords never appear in a process listing.
    @discardableResult
    func query(_ sql: String, database: String = "postgres", in context: ServiceContext) async throws -> String {
        try PostgreSQLSQL.validate(name: database)
        let result = try await ProcessRunner.run(
            try tool("psql", in: context),
            ["-h", PostgreSQLPaths.runDirectory, "-p", "\(settings.port)", "-U", adminName, "-d", database,
             "-X", "-q", "-A", "-t", "-F", "\t", "-v", "ON_ERROR_STOP=1"],
            environment: ProcessInfo.processInfo.environment.merging(["PGGSSENCMODE": "disable"]) { $1 },
            input: Data(sql.utf8)
        )
        guard result.exitCode == 0 else {
            let message = result.stderr.split(separator: "\n").last { $0.contains("ERROR") || $0.contains("FATAL") }.map(String.init) ?? result.stderr
            throw MacServError(message.replacingOccurrences(of: "psql:<stdin>:", with: "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.stdout
    }

    struct Database: Identifiable, Equatable {
        let name: String
        let bytes: Int64
        let owner: String
        var id: String { name }
    }

    func databases(in context: ServiceContext) async throws -> [Database] {
        PostgreSQLSQL.rows(try await query(PostgreSQLSQL.listDatabases, in: context)).compactMap { row in
            guard row.count >= 3, !PostgreSQLSQL.systemDatabases.contains(row[0]) else { return nil }
            return Database(name: row[0], bytes: Int64(row[1]) ?? 0, owner: row[2])
        }
    }

    /// Login roles other than the administrator.
    func roles(in context: ServiceContext) async throws -> [String] {
        PostgreSQLSQL.rows(try await query(PostgreSQLSQL.listRoles, in: context)).compactMap(\.first).filter { $0 != adminName }
    }

    /// Creates a database owned by a role of the same name, with a new password, which is
    /// returned so it can be shown once.
    func createDatabase(_ name: String, in context: ServiceContext) async throws -> String {
        try PostgreSQLSQL.validate(name: name, what: "database name")
        guard name != adminName else { throw MacServError("“\(name)” is your administrator role; choose another name.") }
        let password = MariaDBSQL.generatePassword()
        do {
            try await query(PostgreSQLSQL.createDatabase(name, password: password), in: context)
        } catch {
            // The role may have been made before the database failed.
            if try await !databases(in: context).contains(where: { $0.name == name }) {
                _ = try? await query(PostgreSQLSQL.dropRole(name), in: context)
            }
            throw error
        }
        context.activity.add(displayName, "Created the database \(name), owned by the role \(name).")
        return password
    }

    /// A new password for a database's role, returned so it can be shown once.
    func resetPassword(role: String, in context: ServiceContext) async throws -> String {
        try PostgreSQLSQL.validate(name: role)
        guard role != adminName else { throw MacServError("Your administrator role logs in through your Mac account, without a password.") }
        let password = MariaDBSQL.generatePassword()
        try await query(PostgreSQLSQL.setPassword(role, password: password), in: context)
        context.activity.add(displayName, "Set a new password for the role \(role).")
        return password
    }

    /// Deletes the database, and its role if nothing else is owned by it.
    func dropDatabase(_ database: Database, in context: ServiceContext) async throws {
        try PostgreSQLSQL.validate(name: database.name)
        try await query(PostgreSQLSQL.dropDatabase(database.name), in: context)
        var message = "Deleted the database \(database.name)."
        if database.owner != adminName, (try? PostgreSQLSQL.validate(name: database.owner)) != nil,
           try await !databases(in: context).contains(where: { $0.owner == database.owner }),
           (try? await query(PostgreSQLSQL.dropRole(database.owner), in: context)) != nil {
            message += " Deleted its role \(database.owner) too."
        }
        context.activity.add(displayName, message)
    }

    struct Status: Equatable {
        var connections: Int
        var transactions: Int64
        var version: String
    }

    func status(in context: ServiceContext) async -> Status? {
        guard let output = try? await query(PostgreSQLSQL.status, in: context),
              let row = PostgreSQLSQL.rows(output).first, row.count >= 3 else { return nil }
        return Status(connections: Int(row[0]) ?? 0, transactions: Int64(row[1]) ?? 0,
                      version: row[2].split(separator: " ").prefix(2).joined(separator: " "))
    }

    /// What an app on this Mac, or in a container, uses to connect.
    func connectionDetails(database: String) -> [(String, String)] {
        var details = [("Host", "127.0.0.1"), ("Port", "\(settings.port)"), ("Database", database), ("User", database)]
        if settings.allowContainers { details.append(("From a container", PostgreSQLConfigRenderer.containerGateway)) }
        return details
    }

    // MARK: - Backups

    func backups() -> [PostgreSQLBackup] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(atPath: PostgreSQLPaths.backupsDirectory)) ?? []
        return folders.compactMap { name -> PostgreSQLBackup? in
            guard let date = MariaDBBackup.date(fromFolderName: name) else { return nil }
            let folder = "\(PostgreSQLPaths.backupsDirectory)/\(name)"
            let files = (try? manager.contentsOfDirectory(atPath: folder)) ?? []
            let bytes = files.reduce(Int64(0)) { total, file in
                total + ((try? manager.attributesOfItem(atPath: "\(folder)/\(file)")[.size] as? Int64) ?? 0)
            }
            let databases = files.filter { $0.hasSuffix(".dump") }.map { String($0.dropLast(".dump".count)) }.sorted()
            return PostgreSQLBackup(folder: folder, date: date, databases: databases, bytes: bytes)
        }
        .sorted { $0.date > $1.date }
    }

    func backUpNow(in context: ServiceContext) async throws {
        context.activity.add(displayName, "Backing up all databases…")
        let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", PostgreSQLPaths.backupScript, "backup"],
                                               wrap: false, helper: context.helper, timeout: 6 * 3600)
        guard outcome.succeeded else { throw MacServError("The backup failed:\n\(OneShotJob.summary(outcome.output))") }
        context.activity.add(displayName, "Backup finished.")
    }

    /// Replaces a database with its copy in a backup, after saving its current contents.
    func restore(_ database: String, from backup: PostgreSQLBackup, in context: ServiceContext) async throws {
        try PostgreSQLSQL.validate(name: database)
        let file = "\(backup.folder)/\(database).dump"
        guard backup.databases.contains(database), backup.folder.hasPrefix(PostgreSQLPaths.backupsDirectory + "/"),
              !backup.name.contains("/") else {
            throw MacServError("That backup doesn't contain \(database).")
        }
        context.activity.add(displayName, "Restoring \(database) from \(backup.name)…")
        let outcome = try await OneShotJob.run(label: jobLabel, arguments: ["/bin/sh", PostgreSQLPaths.backupScript, "restore", file],
                                               wrap: false, helper: context.helper, timeout: 6 * 3600)
        guard outcome.succeeded else { throw MacServError("The restore failed:\n\(OneShotJob.summary(outcome.output))") }
        context.activity.add(displayName, OneShotJob.summary(outcome.output, lines: 3))
    }

    func deleteBackup(_ backup: PostgreSQLBackup, in context: ServiceContext) async throws {
        guard backup.folder.hasPrefix(PostgreSQLPaths.backupsDirectory + "/"), !backup.name.contains("/") else { return }
        try await context.helper.removeFile(backup.folder)
    }
}
#endif
