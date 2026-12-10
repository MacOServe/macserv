import Foundation
import Testing

/// Runs a program and waits for it (tests only).
private func runTool(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                     input: String? = nil) throws -> (code: Int32, stdout: String, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
    let out = Pipe(), err = Pipe(), stdin = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = stdin
    try process.run()
    if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
    try stdin.fileHandleForWriting.close()
    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, stdout, stdout + stderr)
}

private func installed(_ paths: [String]) -> String? { paths.first { FileManager.default.isExecutableFile(atPath: $0) } }

private func scratchFolder(_ name: String) throws -> String {
    // Short, because a Unix socket's path can't be much over 100 characters.
    let path = "/private/tmp/ms-\(name)-\(UUID().uuidString.prefix(6))"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return path
}

struct PostgreSQLTests {
    @Test func settingsAndFiles() throws {
        var settings = PostgreSQLSettings()
        try settings.validate()
        settings.formula = "postgresql@16"
        #expect(throws: (any Error).self) { try settings.validate() }
        settings.formula = "postgresql@18"

        let local = PostgreSQLConfigRenderer.config(settings)
        #expect(local.contains("listen_addresses = 'localhost'"))
        #expect(local.contains("data_directory = '\(PostgreSQLPaths.dataDirectory)'"))
        #expect(local.contains("unix_socket_directories = '\(PostgreSQLPaths.runDirectory)'"))
        let localHBA = PostgreSQLConfigRenderer.hba(settings)
        #expect(localHBA.contains("local   all       all            peer map=macserv"))
        #expect(!localHBA.contains("192.168.64.0/24") && !localHBA.contains("0.0.0.0/0"))

        settings.allowContainers = true
        #expect(PostgreSQLConfigRenderer.config(settings).contains("listen_addresses = '*'"))
        let containers = PostgreSQLConfigRenderer.hba(settings)
        #expect(containers.contains("192.168.64.0/24  scram-sha-256") && !containers.contains("0.0.0.0/0"))
        settings.allowNetwork = true
        #expect(PostgreSQLConfigRenderer.hba(settings).contains("0.0.0.0/0     scram-sha-256"))
        // Never trust, never a password-free network login.
        #expect(!PostgreSQLConfigRenderer.hba(settings).contains("trust"))

        let ident = PostgreSQLConfigRenderer.ident(adminName: "alice")
        #expect(ident.contains("macserv    root          \"alice\""))
        #expect(ident.contains("macserv    _postgres     \"alice\""))

        let setup = PostgreSQLSetupScript.render(settings, homebrewPrefix: "/opt/homebrew", adminName: "alice")
        #expect(setup.contains("/usr/bin/sudo -u _postgres '/opt/homebrew/opt/postgresql@18/bin/initdb'"))
        #expect(setup.contains("-U 'alice' --auth-local=peer --auth-host=scram-sha-256"))
    }

    @Test func sqlIsQuoted() throws {
        try PostgreSQLSQL.validate(name: "my_app2")
        for bad in ["MyApp", "1app", "my-app", "pg_thing", "a\"b", "", String(repeating: "a", count: 64)] {
            #expect(throws: (any Error).self, "\(bad)") { try PostgreSQLSQL.validate(name: bad) }
        }
        #expect(PostgreSQLSQL.createDatabase("shop", password: "it's") ==
                "CREATE ROLE \"shop\" LOGIN PASSWORD 'it''s';\nCREATE DATABASE \"shop\" OWNER \"shop\";")
        #expect(PostgreSQLSQL.identifier("a\"b") == "\"a\"\"b\"")
        #expect(PostgreSQLSQL.rows("a\t1\towner\nb\t2\towner\n") == [["a", "1", "owner"], ["b", "2", "owner"]])
    }

    /// The real server from Homebrew, set up as MacServ does (as you, in a scratch folder):
    /// configuration check, socket login, a database with its own role and password, backup and
    /// both kinds of restore.
    @Test(.timeLimit(.minutes(2)))
    func installedPostgreSQLWorksEndToEnd() async throws {
        guard let initdb = installed(["/opt/homebrew/opt/postgresql@18/bin/initdb", "/usr/local/opt/postgresql@18/bin/initdb"]) else { return }
        let bin = (initdb as NSString).deletingLastPathComponent
        let prefix = initdb.hasPrefix("/opt/homebrew") ? "/opt/homebrew" : "/usr/local"
        let root = try scratchFolder("pg")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let me = NSUserName()
        let environment = ["PGGSSENCMODE": "disable"]

        var settings = PostgreSQLSettings()
        settings.port = AppRecipes.freePort(excluding: [])
        let paths = PostgreSQLConfigRenderer.Paths(data: root + "/data", hba: root + "/pg_hba.conf", ident: root + "/pg_ident.conf", run: root)
        try Data(PostgreSQLConfigRenderer.config(settings, paths: paths).utf8).write(to: URL(fileURLWithPath: root + "/postgresql.conf"))
        try Data(PostgreSQLConfigRenderer.hba(settings).utf8).write(to: URL(fileURLWithPath: paths.hba))
        try Data(PostgreSQLConfigRenderer.ident(adminName: me).utf8).write(to: URL(fileURLWithPath: paths.ident))

        let setUp = try runTool(initdb, ["-D", paths.data, "-U", me, "--auth-local=peer", "--auth-host=scram-sha-256",
                                         "-E", "UTF8", "--locale-provider=builtin", "--builtin-locale=C.UTF-8"])
        #expect(setUp.code == 0, "\(setUp.output)")

        // The configuration check MacServ runs before every change.
        let check = try runTool(bin + "/postgres", ["-C", "shared_buffers", "-c", "config_file=\(root)/postgresql.conf"])
        #expect(check.code == 0 && check.stdout.contains("16384"), "\(check.output)")   // 128 MB in 8 kB pages
        try Data((PostgreSQLConfigRenderer.config(settings, paths: paths) + "no_such_setting = on\n").utf8)
            .write(to: URL(fileURLWithPath: root + "/broken.conf"))
        #expect(try runTool(bin + "/postgres", ["-C", "shared_buffers", "-c", "config_file=\(root)/broken.conf"]).code != 0)

        let server = Process()
        server.executableURL = URL(fileURLWithPath: bin + "/postgres")
        server.arguments = ["-c", "config_file=\(root)/postgresql.conf"]
        server.environment = ["LC_ALL": "C"]   // as MacServ's launchd job
        FileManager.default.createFile(atPath: root + "/server.log", contents: nil)
        let log = try FileHandle(forWritingTo: URL(fileURLWithPath: root + "/server.log"))
        server.standardOutput = log
        server.standardError = log
        try server.run()
        defer { ProcessRunner.stopBlocking(server, signal: SIGINT) }
        var ready = false
        for _ in 0..<40 where !ready {
            ready = try runTool(bin + "/pg_isready", ["-h", root, "-p", "\(settings.port)", "-q"]).code == 0
            if !ready { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(ready, "\((try? String(contentsOfFile: root + "/server.log", encoding: .utf8)) ?? "")")
        guard ready else { return }

        func sql(_ text: String, user: String? = nil) throws -> (code: Int32, stdout: String, output: String) {
            try runTool(bin + "/psql", ["-h", root, "-p", "\(settings.port)", "-U", user ?? me, "-d", "postgres",
                                        "-X", "-q", "-A", "-t", "-F", "\t", "-v", "ON_ERROR_STOP=1"],
                        environment: environment, input: text)
        }
        // A database with its own role, and a table in it, as the role over TCP with its password.
        let password = "Test-\(UUID().uuidString.prefix(12))"
        #expect(try sql(PostgreSQLSQL.createDatabase("shop", password: password)).code == 0)
        let asRole = try runTool(bin + "/psql", ["-h", "127.0.0.1", "-p", "\(settings.port)", "-U", "shop", "-d", "shop", "-X", "-q", "-A", "-t",
                                                 "-c", "CREATE TABLE items (name text); INSERT INTO items VALUES ('kept'); SELECT count(*) FROM items;"],
                                 environment: environment.merging(["PGPASSWORD": password]) { $1 })
        #expect(asRole.code == 0 && asRole.stdout.contains("1"), "\(asRole.output)")
        let wrong = try runTool(bin + "/psql", ["-h", "127.0.0.1", "-p", "\(settings.port)", "-U", "shop", "-d", "shop", "-X", "-c", "SELECT 1"],
                                environment: environment.merging(["PGPASSWORD": "wrong"]) { $1 })
        #expect(wrong.code != 0)

        let listed = PostgreSQLSQL.rows(try sql(PostgreSQLSQL.listDatabases).stdout)
        #expect(listed.contains { $0.first == "shop" && $0.last == "shop" })
        #expect(PostgreSQLSQL.rows(try sql(PostgreSQLSQL.listRoles).stdout).map(\.first) == ["shop"])
        #expect(PostgreSQLSQL.rows(try sql(PostgreSQLSQL.status).stdout).first?.last?.hasPrefix("PostgreSQL 18") == true)

        // A name MacServ never makes is skipped: root writes files named after these.
        #expect(try sql(#"CREATE DATABASE "../escape";"#).code == 0)

        // Backup, then a restore over a changed database (which saves it first)…
        let script = root + "/backup.sh"
        try Data(PostgreSQLBackupScript.render(settings, homebrewPrefix: prefix, adminName: me, runAs: nil, run: root, backups: root + "/backups").utf8)
            .write(to: URL(fileURLWithPath: script))
        try FileManager.default.createDirectory(atPath: root + "/backups", withIntermediateDirectories: true)
        let backup = try runTool("/bin/sh", [script, "backup"])
        #expect(backup.code == 0 && backup.output.contains("MACSERV-RESULT ok"), "\(backup.output)")
        #expect(backup.output.contains("Skipped ../escape"), "\(backup.output)")
        #expect(!FileManager.default.fileExists(atPath: root + "/escape.dump"))
        let folder = try #require(try FileManager.default.contentsOfDirectory(atPath: root + "/backups").first)
        let dump = "\(root)/backups/\(folder)/shop.dump"
        #expect(FileManager.default.fileExists(atPath: dump))
        #expect(FileManager.default.fileExists(atPath: "\(root)/backups/\(folder)/roles.sql"))

        let count = "SELECT count(*) FROM items;"
        func countInShop() throws -> String {
            try runTool(bin + "/psql", ["-h", root, "-p", "\(settings.port)", "-d", "shop", "-X", "-q", "-A", "-t", "-c", count], environment: environment)
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try runTool(bin + "/psql", ["-h", root, "-p", "\(settings.port)", "-d", "shop", "-X", "-q", "-c", "DELETE FROM items;"], environment: environment)
        #expect(try countInShop() == "0")
        try await Task.sleep(for: .seconds(1))   // so the safety copy's folder gets its own name
        let restore = try runTool("/bin/sh", [script, "restore", dump])
        #expect(restore.code == 0 && restore.output.contains("Saved the current shop"), "\(restore.output)")
        #expect(try countInShop() == "1")

        // …and of a deleted database with its role, which comes back with its owner.
        #expect(try sql(PostgreSQLSQL.dropDatabase("shop") + "\n" + PostgreSQLSQL.dropRole("shop")).code == 0)
        let recreate = try runTool("/bin/sh", [script, "restore", dump])
        #expect(recreate.code == 0, "\(recreate.output)")
        #expect(try countInShop() == "1")
        #expect(PostgreSQLSQL.rows(try sql(PostgreSQLSQL.listDatabases).stdout).contains { $0.first == "shop" && $0.last == "shop" })

        // Files outside the backups folder aren't restored.
        #expect(try runTool("/bin/sh", [script, "restore", "/etc/hosts"]).code != 0)
    }
}

struct ValkeyTests {
    @Test func configAndStatus() throws {
        var settings = ValkeySettings()
        try settings.validate()
        let local = ValkeyConfigRenderer.render(settings, password: "abc")
        #expect(local.contains("bind 127.0.0.1 -::1"))
        #expect(local.contains("requirepass \"abc\""))
        #expect(local.contains("protected-mode yes"))
        settings.allowOtherConnections = true
        settings.saveToDisk = false
        let open = ValkeyConfigRenderer.render(settings, password: "abc")
        #expect(open.contains("bind * -::*") && open.contains("save \"\""))

        try ValkeySettings.validate(password: String(repeating: "aB3", count: 8))
        #expect(throws: (any Error).self) { try ValkeySettings.validate(password: "short") }
        #expect(throws: (any Error).self) { try ValkeySettings.validate(password: "has\"quote" + String(repeating: "a", count: 16)) }

        let status = ValkeyStatus.parse("# Server\r\nvalkey_version:8.1.1\r\nuptime_in_seconds:42\r\n# Clients\r\nconnected_clients:3\r\nused_memory_human:1.02M\r\n# Keyspace\r\ndb0:keys=5,expires=0,avg_ttl=0\r\ndb2:keys=2,expires=1,avg_ttl=9\r\n")
        #expect(status == ValkeyStatus(version: "8.1.1", clients: 3, memory: "1.02M", uptimeSeconds: 42, keys: 7))
    }

    /// The real server from Homebrew: a bad setting is rejected at once, and a good configuration
    /// needs the password.
    @Test(.timeLimit(.minutes(1)))
    func installedValkeyNeedsItsPassword() async throws {
        guard let server = installed(["/opt/homebrew/opt/valkey/bin/valkey-server", "/usr/local/opt/valkey/bin/valkey-server"]) else { return }
        let cli = (server as NSString).deletingLastPathComponent + "/valkey-cli"
        let root = try scratchFolder("valkey")
        defer { try? FileManager.default.removeItem(atPath: root) }
        var settings = ValkeySettings()
        settings.port = AppRecipes.freePort(excluding: [])
        let password = String(repeating: "Xy7", count: 8)

        // As MacServ's check: a broken file stops Valkey straight away.
        try Data((ValkeyConfigRenderer.render(settings, password: password, dataDirectory: root) + "maxmemory-policy nonsense\n").utf8)
            .write(to: URL(fileURLWithPath: root + "/broken.conf"))
        let broken = try runTool(server, [root + "/broken.conf", "--port", "0", "--save", ""])
        #expect(broken.code != 0 && broken.output.contains("FATAL CONFIG FILE ERROR"), "\(broken.output)")

        try Data(ValkeyConfigRenderer.render(settings, password: password, dataDirectory: root).utf8).write(to: URL(fileURLWithPath: root + "/valkey.conf"))
        // …and a good one keeps running with the check's arguments.
        let checking = Process()
        checking.executableURL = URL(fileURLWithPath: server)
        checking.arguments = [root + "/valkey.conf", "--port", "0", "--unixsocket", root + "/check.sock", "--save", ""]
        checking.standardOutput = FileHandle.nullDevice
        checking.standardError = FileHandle.nullDevice
        try checking.run()
        try await Task.sleep(for: .seconds(1))
        #expect(checking.isRunning)
        await ProcessRunner.stop(checking, signal: SIGKILL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: server)
        process.arguments = [root + "/valkey.conf"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { ProcessRunner.stopBlocking(process, signal: SIGKILL) }

        var pong = false
        for _ in 0..<40 where !pong {
            pong = try runTool(cli, ["-p", "\(settings.port)", "PING"], environment: ["REDISCLI_AUTH": password]).stdout.contains("PONG")
            if !pong { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(pong)
        #expect(try runTool(cli, ["-p", "\(settings.port)", "PING"], environment: ["REDISCLI_AUTH": "wrong"]).stdout.contains("PONG") == false)
        _ = try runTool(cli, ["-p", "\(settings.port)", "SET", "k", "v"], environment: ["REDISCLI_AUTH": password])
        let info = try runTool(cli, ["-p", "\(settings.port)", "INFO"], environment: ["REDISCLI_AUTH": password])
        let status = ValkeyStatus.parse(info.stdout)
        #expect(!status.version.isEmpty && status.keys == 1 && status.clients >= 1, "\(status)")
    }
}
