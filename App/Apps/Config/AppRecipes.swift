import Darwin
import Foundation

/// What each app needs, worked out without side effects so it can be tested: container
/// descriptions, configuration files and version choices.
enum AppRecipes {
    // MARK: - Containers

    /// Services on this Mac a container app uses, reached from the container network.
    enum Need: Sendable { case postgresql, valkey }

    /// What a container's environment is made from.
    struct ContainerServices: Sendable {
        /// The website's address (https://… or http://…).
        var siteURL = ""
        var request = AppRequest()
        /// This Mac, as containers see it.
        var host = PostgreSQLConfigRenderer.containerGateway
        /// Its own PostgreSQL database, owned by a role of the same name.
        var database: (name: String, password: String, port: Int)?
        /// Valkey's password and port, and the numbered database (0–15) the app keeps its keys in.
        var valkey: (password: String, port: Int, database: Int)?
        /// Random values the recipe asked for, by name.
        var secrets: [String: String] = [:]
        /// The app's folder on this Mac, for recipes that keep files in folders (/Users/Shared/Apps/<address>).
        var folder = ""
        /// This Mac's time zone, such as Europe/London.
        var timeZone = TimeZone.current.identifier

        var postgresURL: String {
            guard let database else { return "" }
            return "postgresql://\(database.name):\(database.password)@\(host):\(database.port)/\(database.name)"
        }
        var valkeyURL: String {
            guard let valkey else { return "" }
            return "redis://:\(valkey.password)@\(host):\(valkey.port)/\(valkey.database)"
        }
    }

    struct ContainerRecipe: Sendable {
        let image: String
        let containerPort: Int
        /// Volume name suffix → path in the container. The first holds its main data.
        let volumes: [(suffix: String, path: String)]
        let memoryMB: Int
        let environment: @Sendable (ContainerServices) -> [String: String]
        /// Variables only needed for the first start (such as an initial password), removed after.
        var setupOnlyVariables: [String] = []
        /// A page that says when the app has finished setting itself up.
        var ready: (path: String, contains: String, seconds: Int)?
        var needs: [Need] = []
        /// Random values to make for it (letters and numbers, so they're safe in URLs), such as a secret key.
        var secrets: [String] = []
        /// A secret to show once when it's installed (one you'll need elsewhere).
        var shownSecret: String?
        var cpus = 2
        /// PostgreSQL extensions made in its database by your administrator role (some need a
        /// superuser to create), and the Homebrew package that provides any that aren't built in.
        var postgresExtensions: [String] = []
        var postgresExtensionFormula: String?
        /// Folders on this Mac (under the app's folder; "" is the folder itself) → path in the
        /// container. For data that's big or that you'll want to see, such as photos. Kept when
        /// the app is removed.
        var folders: [(name: String, path: String, readOnly: Bool)] = []
        /// A step MacServ runs after the first start ("immich": make the administrator through its API).
        var afterStart: String?
        /// A value to find in its log after the first start and show once.
        var logValue: (label: String, pattern: String, seconds: Int)?
    }

    /// Container apps' recipes, from their profiles.
    static var containers: [String: ContainerRecipe] {
        Dictionary(uniqueKeysWithValues: ProfileCatalog.shared.all.map { ($0.profile.id, $0.profile.recipe) })
    }

    /// The app's ID, or with a number if a container already has that name. Its volumes and its
    /// PostgreSQL database are named after it, so a reinstall finds its data again.
    static func containerName(appID: String, others: [ManagedContainer]) -> String {
        let names = Set(others.map(\.name))
        var name = appID
        var counter = 2
        while names.contains(name) { name = "\(appID)\(counter)"; counter += 1 }
        return name
    }

    /// "app_paperless": the PostgreSQL database (and role) for a container app.
    static func databaseName(containerName: String) -> String {
        "app_" + containerName.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// The container for an app: its data in volumes, its port reachable from this Mac only
    /// (the website passes requests on), and kept running.
    static func container(appID: String, name chosenName: String? = nil, recipe: ContainerRecipe, siteURL: String, request: AppRequest,
                          others: [ManagedContainer], excludingPorts: Set<Int>, services: ContainerServices = ContainerServices()) -> ManagedContainer {
        var container = ManagedContainer()
        let name = chosenName ?? containerName(appID: appID, others: others)
        container.name = name
        container.image = recipe.image
        container.memoryMB = recipe.memoryMB
        container.cpus = recipe.cpus
        container.keepRunning = true
        var port = ManagedContainer.Port()
        port.containerPort = recipe.containerPort
        // Not one MacServ uses, nor one something else on the Mac is listening on.
        port.hostPort = freePort(excluding: excludingPorts.union(others.flatMap { $0.ports.map(\.hostPort) }))
        port.access = .thisMac
        container.ports = [port]
        container.mounts = recipe.volumes.map { ManagedContainer.Mount(kind: .volume, volumeName: "\(name)-\($0.suffix)", containerPath: $0.path) }
            + recipe.folders.map { folder in
                // A folder chosen in the installer, or one inside the app's own folder.
                let chosen = request.folders[folder.name]
                return ManagedContainer.Mount(kind: .folder, hostPath: chosen ?? folderPath(services.folder, folder.name),
                                              containerPath: folder.path, readOnly: chosen != nil && folder.readOnly, chosen: chosen != nil)
            }
        var services = services
        services.siteURL = siteURL
        services.request = request
        container.environment = recipe.environment(services).sorted { $0.key < $1.key }.map { ManagedContainer.Variable(name: $0.key, value: $0.value) }
        return container
    }

    static func folderPath(_ base: String, _ name: String) -> String { name.isEmpty ? base : base + "/" + name }

    /// The first group of `pattern` in a log (the newest match), such as a first-run password.
    static func logValue(_ pattern: String, in log: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        // Line by line from the end, each line cut short, so a pattern that backtracks badly
        // (profiles can come from anyone) only ever sees short text.
        for line in log.suffix(65_536).split(whereSeparator: \.isNewline).reversed() {
            let text = String(line.prefix(500))
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let value = text[range].trimmingCharacters(in: .whitespaces)
            return value.isEmpty || value.count > 200 ? nil : value
        }
        return nil
    }

    /// The same, away from the main thread and given up after a few seconds (a runaway
    /// pattern is left to finish on its own; the installer doesn't wait for it).
    static func logValueInBackground(_ pattern: String, in log: String) async -> String? {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<String?, Never>?
            init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
            func resume(_ value: String?) {
                lock.lock()
                let waiting = continuation
                continuation = nil
                lock.unlock()
                waiting?.resume(returning: value)
            }
        }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            Task.detached(priority: .utility) { once.resume(logValue(pattern, in: log)) }
            Task.detached { try? await Task.sleep(for: .seconds(5)); once.resume(nil) }
        }
    }

    /// SQL that creates extensions in an app's database, run in that database.
    static func createExtensions(_ names: [String]) -> String {
        names.filter { $0.range(of: #"^[a-z][a-z0-9_-]{0,62}$"#, options: .regularExpression) != nil }
            .map { "CREATE EXTENSION IF NOT EXISTS \"\($0)\" CASCADE;" }.joined(separator: "\n")
    }

    /// The installer's steps, as shown while it works.
    static func stepTitles(for definition: AppDefinition) -> [String] {
        let check = "Check what \(definition.name) needs"
        let address = "Set up its address"
        let website = "Create the website"
        switch definition.id {
        case "forgejo", "sftpgo":
            return [check, address, "Create its account and settings", "Start \(definition.name)", website]
        #if DNS_SERVER
        case "adguard":
            return [check, address, "Download AdGuard Home and check its signature", "Start AdGuard Home", website]
        #endif
        case "jellyfin":
            return [check, address, "Start Jellyfin", website]
        default:
            let recipe = AppRecipes.containers[definition.id]
            let services = recipe.map { serviceNames($0.needs) } ?? ""
            return [check, address] + (services.isEmpty ? [] : ["Set up \(services) for it"])
                + ["Download and start its container", recipe?.ready != nil ? "Wait for it to set itself up" : "Wait for it to start", website]
        }
    }

    static func serviceNames(_ needs: [Need]) -> String {
        needs.map { $0 == .postgresql ? "PostgreSQL" : "Valkey" }.joined(separator: " and ")
    }

    // MARK: - SFTPGo

    /// The port people connect to with SFTP (from the network, unlike the website's port).
    static let sftpPort = 2022

    /// SFTPGo's settings: SFTP on every network address, its web pages on this Mac only (the
    /// website passes requests on), its database and people's files in its folder. Other
    /// settings keep SFTPGo's defaults.
    static func sftpgoConfig(homebrewPrefix: String, workPath: String, httpPort: Int, sftpPort: Int = sftpPort) -> String {
        let share = "\(homebrewPrefix)/opt/sftpgo/share/sftpgo"
        let config: [String: Any] = [
            "sftpd": ["bindings": [["port": sftpPort, "address": ""]]],
            "ftpd": ["bindings": [[String: Any]]()],
            "webdavd": ["bindings": [[String: Any]]()],
            "httpd": [
                "templates_path": "\(share)/templates", "static_files_path": "\(share)/static", "openapi_path": "\(share)/openapi",
                "bindings": [["port": httpPort, "address": "127.0.0.1", "enable_web_admin": true, "enable_web_client": true,
                              "enable_rest_api": true, "proxy_allowed": ["127.0.0.1"], "client_ip_proxy_header": "X-Forwarded-For"]],
            ],
            "data_provider": ["driver": "sqlite", "name": "\(workPath)/sftpgo.db", "users_base_dir": "\(workPath)/users",
                              "create_default_admin": false],
            "telemetry": ["bind_port": 0],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// For curl's --config on standard input, so a password isn't on a command line.
    static func curlConfigUser(_ user: String, _ password: String) -> String {
        let value = (user + ":" + password).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "user = \"\(value)\"\n"
    }

    // MARK: - Ports

    /// True if nothing is listening on the port on this Mac's loopback address.
    static func isPortFree(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }

    /// A port from 20000 up that nothing uses or has reserved.
    static func freePort(excluding: Set<Int>) -> Int {
        (20_000...65_000).first { !excluding.contains($0) && isPortFree($0) } ?? 20_000
    }

    // MARK: - Forgejo

    struct ForgejoSettings: Sendable {
        var domain: String
        var rootURL: String
        var port: Int
        var workPath: String
        var runUser: String
        var secretKey: String
        var internalToken: String
        var jwtSecret: String
        var lfsJWTSecret: String
    }

    /// app.ini: SQLite, listening on this Mac only, HTTPS clones through the website (no SSH),
    /// sign-ups off (the administrator invites people).
    static func forgejoConfig(_ s: ForgejoSettings) -> String {
        """
        ; Written by MacServ. Forgejo's settings: https://forgejo.org/docs/latest/admin/config-cheat-sheet/
        APP_NAME = Forgejo
        RUN_USER = \(s.runUser)
        RUN_MODE = prod
        WORK_PATH = \(s.workPath)

        [server]
        PROTOCOL = http
        HTTP_ADDR = 127.0.0.1
        HTTP_PORT = \(s.port)
        DOMAIN = \(s.domain)
        ROOT_URL = \(s.rootURL)
        DISABLE_SSH = true
        START_SSH_SERVER = false
        OFFLINE_MODE = true
        APP_DATA_PATH = \(s.workPath)/data
        LFS_START_SERVER = true
        LFS_JWT_SECRET = \(s.lfsJWTSecret)

        [database]
        DB_TYPE = sqlite3
        PATH = \(s.workPath)/data/forgejo.db

        [repository]
        ROOT = \(s.workPath)/repositories

        [security]
        INSTALL_LOCK = true
        SECRET_KEY = \(s.secretKey)
        INTERNAL_TOKEN = \(s.internalToken)

        [oauth2]
        JWT_SECRET = \(s.jwtSecret)

        [service]
        DISABLE_REGISTRATION = true

        [log]
        MODE = console
        LEVEL = Info
        ROOT_PATH = \(s.workPath)/log

        """
    }

    /// The password from `forgejo admin user create --random-password` output.
    static func forgejoGeneratedPassword(_ output: String) -> String? {
        guard let start = output.range(of: "generated random password is '") else { return nil }
        let rest = output[start.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        let password = String(rest[..<end])
        return password.isEmpty ? nil : password
    }
}
