import Foundation

/// A container MacServ looks after. Apple's `container` tool runs each one in its own small Linux
/// VM. MacServ keeps this description and (re)creates the container from it, so changing a
/// setting means recreating the container; data belongs in mounted folders.
struct ManagedContainer: Codable, Equatable, Sendable, Identifiable {
    struct Port: Codable, Equatable, Sendable, Identifiable {
        enum Access: String, Codable, CaseIterable, Sendable, Identifiable {
            /// 127.0.0.1 only: for websites that proxy to it, and apps on this Mac.
            case thisMac
            /// Every address of this Mac, so other computers can connect.
            case network
            var id: Self { self }
            var title: String { self == .thisMac ? "This Mac only" : "Other computers too" }
            var hostAddress: String { self == .thisMac ? "127.0.0.1" : "0.0.0.0" }
        }

        var id = UUID()
        var containerPort = 80
        /// Must be 1024 or above: `container` runs as you, and lower ports need root.
        var hostPort = 20_000
        var proto = "tcp"
        var access = Access.thisMac
    }

    /// Storage that outlives the container: a folder on this Mac, or a volume (a disk image
    /// `container` manages, which survives the container being deleted or recreated).
    struct Mount: Codable, Equatable, Sendable, Identifiable {
        enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
            case volume, folder
            var id: Self { self }
            var title: String { self == .volume ? "Volume" : "Folder on this Mac" }
        }

        var id = UUID()
        var kind = Kind.folder
        var hostPath = ""
        var volumeName = ""
        var containerPath = ""
        var readOnly = false
        /// A folder of yours, chosen for an app: never moved to the Trash by Erase Data.
        var chosen = false

        init(id: UUID = UUID(), kind: Kind = .folder, hostPath: String = "", volumeName: String = "",
             containerPath: String = "", readOnly: Bool = false, chosen: Bool = false) {
            self.id = id
            self.kind = kind
            self.hostPath = hostPath
            self.volumeName = volumeName
            self.containerPath = containerPath
            self.readOnly = readOnly
            self.chosen = chosen
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .folder
            hostPath = try c.decodeIfPresent(String.self, forKey: .hostPath) ?? ""
            volumeName = try c.decodeIfPresent(String.self, forKey: .volumeName) ?? ""
            containerPath = try c.decodeIfPresent(String.self, forKey: .containerPath) ?? ""
            readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
            chosen = try c.decodeIfPresent(Bool.self, forKey: .chosen) ?? false
        }

        private enum CodingKeys: String, CodingKey { case id, kind, hostPath, volumeName, containerPath, readOnly, chosen }
    }

    struct Variable: Codable, Equatable, Sendable, Identifiable {
        var id = UUID()
        var name = ""
        var value = ""
    }

    var id = UUID()
    /// Also the container's ID and hostname in `container`.
    var name = ""
    var image = ""
    /// Replaces the image's default command when not empty.
    var arguments: [String] = []
    var ports: [Port] = []
    var mounts: [Mount] = []
    var environment: [Variable] = []
    var network = "default"
    var cpus = 2
    var memoryMB = 1024
    /// MacServ starts it when it launches and starts it again if it stops.
    var keepRunning = true

    // Advanced
    /// Runs an Intel (amd64) image with Rosetta; empty for this Mac's own architecture.
    var intelWithRosetta = false
    /// User (and optionally group) the app runs as, e.g. "1000:1000"; empty for the image's own.
    var user = ""
    /// Folder the app starts in; empty for the image's own.
    var workingDirectory = ""
    /// A small init process that passes on signals and reaps finished child processes.
    var useInit = false
    /// The container's own disk is read-only (only kept data can be written).
    var readOnlyRoot = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ManagedContainer()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        image = try c.decodeIfPresent(String.self, forKey: .image) ?? d.image
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? d.arguments
        ports = try c.decodeIfPresent([Port].self, forKey: .ports) ?? d.ports
        mounts = try c.decodeIfPresent([Mount].self, forKey: .mounts) ?? d.mounts
        environment = try c.decodeIfPresent([Variable].self, forKey: .environment) ?? d.environment
        network = try c.decodeIfPresent(String.self, forKey: .network) ?? d.network
        cpus = try c.decodeIfPresent(Int.self, forKey: .cpus) ?? d.cpus
        memoryMB = try c.decodeIfPresent(Int.self, forKey: .memoryMB) ?? d.memoryMB
        keepRunning = try c.decodeIfPresent(Bool.self, forKey: .keepRunning) ?? d.keepRunning
        intelWithRosetta = try c.decodeIfPresent(Bool.self, forKey: .intelWithRosetta) ?? d.intelWithRosetta
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? d.user
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? d.workingDirectory
        useInit = try c.decodeIfPresent(Bool.self, forKey: .useInit) ?? d.useInit
        readOnlyRoot = try c.decodeIfPresent(Bool.self, forKey: .readOnlyRoot) ?? d.readOnlyRoot
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, image, arguments, ports, mounts, environment, network, cpus, memoryMB, keepRunning
        case intelWithRosetta, user, workingDirectory, useInit, readOnlyRoot
    }

    static let namePattern = #"^[a-z0-9][a-z0-9_.-]{0,62}$"#
    static let imagePattern = #"^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,254}$"#

    /// The label MacServ puts on its containers, holding the ManagedContainer id.
    static let label = "com.macserv.id"

    func validate(otherContainers: [ManagedContainer]) throws {
        guard name.range(of: Self.namePattern, options: .regularExpression) != nil else {
            throw MacServError("Use up to 63 lower-case letters, numbers, dots, dashes and underscores for the name, starting with a letter or number.")
        }
        guard image.range(of: Self.imagePattern, options: .regularExpression) != nil else {
            throw MacServError("Enter an image such as nginx:alpine or ghcr.io/owner/app:1.2.")
        }
        guard (1...64).contains(cpus) else { throw MacServError("Use 1 to 64 CPUs.") }
        guard (128...262_144).contains(memoryMB) else { throw MacServError("Use 128 MB to 256 GB of memory.") }
        try ContainerNetwork.validate(name: network)
        guard !otherContainers.contains(where: { $0.id != id && $0.name == name }) else {
            throw MacServError("There's already a container called \(name).")
        }
        var used = Set<String>()
        let othersPorts = Set(otherContainers.filter { $0.id != id }.flatMap { $0.ports.map { "\($0.hostPort)/\($0.proto)" } })
        for port in ports {
            guard (1...65_535).contains(port.containerPort) else { throw MacServError("Container ports must be 1 to 65535.") }
            guard (1024...65_535).contains(port.hostPort) else {
                throw MacServError("Port \(port.hostPort) on this Mac needs root, which containers don't have. Use 1024 or above, and give the container a proxy website for port 80 or 443.")
            }
            guard ["tcp", "udp"].contains(port.proto) else { throw MacServError("Ports are TCP or UDP.") }
            let key = "\(port.hostPort)/\(port.proto)"
            guard used.insert(key).inserted, !othersPorts.contains(key) else {
                throw MacServError("Port \(port.hostPort) on this Mac is already used by a container.")
            }
        }
        var targets = Set<String>()
        for mount in mounts {
            guard PathPolicy.isCleanAbsolutePath(mount.containerPath),
                  !mount.containerPath.contains(where: { $0 == "," || $0 == "=" || $0.isNewline }) else {
                throw MacServError("Paths in the container must be full paths without commas or equals signs, such as /data.")
            }
            guard targets.insert(mount.containerPath).inserted else {
                throw MacServError("\(mount.containerPath) is used for more than one folder or volume.")
            }
            switch mount.kind {
            case .folder:
                guard PathPolicy.isCleanAbsolutePath(mount.hostPath),
                      !mount.hostPath.contains(where: { $0 == "," || $0 == "=" || $0.isNewline }) else {
                    throw MacServError("Folders on this Mac must be full paths without commas or equals signs, such as /Users/Shared/data.")
                }
            case .volume:
                try ContainerVolume.validate(name: mount.volumeName)
            }
        }
        for variable in environment {
            guard variable.name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                throw MacServError("“\(variable.name)” isn't a valid environment variable name.")
            }
            guard !variable.value.contains(where: \.isNewline) else {
                throw MacServError("The value of \(variable.name) can't contain line breaks.")
            }
        }
        if !user.isEmpty, user.range(of: #"^[A-Za-z0-9_.-]{1,32}(:[A-Za-z0-9_.-]{1,32})?$"#, options: .regularExpression) == nil {
            throw MacServError("Enter a user as a name or number, optionally with a group (1000:1000).")
        }
        if !workingDirectory.isEmpty, !PathPolicy.isCleanAbsolutePath(workingDirectory) {
            throw MacServError("The working folder must be a full path in the container, such as /app.")
        }
        for argument in arguments where argument.contains("\0") {
            throw MacServError("The command contains an invalid character.")
        }
    }

    /// Arguments for `container create`. Environment variables go in a file instead (`envFile`),
    /// so values such as passwords never appear in a process listing.
    func createArguments(envFile: String?) -> [String] {
        var arguments = ["create", "--name", name, "--label", "\(Self.label)=\(id.uuidString)",
                         "--cpus", String(cpus), "--memory", "\(memoryMB)M", "--network", network]
        for port in ports {
            arguments += ["--publish", "\(port.access.hostAddress):\(port.hostPort):\(port.containerPort)/\(port.proto)"]
        }
        for mount in mounts {
            var spec = mount.kind == .volume
                ? "type=volume,source=\(mount.volumeName),target=\(mount.containerPath)"
                : "type=bind,source=\(mount.hostPath),target=\(mount.containerPath)"
            if mount.readOnly { spec += ",readonly" }
            arguments += ["--mount", spec]
        }
        if let envFile { arguments += ["--env-file", envFile] }
        if intelWithRosetta { arguments += ["--arch", "amd64", "--rosetta"] }
        if !user.isEmpty { arguments += ["--user", user] }
        if !workingDirectory.isEmpty { arguments += ["--workdir", workingDirectory] }
        if useInit { arguments.append("--init") }
        if readOnlyRoot { arguments.append("--read-only") }
        arguments.append(image)
        arguments += self.arguments
        return arguments
    }

    var environmentFile: String {
        environment.map { "\($0.name)=\($0.value)" }.joined(separator: "\n") + "\n"
    }

    var volumeNames: [String] { mounts.filter { $0.kind == .volume }.map(\.volumeName) }

    /// Paths where the image keeps data that this container doesn't keep in a volume or folder
    /// (so they'd be lost when the container is recreated). A mount at or above a path covers it.
    func unkeptDataPaths(_ image: ImageDescription) -> [String] {
        image.dataPaths.filter { path in
            !mounts.contains { mount in
                path == mount.containerPath || path.hasPrefix(mount.containerPath.hasSuffix("/") ? mount.containerPath : mount.containerPath + "/")
            }
        }
    }

    /// Adds a volume for each data path the image declares and a port for each port it exposes,
    /// where the container doesn't have them yet. Returns what was added, for telling the user.
    /// Data goes in volumes, or in folders under `storage.folderBase` (named after the container).
    mutating func adopt(_ image: ImageDescription, others: [ManagedContainer], storage: ContainerDefaults = ContainerDefaults()) -> [String] {
        var added: [String] = []
        for path in unkeptDataPaths(image) {
            let base = path.split(separator: "/").last.map(String.init) ?? "data"
            let cleaned = base.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            switch storage.dataKind {
            case .volume:
                var name = "\(self.name)-\(cleaned.isEmpty ? "data" : cleaned)"
                var counter = 2
                while volumeNames.contains(name) { name = "\(self.name)-\(cleaned)-\(counter)"; counter += 1 }
                mounts.append(Mount(kind: .volume, volumeName: name, containerPath: path))
                added.append("a volume for \(path)")
            case .folder:
                var folder = "\(storage.folderBase)/\(self.name)/\(cleaned.isEmpty ? "data" : cleaned)"
                var counter = 2
                while mounts.contains(where: { $0.hostPath == folder }) { folder += "-\(counter)"; counter += 1 }
                mounts.append(Mount(kind: .folder, hostPath: folder, containerPath: path))
                added.append("a folder for \(path)")
            }
        }
        for port in image.ports where !ports.contains(where: { $0.containerPort == port.number && $0.proto == port.proto }) {
            var mapping = Port()
            mapping.containerPort = port.number
            mapping.proto = port.proto
            mapping.hostPort = Self.nextFreePort(after: others + [self])
            ports.append(mapping)
            added.append("port \(port.number)/\(port.proto)")
        }
        return added
    }

    /// The first host port free of MacServ's containers and listed ports, from 20000 up.
    static func nextFreePort(after containers: [ManagedContainer], excluding: Set<Int> = []) -> Int {
        let used = Set(containers.flatMap { $0.ports.map(\.hostPort) }).union(excluding)
        return (20_000...65_000).first { !used.contains($0) } ?? 20_000
    }
}

/// What `container ls --all --format json` says about one container.
struct ContainerState: Equatable, Sendable, Identifiable {
    struct PublishedPort: Equatable, Sendable {
        let hostAddress: String
        let hostPort: Int
        let containerPort: Int
        let proto: String
    }

    let id: String
    let image: String
    let state: String
    /// "192.168.64.3" (without the prefix length).
    let address: String?
    let network: String?
    let ports: [PublishedPort]
    let labels: [String: String]

    var isRunning: Bool { state == "running" }
    var managedID: UUID? { labels[ManagedContainer.label].flatMap(UUID.init) }

    static func parseList(_ data: Data) -> [ContainerState] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let configuration = item["configuration"] as? [String: Any],
                  let id = configuration["id"] as? String ?? item["id"] as? String else { return nil }
            let status = item["status"] as? [String: Any] ?? [:]
            let networks = status["networks"] as? [[String: Any]] ?? []
            let address = (networks.first?["ipv4Address"] as? String).map { String($0.split(separator: "/").first ?? "") }
            let image = (configuration["image"] as? [String: Any])?["reference"] as? String ?? ""
            let ports = (configuration["publishedPorts"] as? [[String: Any]] ?? []).compactMap { port -> PublishedPort? in
                guard let hostPort = port["hostPort"] as? Int, let containerPort = port["containerPort"] as? Int else { return nil }
                return PublishedPort(hostAddress: port["hostAddress"] as? String ?? "", hostPort: hostPort,
                                     containerPort: containerPort, proto: port["proto"] as? String ?? "tcp")
            }
            return ContainerState(id: id, image: image, state: status["state"] as? String ?? "unknown",
                                  address: address, network: networks.first?["network"] as? String,
                                  ports: ports, labels: configuration["labels"] as? [String: String] ?? [:])
        }
    }
}

/// `container stats --format json --no-stream`.
struct ContainerStats: Equatable, Sendable {
    let cpuMicroseconds: Double
    let memoryBytes: Double
    let memoryLimitBytes: Double
    let processes: Int

    static func parse(_ data: Data) -> [String: ContainerStats] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var stats: [String: ContainerStats] = [:]
        for item in list {
            guard let id = item["id"] as? String else { continue }
            stats[id] = ContainerStats(
                cpuMicroseconds: (item["cpuUsageUsec"] as? NSNumber)?.doubleValue ?? 0,
                memoryBytes: (item["memoryUsageBytes"] as? NSNumber)?.doubleValue ?? 0,
                memoryLimitBytes: (item["memoryLimitBytes"] as? NSNumber)?.doubleValue ?? 0,
                processes: (item["numProcesses"] as? NSNumber)?.intValue ?? 0
            )
        }
        return stats
    }
}

/// A `container` network: NAT (containers can reach the internet) or private (host-only:
/// only this Mac and containers on the same network can reach them).
struct ContainerNetwork: Equatable, Sendable, Identifiable {
    let name: String
    let mode: String
    let subnet: String
    let gateway: String
    let isBuiltIn: Bool

    var id: String { name }
    var isPrivate: Bool { mode == "hostOnly" }

    static func validate(name: String) throws {
        guard name.range(of: #"^[a-z0-9][a-z0-9_-]{0,62}$"#, options: .regularExpression) != nil else {
            throw MacServError("Use lower-case letters, numbers, dashes and underscores for a network name.")
        }
    }

    /// "192.168.70.0/24": a private IPv4 range.
    static func validate(subnet: String) throws {
        let parts = subnet.split(separator: "/")
        guard parts.count == 2, let bits = Int(parts[1]), (16...28).contains(bits) else {
            throw MacServError("Enter a subnet such as 192.168.70.0/24.")
        }
        let octets = parts[0].split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            throw MacServError("Enter a subnet such as 192.168.70.0/24.")
        }
        let isPrivate = octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
        guard isPrivate else { throw MacServError("Use a private range: 10.x.x.x, 172.16–31.x.x or 192.168.x.x.") }
    }

    static func parseList(_ data: Data) -> [ContainerNetwork] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let configuration = item["configuration"] as? [String: Any],
                  let name = configuration["name"] as? String ?? item["id"] as? String else { return nil }
            let status = item["status"] as? [String: Any] ?? [:]
            let labels = configuration["labels"] as? [String: String] ?? [:]
            return ContainerNetwork(name: name, mode: configuration["mode"] as? String ?? "nat",
                                    subnet: status["ipv4Subnet"] as? String ?? "", gateway: status["ipv4Gateway"] as? String ?? "",
                                    isBuiltIn: labels["com.apple.container.resource.role"] == "builtin")
        }
    }
}

/// `container` keeps each network's definition in `<app root>/networks/<name>/entity.json`. An
/// unclean shutdown (a power cut, a crash) can leave that file empty or half-written, and then
/// container-apiserver fails every start ("entity already exist") until it's moved away. The
/// built-in `default` network is recreated when the services start; others have to be made again.
enum ContainerNetworkRepair {
    /// Networks whose entity.json is there but isn't readable JSON. Only folders named like a
    /// network are looked at, so anything already set aside (`default.corrupted.bak`) is left alone.
    static func unreadableNetworks(appRoot: String, fileManager: FileManager = .default) -> [String] {
        let folder = appRoot + "/networks"
        let names = (try? fileManager.contentsOfDirectory(atPath: folder)) ?? []
        return names.sorted().filter { name in
            guard (try? ContainerNetwork.validate(name: name)) != nil else { return false }
            let entity = folder + "/" + name + "/entity.json"
            guard let data = fileManager.contents(atPath: entity) else { return false }   // no file: not this problem
            return (try? JSONSerialization.jsonObject(with: data)) == nil
        }
    }

    /// Moves those networks' folders into `quarantine` as `<name>-<date>`, outside `container`'s
    /// own folders so it doesn't trip over them, and kept in case they're wanted. Returns the
    /// names moved. Only call this while the container services are unloaded.
    static func setAside(_ names: [String], appRoot: String, quarantine: String, now: Date = Date(),
                         fileManager: FileManager = .default) throws -> [String] {
        guard !names.isEmpty else { return [] }
        try fileManager.createDirectory(atPath: quarantine, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        var moved: [String] = []
        for name in names {
            try ContainerNetwork.validate(name: name)
            var destination = quarantine + "/\(name)-\(stamp)"
            var n = 2
            while fileManager.fileExists(atPath: destination) { destination = quarantine + "/\(name)-\(stamp)-\(n)"; n += 1 }
            try fileManager.moveItem(atPath: appRoot + "/networks/" + name, toPath: destination)
            moved.append(name)
        }
        return moved
    }
}

/// What an image says about itself: where it keeps data (Dockerfile VOLUME) and which ports it
/// listens on (EXPOSE). Read from the image's OCI config in `container`'s content store, because
/// `container image inspect` leaves these out.
struct ImageDescription: Equatable, Sendable {
    struct Port: Equatable, Sendable {
        let number: Int
        let proto: String
    }

    var dataPaths: [String] = []
    var ports: [Port] = []

    /// `inspectJSON` is `container image inspect`'s output; `blob` reads a sha256 blob by its
    /// hex digest.
    static func parse(inspectJSON: Data, architecture: String = "arm64", blob: (String) -> Data?) -> ImageDescription? {
        guard let parsed = try? JSONSerialization.jsonObject(with: inspectJSON) else { return nil }
        let image = (parsed as? [[String: Any]])?.first ?? (parsed as? [String: Any])
        guard let variants = image?["variants"] as? [[String: Any]] else { return nil }
        let variant = variants.first { ($0["platform"] as? [String: Any])?["architecture"] as? String == architecture } ?? variants.first
        guard let manifestDigest = (variant?["digest"] as? String)?.split(separator: ":").last.map(String.init),
              let manifestData = blob(manifestDigest),
              let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let configDigest = ((manifest["config"] as? [String: Any])?["digest"] as? String)?.split(separator: ":").last.map(String.init),
              let configData = blob(configDigest),
              let config = (try? JSONSerialization.jsonObject(with: configData) as? [String: Any])?["config"] as? [String: Any]
        else { return nil }
        var description = ImageDescription()
        description.dataPaths = ((config["Volumes"] as? [String: Any]) ?? [:]).keys
            .filter { PathPolicy.isCleanAbsolutePath($0) && !$0.contains(",") }.sorted()
        description.ports = ((config["ExposedPorts"] as? [String: Any]) ?? [:]).keys.compactMap { key in
            let parts = key.split(separator: "/")
            guard let number = parts.first.flatMap({ Int($0) }), (1...65_535).contains(number) else { return nil }
            let proto = parts.count > 1 ? String(parts[1]) : "tcp"
            return ["tcp", "udp"].contains(proto) ? Port(number: number, proto: proto) : nil
        }
        .sorted { ($0.number, $0.proto) < ($1.number, $1.proto) }
        return description
    }
}

/// A `container` volume.
struct ContainerVolume: Equatable, Sendable, Identifiable {
    let name: String
    /// The disk image file holding it.
    let source: String
    let labels: [String: String]
    var id: String { name }

    static func validate(name: String) throws {
        guard name.range(of: #"^[a-z0-9][a-z0-9_.-]{0,62}$"#, options: .regularExpression) != nil else {
            throw MacServError("Use lower-case letters, numbers, dots, dashes and underscores for a volume name.")
        }
    }

    static func parseList(_ data: Data) -> [ContainerVolume] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let configuration = item["configuration"] as? [String: Any],
                  let name = configuration["name"] as? String ?? item["id"] as? String else { return nil }
            return ContainerVolume(name: name, source: configuration["source"] as? String ?? "",
                                   labels: configuration["labels"] as? [String: String] ?? [:])
        }
    }
}

/// Containers › Settings: what new containers start with.
struct ContainerDefaults: Codable, Equatable, Sendable {
    var cpus = 2
    var memoryMB = 1024
    /// Where Check Image puts the data an image declares.
    var dataKind = ManagedContainer.Mount.Kind.volume
    /// Folders go in <folderBase>/<container>/<data folder>.
    var folderBase = "/Users/Shared/Containers"
    var keepRunning = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ContainerDefaults()
        cpus = try c.decodeIfPresent(Int.self, forKey: .cpus) ?? d.cpus
        memoryMB = try c.decodeIfPresent(Int.self, forKey: .memoryMB) ?? d.memoryMB
        dataKind = try c.decodeIfPresent(ManagedContainer.Mount.Kind.self, forKey: .dataKind) ?? d.dataKind
        folderBase = try c.decodeIfPresent(String.self, forKey: .folderBase) ?? d.folderBase
        keepRunning = try c.decodeIfPresent(Bool.self, forKey: .keepRunning) ?? d.keepRunning
    }

    private enum CodingKeys: String, CodingKey { case cpus, memoryMB, dataKind, folderBase, keepRunning }

    func validate() throws {
        guard (1...64).contains(cpus), (128...262_144).contains(memoryMB) else {
            throw MacServError("Use 1 to 64 CPUs and 128 MB to 256 GB of memory.")
        }
        guard PathPolicy.isCleanAbsolutePath(folderBase), !folderBase.contains(",") else {
            throw MacServError("The folder for containers' data must be a full path without commas.")
        }
    }
}

/// `container system df --format json`.
struct ContainerDiskUsage: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let total: Int
        let active: Int
        let bytes: Int64
        let reclaimable: Int64
    }

    let images: Part
    let containers: Part
    let volumes: Part

    static func parse(_ data: Data) -> ContainerDiskUsage? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func part(_ key: String) -> Part {
            let item = json[key] as? [String: Any] ?? [:]
            return Part(total: (item["total"] as? NSNumber)?.intValue ?? 0, active: (item["active"] as? NSNumber)?.intValue ?? 0,
                        bytes: (item["sizeInBytes"] as? NSNumber)?.int64Value ?? 0, reclaimable: (item["reclaimable"] as? NSNumber)?.int64Value ?? 0)
        }
        return ContainerDiskUsage(images: part("images"), containers: part("containers"), volumes: part("volumes"))
    }
}
