import Foundation
import Yams

/// An app profile: a YAML file describing a container app MacServ can install. MacServ comes
/// with profiles for its own container apps; more can come from the profiles repository, or be
/// made from a docker-compose.yml. Profiles are declarative: they name an image and its
/// settings, and can't run anything on this Mac.
///
/// Values in `environment` can use these placeholders, filled in when the app is installed:
///
///     {{site.url}}          https://photos.example.com
///     {{site.domain}}       photos.example.com
///     {{site.scheme}}       https or http
///     {{site.https}}        true or false
///     {{admin.user}} {{admin.email}} {{admin.password}}
///     {{postgres.url}} {{postgres.host}} {{postgres.port}} {{postgres.database}} {{postgres.user}} {{postgres.password}}
///     {{valkey.url}} {{valkey.host}} {{valkey.port}} {{valkey.password}} {{valkey.database}}
///     {{secret.NAME}}       a random value for each name listed in `secrets`
///     {{mac.host}}          this Mac, as containers see it
///     {{mac.timezone}}      this Mac's time zone, such as Europe/London
struct AppProfile: Codable, Equatable, Sendable {
    static let schemaVersion = 1

    var schema: Int
    var id: String
    /// Goes up with each change. When MacServ comes with a profile and the profiles repository
    /// has the same app with a higher version, the repository's is used (see ProfileCatalog).
    var version: Int?
    var name: String
    var summary: String
    /// An SF Symbol name.
    var symbol: String?
    var addressPrompt: String?
    var needsHTTPS: Bool?
    /// admin_user, admin_email, admin_password.
    var fields: [String]?
    var nextSteps: String?
    var healthPath: String?
    var container: Container

    struct Container: Codable, Equatable, Sendable {
        var image: String
        var port: Int
        var memoryMB: Int?
        var cpus: Int?
        var volumes: [Path]?
        /// Folders on this Mac, under the app's folder (/Users/Shared/Apps/<address>); "" is the folder itself.
        var folders: [Path]?
        /// postgresql, valkey.
        var needs: [String]?
        var postgresExtensions: [String]?
        var postgresExtensionFormula: String?
        var secrets: [String]?
        var shownSecret: String?
        /// Variables only needed for the first start (such as the first administrator's password).
        var setupOnly: [String]?
        var ready: Ready?
        /// A step MacServ runs after the first start, for apps that need one. Only MacServ's own
        /// (currently "immich"); profiles from elsewhere can't add new ones.
        var afterStart: String?
        /// A value to find in the app's log after its first start and show once (such as a
        /// first-run password the app makes up itself).
        var logValue: LogValue?
        var environment: [String: String]?

        enum CodingKeys: String, CodingKey {
            case image, port, volumes, folders, needs, secrets, ready, environment, cpus
            case memoryMB = "memory_mb", postgresExtensions = "postgres_extensions", postgresExtensionFormula = "postgres_extension_formula"
            case shownSecret = "shown_secret", setupOnly = "setup_only", afterStart = "after_start", logValue = "log_value"
        }
    }

    struct Path: Codable, Equatable, Sendable {
        var name: String
        var path: String
        /// Folders only: the installer offers to use a folder you already have (such as a
        /// library of books), labelled with this. Without one, it's the app's own folder.
        var choose: String? = nil
        /// Folders only: the app can read the folder but not change it.
        var readOnly: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case name, path, choose
            case readOnly = "read_only"
        }
    }

    struct LogValue: Codable, Equatable, Sendable {
        /// What it is, such as "Temporary password".
        var label: String
        /// A regular expression whose first group is the value.
        var pattern: String
        /// How long to look for it after the app answers (default 60).
        var seconds: Int?
    }

    struct Ready: Codable, Equatable, Sendable {
        var path: String
        var contains: String
        var seconds: Int?
    }

    enum CodingKeys: String, CodingKey {
        case schema, id, version, name, summary, symbol, fields, container
        case addressPrompt = "address_prompt", needsHTTPS = "needs_https", nextSteps = "next_steps", healthPath = "health_path"
    }

    // MARK: - Reading and writing

    static func decode(_ text: String) throws -> AppProfile {
        let profile: AppProfile
        do {
            profile = try YAMLDecoder().decode(AppProfile.self, from: text)
        } catch {
            throw MacServError("This isn't an app profile MacServ can read: \(error.localizedDescription)")
        }
        try profile.validate()
        return profile
    }

    func encoded() throws -> String { try YAMLEncoder().encode(self) }

    // MARK: - Checking

    static let knownFields = ["admin_user", "admin_email", "admin_password"]
    static let knownNeeds = ["postgresql", "valkey"]
    static let knownAfterStart = ["immich"]
    static let builtInIDs: Set<String> = ["wordpress", "mediawiki", "forgejo", "sftpgo", "adguard", "jellyfin"]

    func validate() throws {
        func fail(_ message: String) -> MacServError { MacServError("App profile “\(id)”: \(message)") }
        guard schema == Self.schemaVersion else { throw fail("it's for a different version of MacServ (schema \(schema)).") }
        guard id.range(of: #"^[a-z][a-z0-9-]{1,30}$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(id)” isn't a valid app id: use 2–31 lower-case letters, numbers and dashes, starting with a letter.")
        }
        guard !Self.builtInIDs.contains(id) else { throw fail("that id belongs to an app built into MacServ.") }
        if let version, !(1...1_000_000).contains(version) { throw fail("version must be a whole number from 1 up.") }
        guard (1...60).contains(name.count), (1...300).contains(summary.count), !(name + summary).contains(where: \.isNewline) else {
            throw fail("give it a name (up to 60 characters) and a one-line summary (up to 300).")
        }
        if let nextSteps, nextSteps.count > 2000 { throw fail("next_steps is too long (2000 characters at most).") }
        if let symbol, symbol.range(of: #"^[a-z0-9.]{1,60}$"#, options: .regularExpression) == nil { throw fail("“\(symbol)” isn't an SF Symbol name.") }
        if let addressPrompt, !WebSite.isHostName(addressPrompt) { throw fail("address_prompt should be an address, such as app.example.com.") }
        for field in fields ?? [] where !Self.knownFields.contains(field) { throw fail("unknown field “\(field)” (use \(Self.knownFields.joined(separator: ", ")))." ) }
        if let healthPath { try Self.checkURLPath(healthPath, fail) }

        let c = container
        guard c.image.range(of: #"^[a-z0-9][a-z0-9._/-]{0,200}(:[A-Za-z0-9._-]{1,128})?(@sha256:[a-f0-9]{64})?$"#, options: .regularExpression) != nil else {
            throw fail("“\(c.image)” isn't a container image name, such as docker.io/library/nginx:latest.")
        }
        guard (1...65535).contains(c.port) else { throw fail("port must be the port the app listens on inside its container.") }
        if let memory = c.memoryMB, !(256...16384).contains(memory) { throw fail("memory_mb must be 256 to 16384.") }
        if let cpus = c.cpus, !(1...16).contains(cpus) { throw fail("cpus must be 1 to 16.") }
        var containerPaths = Set<String>()
        for item in (c.volumes ?? []) + (c.folders ?? []) {
            guard PathPolicy.isCleanAbsolutePath(item.path), !item.path.contains(where: { $0 == "," || $0 == "=" || $0.isNewline }) else {
                throw fail("“\(item.path)” isn't a clean path in the container.")
            }
            guard containerPaths.insert(item.path).inserted else { throw fail("“\(item.path)” is used twice.") }
        }
        for volume in c.volumes ?? [] where volume.name.range(of: #"^[a-z0-9][a-z0-9-]{0,30}$"#, options: .regularExpression) == nil {
            throw fail("volume name “\(volume.name)” should be short, lower-case letters, numbers and dashes.")
        }
        for folder in c.folders ?? [] where !(folder.name.isEmpty || folder.name.range(of: #"^[A-Za-z0-9][A-Za-z0-9 _-]{0,40}$"#, options: .regularExpression) != nil) {
            throw fail("folder name “\(folder.name)” should be a simple name (or \"\" for the app's folder itself).")
        }
        var folderNames = Set<String>()
        for folder in c.folders ?? [] where !folder.name.isEmpty {
            guard folderNames.insert(folder.name.lowercased()).inserted else { throw fail("the folder name “\(folder.name)” is used twice.") }
        }
        for volume in c.volumes ?? [] where volume.choose != nil || volume.readOnly != nil {
            throw fail("choose and read_only are for folders, not volumes (\(volume.name)).")
        }
        for folder in c.folders ?? [] {
            if let label = folder.choose {
                guard !folder.name.isEmpty else { throw fail("a folder you can choose needs a name, not \"\".") }
                guard (1...60).contains(label.count), !label.contains(where: \.isNewline) else { throw fail("choose should be a short label, such as Audiobooks.") }
            }
            if folder.readOnly == true, folder.choose == nil { throw fail("read_only is for folders you choose (\(folder.name)).") }
        }
        if let value = c.logValue {
            guard (1...60).contains(value.label.count), !value.label.contains(where: \.isNewline) else { throw fail("log_value.label should be a short label, such as Temporary password.") }
            guard (1...300).contains(value.pattern.count), let regex = try? NSRegularExpression(pattern: value.pattern), regex.numberOfCaptureGroups >= 1 else {
                throw fail("log_value.pattern should be a regular expression with a group for the value, such as \"password: (\\S+)\".")
            }
            if let seconds = value.seconds, !(5...600).contains(seconds) { throw fail("log_value.seconds must be 5 to 600.") }
        }
        for need in c.needs ?? [] where !Self.knownNeeds.contains(need) { throw fail("unknown need “\(need)” (use postgresql or valkey).") }
        if !(c.postgresExtensions ?? []).isEmpty, !(c.needs ?? []).contains("postgresql") { throw fail("postgres_extensions needs postgresql in needs.") }
        for name in c.postgresExtensions ?? [] where name.range(of: #"^[a-z][a-z0-9_-]{0,62}$"#, options: .regularExpression) == nil {
            throw fail("“\(name)” isn't a PostgreSQL extension name.")
        }
        if let formula = c.postgresExtensionFormula, formula != "pgvector" { throw fail("postgres_extension_formula can only be pgvector.") }
        for secret in c.secrets ?? [] where secret.range(of: #"^[a-z][a-z0-9_]{0,30}$"#, options: .regularExpression) == nil {
            throw fail("secret name “\(secret)” should be lower-case letters, numbers and underscores.")
        }
        if let shown = c.shownSecret, !(c.secrets ?? []).contains(shown) { throw fail("shown_secret must be one of its secrets.") }
        if let ready = c.ready {
            try Self.checkURLPath(ready.path, fail)
            guard !ready.contains.isEmpty, ready.contains.count <= 200 else { throw fail("ready.contains should be some text the page shows when it's ready.") }
            if let seconds = ready.seconds, !(10...3600).contains(seconds) { throw fail("ready.seconds must be 10 to 3600.") }
        }
        if let hook = c.afterStart, !Self.knownAfterStart.contains(hook) { throw fail("after_start “\(hook)” isn't one MacServ has.") }
        let environment = c.environment ?? [:]
        for name in c.setupOnly ?? [] where environment[name] == nil { throw fail("setup_only names \(name), which isn't in its environment.") }
        for (key, value) in environment {
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_.]{0,100}$"#, options: .regularExpression) != nil else { throw fail("“\(key)” isn't an environment variable name.") }
            guard !value.contains(where: \.isNewline), value.count <= 4000 else { throw fail("\(key)'s value must be one line.") }
            for placeholder in ProfileTemplate.placeholders(in: value) {
                guard ProfileTemplate.isKnown(placeholder, secrets: c.secrets ?? []) else { throw fail("\(key) uses {{\(placeholder)}}, which MacServ doesn't know.") }
                if placeholder.hasPrefix("postgres."), !(c.needs ?? []).contains("postgresql") { throw fail("\(key) uses PostgreSQL, so add postgresql to needs.") }
                if placeholder.hasPrefix("valkey."), !(c.needs ?? []).contains("valkey") { throw fail("\(key) uses Valkey, so add valkey to needs.") }
                if placeholder.hasPrefix("admin."), !(fields ?? []).contains(placeholder.replacingOccurrences(of: ".", with: "_")) {
                    throw fail("\(key) uses {{\(placeholder)}}, so add \(placeholder.replacingOccurrences(of: ".", with: "_")) to fields.")
                }
            }
        }
    }

    private static func checkURLPath(_ path: String, _ fail: (String) -> MacServError) throws {
        guard path.hasPrefix("/"), path.count <= 300, path.range(of: #"^[A-Za-z0-9._~%/?=&:+-]*$"#, options: .regularExpression) != nil else {
            throw fail("“\(path)” should be a path on the app, such as /health.")
        }
    }

    // MARK: - What MacServ uses

    func definition(source: AppDefinition.Source) -> AppDefinition {
        AppDefinition(id: id, name: name, summary: summary, symbol: symbol ?? "shippingbox", kind: .container, isAvailable: true,
                      fields: (fields ?? []).compactMap { ["admin_user": .adminUser, "admin_email": .adminEmail, "admin_password": .adminPassword][$0] },
                      nextSteps: nextSteps ?? "", needsHTTPS: needsHTTPS ?? false, addressPrompt: addressPrompt ?? "\(id).example.com",
                      controls: .init(healthPath: healthPath ?? "/", updates: .containerImage), source: source,
                      choosableFolders: (container.folders ?? []).compactMap { folder in
                          folder.choose.map { AppDefinition.ChoosableFolder(name: folder.name, label: $0, readOnly: folder.readOnly ?? false) }
                      })
    }

    var recipe: AppRecipes.ContainerRecipe {
        let c = container
        let environment = c.environment ?? [:]
        let secrets = c.secrets ?? []
        return AppRecipes.ContainerRecipe(
            image: c.image, containerPort: c.port, volumes: (c.volumes ?? []).map { ($0.name, $0.path) }, memoryMB: c.memoryMB ?? 1024,
            environment: { services in environment.mapValues { ProfileTemplate.render($0, services: services) } },
            setupOnlyVariables: c.setupOnly ?? [],
            ready: c.ready.map { ($0.path, $0.contains, $0.seconds ?? 300) },
            needs: (c.needs ?? []).compactMap { $0 == "postgresql" ? .postgresql : $0 == "valkey" ? .valkey : nil },
            secrets: secrets, shownSecret: c.shownSecret, cpus: c.cpus ?? 2,
            postgresExtensions: c.postgresExtensions ?? [], postgresExtensionFormula: c.postgresExtensionFormula,
            folders: (c.folders ?? []).map { ($0.name, $0.path, $0.readOnly ?? false) }, afterStart: c.afterStart,
            logValue: c.logValue.map { ($0.label, $0.pattern, $0.seconds ?? 60) })
    }
}

/// Filling in a profile's {{placeholders}}.
enum ProfileTemplate {
    static let fixed: Set<String> = [
        "site.url", "site.domain", "site.scheme", "site.https", "admin.user", "admin.email", "admin.password",
        "postgres.url", "postgres.host", "postgres.port", "postgres.database", "postgres.user", "postgres.password",
        "valkey.url", "valkey.host", "valkey.port", "valkey.password", "valkey.database", "mac.host", "mac.timezone",
    ]

    static func isKnown(_ name: String, secrets: [String]) -> Bool {
        fixed.contains(name) || (name.hasPrefix("secret.") && secrets.contains(String(name.dropFirst(7))))
    }

    static func placeholders(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([a-z0-9_.]+)\s*\}\}"#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }

    static func value(_ name: String, services s: AppRecipes.ContainerServices) -> String {
        switch name {
        case "site.url": s.siteURL
        case "site.domain": s.request.domain
        case "site.scheme": s.siteURL.hasPrefix("https") ? "https" : "http"
        case "site.https": s.siteURL.hasPrefix("https") ? "true" : "false"
        case "admin.user": s.request.adminUser
        case "admin.email": s.request.adminEmail
        case "admin.password": s.request.adminPassword
        case "postgres.url": s.postgresURL
        case "postgres.host", "valkey.host", "mac.host": s.host
        case "postgres.port": "\(s.database?.port ?? 5432)"
        case "postgres.database", "postgres.user": s.database?.name ?? ""
        case "postgres.password": s.database?.password ?? ""
        case "valkey.url": s.valkeyURL
        case "valkey.port": "\(s.valkey?.port ?? 6379)"
        case "valkey.password": s.valkey?.password ?? ""
        case "valkey.database": "\(s.valkey?.database ?? 0)"
        case "mac.timezone": s.timeZone
        default: name.hasPrefix("secret.") ? s.secrets[String(name.dropFirst(7))] ?? "" : ""
        }
    }

    static func render(_ text: String, services: AppRecipes.ContainerServices) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([a-z0-9_.]+)\s*\}\}"#) else { return text }
        var result = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text) else { continue }
            result += text[last..<whole.lowerBound] + value(String(text[inner]), services: services)
            last = whole.upperBound
        }
        return result + text[last...]
    }
}
