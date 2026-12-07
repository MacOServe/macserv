import Foundation
import Yams

/// Turns a docker-compose.yml into a draft app profile, for you to check before saving.
///
/// MacServ runs one container per app, and gives apps this Mac's PostgreSQL and Valkey instead
/// of their own. So the importer picks the app's service (the one that publishes a port), treats
/// PostgreSQL and Redis/Valkey services as needs, and notes anything else it can't carry over.
enum ComposeImporter {
    struct Draft {
        var profile: AppProfile
        /// What didn't carry over, or needs checking.
        var notes: [String]
    }

    static let postgresImages = ["postgres", "postgis", "pgvector", "immich-app/postgres", "bitnami/postgresql"]
    static let valkeyImages = ["redis", "valkey", "keydb", "bitnami/redis"]

    /// Compose settings with no equivalent in a profile, and what that means for the app.
    static let unsupportedSettings: KeyValuePairs<String, String> = [
        "command": "the image's own command is used. If the app needs these arguments, it may not start.",
        "entrypoint": "the image's own entrypoint is used. If the app needs this one, it may not start.",
        "user": "the container runs as the image's own user, which may not be able to write to its volumes.",
        "working_dir": "the image's own working folder is used.",
        "extra_hosts": "containers can't be given extra /etc/hosts entries. Use a {{placeholder}} address in the environment instead.",
        "network_mode": "each app has its own network address; it can't share this Mac's or another container's.",
        "privileged": "containers can't be given extra privileges.",
        "cap_add": "containers can't be given extra capabilities.",
        "devices": "this Mac's devices can't be passed to a container.",
        "tmpfs": "use a volume instead if the app needs a writable folder there.",
        "sysctls": "kernel settings can't be changed for one container.",
        "healthcheck": "use the profile's ready check if the app takes a while to start.",
        "secrets": "compose secrets files aren't read. Use the profile's secrets and {{secret.NAME}} instead.",
        "configs": "compose config files aren't read. Mount a folder instead, or set values in environment.",
    ]

    static func draft(fromCompose text: String, id suggestedID: String? = nil) throws -> Draft {
        guard let root = try Yams.load(yaml: text) as? [String: Any], let services = root["services"] as? [String: Any], !services.isEmpty else {
            throw MacServError("This doesn't look like a docker-compose.yml: it has no services.")
        }
        var notes: [String] = []
        var needs: [String] = []
        var serviceKinds: [String: String] = [:]   // service name → postgresql / valkey
        var candidates: [(name: String, service: [String: Any])] = []
        for (name, value) in services.sorted(by: { $0.key < $1.key }) {
            guard let service = value as? [String: Any] else { continue }
            let image = (service["image"] as? String ?? "").lowercased()
            let base = imageBase(image)
            if postgresImages.contains(where: { base.hasSuffix($0) }) {
                serviceKinds[name] = "postgresql"
                if !needs.contains("postgresql") { needs.append("postgresql") }
                notes.append("“\(name)” (\(image)) is a PostgreSQL database: the app uses this Mac's PostgreSQL instead, with its own database. Check the environment uses the {{postgres.…}} values.")
            } else if valkeyImages.contains(where: { base.hasSuffix($0) }) {
                serviceKinds[name] = "valkey"
                if !needs.contains("valkey") { needs.append("valkey") }
                notes.append("“\(name)” (\(image)) is Redis or Valkey: the app uses this Mac's Valkey instead. Check the environment uses the {{valkey.…}} values.")
            } else {
                candidates.append((name, service))
            }
        }
        guard !candidates.isEmpty else { throw MacServError("Every service in this file is a database; there's no app to import.") }
        // The app: the service that publishes a port (or the only one left).
        let published = candidates.filter { !ports(of: $0.service).isEmpty }
        guard let app = published.first ?? (candidates.count == 1 ? candidates.first : nil) else {
            throw MacServError("Couldn't tell which service is the app: none of \(candidates.map(\.name).joined(separator: ", ")) publishes a port.")
        }
        for other in candidates where other.name != app.name {
            notes.append("“\(other.name)” (\(other.service["image"] as? String ?? "built from source")) isn't included: MacServ runs one container per app.")
        }
        let service = app.service
        guard let image = service["image"] as? String, !image.isEmpty else {
            throw MacServError("“\(app.name)” is built from source (build:), not an image MacServ can download.")
        }
        if service["build"] != nil { notes.append("“\(app.name)” also has build: settings, which are ignored; the image is downloaded.") }
        let port = ports(of: service).first ?? 80
        if ports(of: service).isEmpty { notes.append("“\(app.name)” publishes no port, so port 80 is assumed. Set container.port to the port it listens on.") }
        if ports(of: service).count > 1 { notes.append("Only port \(port) is used: the website passes requests to one port.") }

        // Volumes and folders.
        var volumes: [AppProfile.Path] = []
        var folders: [AppProfile.Path] = []
        for entry in service["volumes"] as? [Any] ?? [] {
            guard let (source, target) = mount(entry), PathPolicy.isCleanAbsolutePath(target) else { continue }
            if target.hasPrefix("/etc/localtime") || target.hasPrefix("/etc/timezone") || source.hasPrefix("/var/run/docker.sock") {
                if source.contains("docker.sock") { notes.append("The Docker socket isn't available, so \(target) is left out.") }
                continue
            }
            if source.hasPrefix(".") || source.hasPrefix("/") || source.hasPrefix("~") {
                let name = (source as NSString).lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                folders.append(.init(name: String(name.prefix(40)), path: target))
            } else {
                let name = String(source.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(30))
                volumes.append(.init(name: name.isEmpty ? "data" : name, path: target))
            }
        }
        if volumes.isEmpty && folders.isEmpty { notes.append("It keeps no data in volumes: anything it saves is lost when it's updated. Add a volume if it needs one.") }
        if !folders.isEmpty { notes.append("Folders from the compose file become folders under /Users/Shared/Apps/<address> on this Mac.") }

        // Environment: database and cache addresses become this Mac's.
        var environment: [String: String] = [:]
        let interpolation = try NSRegularExpression(pattern: #"\$\{?([A-Za-z_][A-Za-z0-9_]*)[^}]*\}?"#)
        for (key, value) in environmentPairs(service["environment"]) {
            var value = value
            for (name, kind) in serviceKinds {
                if value == name { value = kind == "postgresql" ? "{{postgres.host}}" : "{{valkey.host}}" }
                value = value.replacingOccurrences(of: "@\(name):", with: kind == "postgresql" ? "@{{postgres.host}}:" : "@{{valkey.host}}:")
                value = value.replacingOccurrences(of: "//\(name):", with: kind == "postgresql" ? "//{{postgres.host}}:" : "//{{valkey.host}}:")
            }
            if interpolation.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil {
                notes.append("\(key) uses \(value), a value from a .env file: replace it with a real value or a {{placeholder}}.")
            }
            environment[key] = value
        }
        if service["env_file"] != nil { notes.append("Its env_file isn't read: copy the variables it needs into environment.") }
        // Settings a profile can't express: say so, rather than leave them out silently, so an app
        // that depends on one doesn't import cleanly and then fail.
        for (key, reason) in unsupportedSettings where service[key] != nil {
            notes.append("Its \(key): setting isn't carried over: \(reason)")
        }

        let id = suggestedID ?? String(imageBase(image).split(separator: "/").last ?? "app").lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        var profile = AppProfile(
            schema: AppProfile.schemaVersion, id: String(id.prefix(31)), name: app.name.capitalized, summary: "Imported from docker-compose.yml.",
            symbol: "shippingbox", addressPrompt: nil, needsHTTPS: nil, fields: nil, nextSteps: nil, healthPath: "/",
            container: .init(image: image, port: port, memoryMB: memory(of: service), cpus: nil,
                             volumes: volumes.isEmpty ? nil : volumes, folders: folders.isEmpty ? nil : folders,
                             needs: needs.isEmpty ? nil : needs, postgresExtensions: nil, postgresExtensionFormula: nil, secrets: nil,
                             shownSecret: nil, setupOnly: nil, ready: nil, afterStart: nil, environment: environment.isEmpty ? nil : environment))
        if profile.id.count < 2 || profile.id.first?.isLetter != true { profile.id = "app-" + profile.id }
        return Draft(profile: profile, notes: notes)
    }

    // MARK: - Pieces of a compose file

    static func imageBase(_ image: String) -> String {
        var base = image.split(separator: "@").first.map(String.init) ?? image
        if let colon = base.lastIndex(of: ":"), !base[colon...].contains("/") { base = String(base[..<colon]) }
        for registry in ["docker.io/library/", "docker.io/", "index.docker.io/"] where base.hasPrefix(registry) { base = String(base.dropFirst(registry.count)) }
        return base
    }

    /// Container ports it publishes ("8080:80" → 80; long syntax: target).
    static func ports(of service: [String: Any]) -> [Int] {
        (service["ports"] as? [Any] ?? []).compactMap { entry in
            if let map = entry as? [String: Any] { return (map["target"] as? Int) ?? Int("\(map["target"] ?? "")") }
            let text = "\(entry)".split(separator: "/").first.map(String.init) ?? ""
            return Int(text.split(separator: ":").last.map(String.init) ?? "")
        }
    }

    static func mount(_ entry: Any) -> (String, String)? {
        if let map = entry as? [String: Any], let target = map["target"] as? String {
            return ((map["source"] as? String) ?? "", target)
        }
        let parts = "\(entry)".split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        return (parts[0], parts[1])
    }

    static func environmentPairs(_ value: Any?) -> [(String, String)] {
        if let map = value as? [String: Any] {
            return map.map { ($0.key, $0.value is NSNull ? "" : "\($0.value)") }.sorted { $0.0 < $1.0 }
        }
        return (value as? [Any] ?? []).compactMap { item in
            let text = "\(item)"
            guard let equals = text.firstIndex(of: "=") else { return (text, "") }
            return (String(text[..<equals]), String(text[text.index(after: equals)...]))
        }
    }

    /// mem_limit or deploy.resources.limits.memory, in MB (256 to 16384).
    static func memory(of service: [String: Any]) -> Int? {
        let deploy = ((service["deploy"] as? [String: Any])?["resources"] as? [String: Any])?["limits"] as? [String: Any]
        guard let raw = (service["mem_limit"] ?? deploy?["memory"]).map({ "\($0)".lowercased() }) else { return nil }
        let digits = Double(raw.prefix { $0.isNumber || $0 == "." }) ?? 0
        let unit = raw.drop { $0.isNumber || $0 == "." }.first
        let mb: Double = switch unit {
        case "g": digits * 1024
        case "m": digits
        case "k": digits / 1024
        default: digits / 1_048_576
        }
        return mb > 0 ? min(max(Int(mb), 256), 16384) : nil
    }
}
