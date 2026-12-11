import Foundation
import Testing

private let mariadb = "/opt/homebrew/opt/mariadb@11.8"

@discardableResult
private func shell(_ executable: String, _ arguments: [String], input: String? = nil) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    let stdin = Pipe()
    process.standardInput = stdin
    try process.run()
    if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
    try stdin.fileHandleForWriting.close()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, output)
}

struct MariaDBModelTests {
    @Test func settingsValidateAndLoadOldFiles() throws {
        try MariaDBSettings().validate()
        var settings = MariaDBSettings()
        settings.formula = "mariadb@11.8; rm -rf /"
        #expect(throws: MacServError.self) { try settings.validate() }
        settings = MariaDBSettings()
        settings.backupHour = 24
        #expect(throws: MacServError.self) { try settings.validate() }

        let loaded = try JSONDecoder().decode(MariaDBSettings.self, from: Data(#"{"port": 3307}"#.utf8))
        #expect(loaded.port == 3307)
        #expect(loaded.formula == "mariadb@11.8")
        #expect(!loaded.isInitialized)
    }

    @Test func pathsHaveNoSpaces() {
        // mariadb-install-db is a shell script that breaks on spaces.
        for path in [MariaDBPaths.dataDirectory, MariaDBPaths.config, MariaDBPaths.socket, MariaDBPaths.setupScript] {
            #expect(!path.contains(" "), "\(path)")
            #expect(PathPolicy.writableRoots.contains { path.hasPrefix($0 + "/") })
        }
    }

    @Test func rendersConfig() {
        var settings = MariaDBSettings()
        let local = MariaDBConfigRenderer.render(settings, homebrewPrefix: "/opt/homebrew")
        #expect(local.contains("bind-address = 127.0.0.1"))
        #expect(local.contains(#"socket = "/Library/MacServ/mariadb/run/mysqld.sock""#))
        #expect(local.contains(#"basedir = "/opt/homebrew/opt/mariadb@11.8""#))
        settings.allowNetwork = true
        #expect(MariaDBConfigRenderer.render(settings, homebrewPrefix: "/opt/homebrew").contains("bind-address = *"))
        // PHP finds the same socket.
        let pool = PHPConfigRenderer.fpmConfig(PHPVersionSettings(), paths: .standard(formula: "php", homebrewPrefix: "/opt/homebrew"), account: "_www")
        #expect(pool.contains(#"php_value[mysqli.default_socket] = "\#(MariaDBPaths.socket)""#))
    }

    @Test func sqlIsQuotedAndNamesChecked() throws {
        #expect(MariaDBSQL.string(#"it's a \ test"#) == #"'it\'s a \\ test'"#)
        #expect(throws: MacServError.self) { try MariaDBSQL.validate(database: "shop`; DROP DATABASE x; --") }
        #expect(throws: MacServError.self) { try MariaDBSQL.validate(database: "mysql") }
        #expect(throws: MacServError.self) { try MariaDBSQL.validate(user: "a'b") }
        #expect(throws: MacServError.self) { try MariaDBSQL.validate(host: "localhost' OR 1=1") }
        #expect(throws: MacServError.self) { try MariaDBSQL.validate(password: "short") }
        try MariaDBSQL.validate(host: "192.168.1.%")
        #expect(MariaDBSQL.setAccess(.readOnly, database: "shop", user: "u", host: "localhost")
            .hasSuffix("GRANT SELECT, SHOW VIEW ON `shop`.* TO 'u'@'localhost';"))
        #expect(MariaDBSQL.isSystemUser("root", adminName: "me"))
        #expect(MariaDBSQL.isSystemUser("me", adminName: "me"))
        let password = MariaDBSQL.generatePassword()
        #expect(password.count == 24)
        #expect(password != MariaDBSQL.generatePassword())
    }

    @Test func statusAndBackupNames() throws {
        let earlier = try #require(MariaDBStatus.parse("Questions\t100\nThreads_connected\t3\nUptime\t50\n"))
        let later = try #require(MariaDBStatus.parse("Questions\t150\nThreads_connected\t4\nUptime\t60\n"))
        #expect(later.queriesPerSecond(since: earlier, seconds: 10) == 5)
        #expect(earlier.queriesPerSecond(since: later, seconds: 10) == nil)
        #expect(MariaDBBackup.date(fromFolderName: "2026-12-02-031500") != nil)
        #expect(MariaDBBackup.date(fromFolderName: "2026-12-02-031500-before-restore") != nil)
        #expect(MariaDBBackup.date(fromFolderName: ".DS_Store") == nil)
    }
}

/// A real MariaDB in a temporary folder, run as you: MacServ's config, socket login, the SQL
/// builders and the backup script.
@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: "\(mariadb)/bin/mariadbd")), .serialized)
struct MariaDBIntegrationTests {
    @Test(.timeLimit(.minutes(2)))
    func serverSQLBackupAndRestore() async throws {
        let folder = "/tmp/msdb-\(UUID().uuidString.prefix(6))"
        let manager = FileManager.default
        for sub in ["data", "run", "backups"] { try manager.createDirectory(atPath: "\(folder)/\(sub)", withIntermediateDirectories: true) }
        defer { try? manager.removeItem(atPath: folder) }

        var settings = MariaDBSettings()
        settings.port = Int.random(in: 20_000...29_000)
        settings.bufferPoolMB = 64
        settings.backupsToKeep = 2
        let config = "\(folder)/my.cnf"
        try Data(MariaDBConfigRenderer.render(settings, homebrewPrefix: "/opt/homebrew",
                                              paths: ("\(folder)/data", "\(folder)/run/s.sock", "\(folder)/run/p.pid")).utf8)
            .write(to: URL(fileURLWithPath: config))
        let me = NSUserName()
        let setupScript = "\(folder)/setup.sh"
        let marker = "\(folder)/.set-up"
        try Data(MariaDBSetupScript.render(settings, homebrewPrefix: "/opt/homebrew", adminName: me, config: config,
                                           data: "\(folder)/data", marker: marker, user: me, runAsUser: false).utf8)
            .write(to: URL(fileURLWithPath: setupScript))

        // A partial set-up from a failed attempt (system files only) is cleared and redone.
        try manager.createDirectory(atPath: "\(folder)/data/mysql", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: "\(folder)/data/aria_log_control"))
        let setup = try shell("/bin/sh", [setupScript])
        #expect(setup.output.contains("Clearing a partial set-up"), "\(setup.output)")
        #expect(setup.output.contains("MACSERV-RESULT ok"), "\(setup.output)")
        #expect(manager.fileExists(atPath: marker))
        // Running it again changes nothing.
        try manager.removeItem(atPath: marker)
        #expect(try shell("/bin/sh", [setupScript]).output.contains("already there"))
        #expect(manager.fileExists(atPath: marker))

        let server = Process()
        server.executableURL = URL(fileURLWithPath: "\(mariadb)/bin/mariadbd")
        server.arguments = ["--defaults-file=\(config)"]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer {
            _ = try? shell("\(mariadb)/bin/mariadb-admin", ["--defaults-file=\(config)", "shutdown"])
            // Poll rather than waitUntilExit(), which can hang when called from a concurrency thread.
            let deadline = Date().addingTimeInterval(20)
            while server.isRunning && Date() < deadline { usleep(100_000) }
            if server.isRunning { server.terminate() }
        }
        var alive = false
        for _ in 0..<40 where !alive {
            alive = (try? shell("\(mariadb)/bin/mariadb-admin", ["--defaults-file=\(config)", "ping"]).status) == 0
            if !alive { try await Task.sleep(for: .milliseconds(250)) }
        }
        try #require(alive)

        func sql(_ text: String, as user: String? = nil, password: String? = nil) throws -> (status: Int32, output: String) {
            var arguments = ["--defaults-file=\(config)", "--batch", "--skip-column-names"]
            if let user { arguments.append("-u\(user)") }
            if let password { arguments.append("-p\(password)") }
            return try shell("\(mariadb)/bin/mariadb", arguments, input: text)
        }

        // Socket login as your Mac account, no password.
        #expect(try sql("SELECT CURRENT_USER();").output.hasPrefix("\(me)@localhost"))

        // A database with its own user, the way Databases › Add Database makes them.
        let password = "it's a \\ \"test\" " + MariaDBSQL.generatePassword(length: 8)
        let setupSQL = [MariaDBSQL.createDatabase("shop"),
                        MariaDBSQL.createUser("shop", host: "localhost", password: password),
                        MariaDBSQL.setAccess(.full, database: "shop", user: "shop", host: "localhost"),
                        "CREATE TABLE shop.items (id INT PRIMARY KEY); INSERT INTO shop.items VALUES (1), (2);"].joined(separator: "\n")
        let created = try sql(setupSQL)
        #expect(created.status == 0, "\(created.output)")
        #expect(try sql("SELECT COUNT(*) FROM shop.items;", as: "shop", password: password).output.hasPrefix("2"))

        _ = try sql(MariaDBSQL.setAccess(.readOnly, database: "shop", user: "shop", host: "localhost"))
        #expect(try sql("INSERT INTO shop.items VALUES (3);", as: "shop", password: password).status != 0)
        let grants = MariaDBSQL.rows(try sql(MariaDBSQL.listGrants).output)
        #expect(grants.contains { $0.count >= 5 && $0[0] == "shop" && $0[3] == "Y" && $0[4] == "N" })
        #expect(MariaDBStatus.parse(try sql(MariaDBSQL.status).output) != nil)

        // A password that tries to inject SQL is only a password.
        _ = try sql(MariaDBSQL.createUser("x", host: "localhost", password: "a'; DROP DATABASE shop; -- "))
        #expect(try sql("SHOW DATABASES LIKE 'shop';").output.contains("shop"))

        // A database named in a way MacServ never would: the server (another account) chooses
        // these names, and root writes files named after them, so it's skipped.
        _ = try sql("CREATE DATABASE `../escape`;")

        // The backup script, run as you (no sudo).
        let script = "\(folder)/backup.sh"
        try Data(MariaDBBackupScript.render(settings, homebrewPrefix: "/opt/homebrew", runAs: nil, config: config,
                                            backups: "\(folder)/backups").utf8)
            .write(to: URL(fileURLWithPath: script))
        let backup = try shell("/bin/sh", [script, "backup"])
        #expect(backup.output.contains("MACSERV-RESULT ok"), "\(backup.output)")
        #expect(backup.output.contains("Skipped ../escape"), "\(backup.output)")
        #expect(!manager.fileExists(atPath: "\(folder)/escape.sql") && !manager.fileExists(atPath: "\(folder)/escape.sql.gz"))
        let folders = try manager.contentsOfDirectory(atPath: "\(folder)/backups")
        let backupFolder = try #require(folders.first)
        let files = try manager.contentsOfDirectory(atPath: "\(folder)/backups/\(backupFolder)")
        #expect(files.contains("shop.sql.gz"))
        #expect(files.contains("users.sql.gz"))

        // Damage the data, then restore: the rows come back and the damaged copy is kept.
        _ = try sql("DELETE FROM shop.items;")
        let restore = try shell("/bin/sh", [script, "restore", "\(folder)/backups/\(backupFolder)/shop.sql.gz"])
        #expect(restore.output.contains("MACSERV-RESULT ok"), "\(restore.output)")
        #expect(try sql("SELECT COUNT(*) FROM shop.items;").output.hasPrefix("2"))
        #expect(try manager.contentsOfDirectory(atPath: "\(folder)/backups").contains { $0.hasSuffix("before-restore") })

        // A data folder with real databases is never cleared, even if its system tables look damaged.
        let frm = "\(folder)/data/mysql/db.frm"
        try manager.moveItem(atPath: frm, toPath: frm + ".saved")
        let refused = try shell("/bin/sh", [setupScript])
        #expect(refused.output.contains("MACSERV-RESULT failed") && refused.output.contains("shop"), "\(refused.output)")
        try manager.moveItem(atPath: frm + ".saved", toPath: frm)

        // Files outside the backups folder are refused.
        #expect(try shell("/bin/sh", [script, "restore", "/etc/passwd"]).output.contains("MACSERV-RESULT failed"))

        // Retention keeps the newest two scheduled backups (safety copies aren't counted).
        for _ in 0..<2 {
            try await Task.sleep(for: .seconds(1.1))
            _ = try shell("/bin/sh", [script, "backup"])
        }
        let scheduled = try manager.contentsOfDirectory(atPath: "\(folder)/backups").filter { !$0.hasSuffix("before-restore") }
        #expect(scheduled.count == 2)
    }
}
