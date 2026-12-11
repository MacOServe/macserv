import Foundation
import Testing

struct ContainerModelTests {
    private func container() -> ManagedContainer {
        var c = ManagedContainer()
        c.name = "ghost"
        c.image = "ghost:5-alpine"
        c.ports = [.init(containerPort: 2368, hostPort: 20_000, proto: "tcp", access: .thisMac),
                   .init(containerPort: 53, hostPort: 20_053, proto: "udp", access: .network)]
        c.mounts = [.init(hostPath: "/Users/Shared/ghost", containerPath: "/var/lib/ghost/content", readOnly: false)]
        c.environment = [.init(name: "database__connection__password", value: "s3cret with spaces")]
        c.memoryMB = 2048
        return c
    }

    @Test func buildsCreateArguments() throws {
        let c = container()
        try c.validate(otherContainers: [])
        let arguments = c.createArguments(envFile: "/tmp/env")
        #expect(arguments.starts(with: ["create", "--name", "ghost", "--label", "com.macserv.id=\(c.id.uuidString)"]))
        #expect(arguments.contains("127.0.0.1:20000:2368/tcp"))
        #expect(arguments.contains("0.0.0.0:20053:53/udp"))
        #expect(arguments.contains("type=bind,source=/Users/Shared/ghost,target=/var/lib/ghost/content"))
        #expect(arguments.contains("2048M"))
        // Secrets go in the file, not the arguments.
        #expect(!arguments.joined(separator: " ").contains("s3cret"))
        #expect(c.environmentFile == "database__connection__password=s3cret with spaces\n")
        #expect(arguments.suffix(1) == ["ghost:5-alpine"])
    }

    @Test func validation() throws {
        var c = container()
        c.name = "Bad Name"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c = container(); c.image = "nginx; rm -rf /"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c = container(); c.ports[0].hostPort = 80      // needs root
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c = container(); c.mounts[0].hostPath = "/Users/Shared/a,target=/etc"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c = container(); c.environment[0].name = "BAD-NAME"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }

        // Names and host ports must be unique across MacServ's containers.
        var other = container()
        other.id = UUID()
        #expect(throws: MacServError.self) { try container().validate(otherContainers: [other]) }
        other.name = "other"
        #expect(throws: MacServError.self) { try container().validate(otherContainers: [other]) }
        #expect(ManagedContainer.nextFreePort(after: [container()]) == 20_001)
    }

    @Test func parsesContainerList() throws {
        let id = UUID()
        let json = """
            [{"configuration":{"id":"web","image":{"reference":"docker.io/library/nginx:alpine"},
              "labels":{"com.macserv.id":"\(id.uuidString)"},
              "publishedPorts":[{"containerPort":80,"count":1,"hostAddress":"127.0.0.1","hostPort":20000,"proto":"tcp"}]},
              "id":"web","status":{"networks":[{"ipv4Address":"192.168.64.3/24","network":"default"}],"state":"running"}},
             {"configuration":{"id":"old","image":{"reference":"x"}},"id":"old","status":{"networks":[],"state":"stopped"}}]
            """
        let states = ContainerState.parseList(Data(json.utf8))
        let web = try #require(states.first { $0.id == "web" })
        #expect(web.isRunning)
        #expect(web.address == "192.168.64.3")
        #expect(web.managedID == id)
        #expect(web.ports == [.init(hostAddress: "127.0.0.1", hostPort: 20_000, containerPort: 80, proto: "tcp")])
        #expect(states.first { $0.id == "old" }?.isRunning == false)

        let stats = ContainerStats.parse(Data(#"[{"cpuUsageUsec":18907,"id":"web","memoryLimitBytes":536870912,"memoryUsageBytes":16674816,"numProcesses":6}]"#.utf8))
        #expect(stats["web"]?.processes == 6)
        #expect(stats["web"]?.memoryBytes == 16_674_816)
    }

    @Test func networks() throws {
        let json = #"[{"configuration":{"labels":{"com.apple.container.resource.role":"builtin"},"mode":"nat","name":"default"},"id":"default","status":{"ipv4Gateway":"192.168.64.1","ipv4Subnet":"192.168.64.0/24"}},{"configuration":{"labels":{},"mode":"hostOnly","name":"backend"},"id":"backend","status":{"ipv4Subnet":"192.168.77.0/24"}}]"#
        let networks = ContainerNetwork.parseList(Data(json.utf8))
        #expect(networks.map(\.name) == ["default", "backend"])
        #expect(networks[0].isBuiltIn && !networks[0].isPrivate)
        #expect(networks[1].isPrivate && networks[1].subnet == "192.168.77.0/24")
        try ContainerNetwork.validate(subnet: "10.20.0.0/24")
        #expect(throws: MacServError.self) { try ContainerNetwork.validate(subnet: "8.8.8.0/24") }
        #expect(throws: MacServError.self) { try ContainerNetwork.validate(subnet: "192.168.1.0") }
        #expect(throws: MacServError.self) { try ContainerNetwork.validate(name: "Bad Net") }
    }
}

struct ProxyWebsiteTests {
    private let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")

    private func proxySite() -> WebSite {
        var site = WebSite()
        site.domainName = "blog.example.com"
        site.proxyTarget = "http://127.0.0.1:20000"
        site.aliases = [.init(urlPath: "/static", folder: "/Users/Shared/static")]
        return site
    }

    @Test func rendersProxy() throws {
        let site = proxySite()
        try site.validate(userNames: [])
        let text = ApacheConfigRenderer.siteContent(site, paths: paths).joined(separator: "\n")
        #expect(text.contains(#"ProxyPass / "http://127.0.0.1:20000/" upgrade=websocket"#))
        #expect(text.contains(#"ProxyPassReverse / "http://127.0.0.1:20000/""#))
        // Exclusions come before the catch-all.
        let acme = try #require(text.range(of: "ProxyPass /.well-known/acme-challenge/ !"))
        let alias = try #require(text.range(of: #"ProxyPass "/static" !"#))
        let all = try #require(text.range(of: "ProxyPass / "))
        #expect(acme.lowerBound < all.lowerBound && alias.lowerBound < all.lowerBound)
        #expect(text.contains("RequestHeader set X-Forwarded-Proto expr=%{REQUEST_SCHEME}"))
        #expect(site.requiredModules(processingModel: .event).isSuperset(of: ["proxy", "proxy_http", "headers"]))
    }

    @Test func checksTargets() throws {
        var site = proxySite()
        for good in ["http://127.0.0.1:20000", "https://app.internal:8443/base", "http://[::1]:3000"] {
            site.proxyTarget = good
            try site.validate(userNames: [])
        }
        for bad in ["ftp://x", "http://a b", "http://x\" evil", "127.0.0.1:20000", "http://x:1/a b"] {
            site.proxyTarget = bad
            #expect(throws: MacServError.self, "\(bad)") { try site.validate(userNames: []) }
        }
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/opt/httpd/bin/httpd")))
    func installedApacheAcceptsProxySites() throws {
        let folder = "/tmp/macserv-proxy-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder + "/www", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        var testPaths = paths
        testPaths.configDirectory = folder
        testPaths.logsDirectory = folder
        try FileManager.default.createDirectory(atPath: testPaths.runDirectory, withIntermediateDirectories: true)
        var settings = ApacheSettings()
        settings.defaultSite.documentRoot = folder + "/www"
        settings.defaultSite.proxyTarget = "http://127.0.0.1:20001"
        var site = proxySite()
        site.aliases = []
        site.realms = [WebSite.Realm()]
        settings.sites = [site]
        try settings.validate()
        let order = ApacheModuleCatalog.loadOrder(fromConfig: (try? String(contentsOfFile: testPaths.originalConfig, encoding: .utf8)) ?? "")
        try Data(ApacheConfigRenderer.render(settings, paths: testPaths, moduleOrder: order, group: "_www").utf8).write(to: URL(fileURLWithPath: testPaths.mainConfig))
        try Data(ApacheConfigRenderer.renderDefaultSite(settings.defaultSite, paths: testPaths).utf8).write(to: URL(fileURLWithPath: testPaths.defaultSiteConfig))
        try FileManager.default.createDirectory(atPath: testPaths.sitesDirectory, withIntermediateDirectories: true)
        for (path, text) in ApacheConfigRenderer.siteFiles(settings, paths: testPaths) {
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: testPaths.httpd)
        process.arguments = ["-t", "-f", testPaths.mainConfig]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
    }
}

struct ContainerDataTests {
    private func registryImage() -> ImageDescription {
        ImageDescription(dataPaths: ["/var/lib/registry"], ports: [.init(number: 5000, proto: "tcp")])
    }

    @Test func volumeMountsAndOldSettings() throws {
        var c = ManagedContainer()
        c.name = "registry"
        c.image = "registry:2"
        c.mounts = [.init(kind: .volume, volumeName: "registry-data", containerPath: "/var/lib/registry")]
        try c.validate(otherContainers: [])
        #expect(c.createArguments(envFile: nil).contains("type=volume,source=registry-data,target=/var/lib/registry"))
        #expect(c.volumeNames == ["registry-data"])

        // Folder mounts saved before volumes existed still load, as folders.
        let old = try JSONDecoder().decode(ManagedContainer.Mount.self,
                                           from: Data(#"{"hostPath": "/Users/Shared/x", "containerPath": "/x", "readOnly": true}"#.utf8))
        #expect(old.kind == .folder && old.hostPath == "/Users/Shared/x" && old.readOnly)

        c.mounts.append(.init(kind: .volume, volumeName: "Bad Name", containerPath: "/other"))
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c.mounts[1] = .init(kind: .folder, hostPath: "/Users/Shared/y", containerPath: "/var/lib/registry")
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }   // same target twice
    }

    @Test func adoptsWhatTheImageDeclares() {
        var c = ManagedContainer()
        c.name = "registry"
        #expect(c.unkeptDataPaths(registryImage()) == ["/var/lib/registry"])
        let added = c.adopt(registryImage(), others: [])
        #expect(added == ["a volume for /var/lib/registry", "port 5000/tcp"])
        #expect(c.mounts.first?.volumeName == "registry-registry")
        #expect(c.ports.first?.containerPort == 5000 && c.ports.first?.hostPort == 20_000)
        #expect(c.unkeptDataPaths(registryImage()).isEmpty)
        // Adopting again adds nothing.
        #expect(c.adopt(registryImage(), others: []).isEmpty)

        // A mount at a parent folder covers the path.
        var parent = ManagedContainer()
        parent.mounts = [.init(kind: .folder, hostPath: "/Users/Shared/lib", containerPath: "/var/lib")]
        #expect(parent.unkeptDataPaths(registryImage()).isEmpty)
        parent.mounts = [.init(kind: .folder, hostPath: "/Users/Shared/lib", containerPath: "/var/li")]
        #expect(parent.unkeptDataPaths(registryImage()) == ["/var/lib/registry"])
    }

    @Test func readsTheImageConfigFromBlobs() throws {
        let manifest = "a".padding(toLength: 64, withPad: "a", startingAt: 0)
        let config = "b".padding(toLength: 64, withPad: "b", startingAt: 0)
        let inspect = #"[{"variants":[{"platform":{"architecture":"amd64"},"digest":"sha256:\#(String(repeating: "c", count: 64))"},{"platform":{"architecture":"arm64"},"digest":"sha256:\#(manifest)"}]}]"#
        let blobs: [String: String] = [
            manifest: #"{"config":{"digest":"sha256:\#(config)"}}"#,
            config: #"{"config":{"Volumes":{"/var/lib/registry":{}, "/bad,path":{}},"ExposedPorts":{"5000/tcp":{},"53/udp":{},"x/sctp":{}}}}"#,
        ]
        let description = try #require(ImageDescription.parse(inspectJSON: Data(inspect.utf8)) { blobs[$0].map { Data($0.utf8) } })
        #expect(description.dataPaths == ["/var/lib/registry"])
        #expect(description.ports == [.init(number: 53, proto: "udp"), .init(number: 5000, proto: "tcp")])
    }

    @Test func parsesVolumes() {
        let json = #"[{"configuration":{"name":"registry-data","source":"/Users/me/Library/Application Support/com.apple.container/volumes/registry-data/volume.img","labels":{"com.macserv.id":"x"}},"id":"registry-data"}]"#
        let volumes = ContainerVolume.parseList(Data(json.utf8))
        #expect(volumes.map(\.name) == ["registry-data"])
        #expect(volumes.first?.source.hasSuffix("volume.img") == true)
    }
}

struct ContainerOptionsTests {
    @Test func advancedOptionsBecomeArguments() throws {
        var c = ManagedContainer()
        c.name = "legacy"
        c.image = "someone/intel-only:1"
        c.intelWithRosetta = true
        c.user = "1000:1000"
        c.workingDirectory = "/app"
        c.useInit = true
        c.readOnlyRoot = true
        try c.validate(otherContainers: [])
        let arguments = c.createArguments(envFile: nil)
        for expected in [["--arch", "amd64", "--rosetta"], ["--user", "1000:1000"], ["--workdir", "/app"], ["--init"], ["--read-only"]] {
            #expect(arguments.joined(separator: " ").contains(expected.joined(separator: " ")), "\(expected)")
        }
        #expect(arguments.last == "someone/intel-only:1")

        c.user = "root; rm"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }
        c.user = ""; c.workingDirectory = "app"
        #expect(throws: MacServError.self) { try c.validate(otherContainers: []) }

        // Containers saved before these options existed load without them.
        let old = try JSONDecoder().decode(ManagedContainer.self, from: Data(#"{"name": "x", "image": "nginx"}"#.utf8))
        #expect(!old.intelWithRosetta && old.user.isEmpty && !old.useInit)
    }

    @Test func checkImageCanUseFolders() {
        var defaults = ContainerDefaults()
        defaults.dataKind = .folder
        defaults.folderBase = "/Users/Shared/Containers"
        var c = ManagedContainer()
        c.name = "registry"
        let added = c.adopt(ImageDescription(dataPaths: ["/var/lib/registry"]), others: [], storage: defaults)
        #expect(added == ["a folder for /var/lib/registry"])
        #expect(c.mounts.first?.kind == .folder)
        #expect(c.mounts.first?.hostPath == "/Users/Shared/Containers/registry/registry")
    }

    @Test func defaultsAndDiskUsage() throws {
        let defaults = try JSONDecoder().decode(ContainerDefaults.self, from: Data(#"{"memoryMB": 2048}"#.utf8))
        #expect(defaults.memoryMB == 2048 && defaults.dataKind == .volume && defaults.keepRunning)
        var bad = ContainerDefaults()
        bad.folderBase = "relative/path"
        #expect(throws: MacServError.self) { try bad.validate() }

        let usage = try #require(ContainerDiskUsage.parse(Data(#"{"containers":{"active":1,"reclaimable":0,"sizeInBytes":299614208,"total":1},"images":{"active":1,"reclaimable":30767521792,"sizeInBytes":30904467456,"total":15},"volumes":{"active":0,"reclaimable":0,"sizeInBytes":0,"total":0}}"#.utf8)))
        #expect(usage.images.total == 15)
        #expect(usage.images.reclaimable == 30_767_521_792)
        #expect(usage.containers.active == 1)
    }
}

struct ContainerNetworkRepairTests {
    private func appRoot() throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("netrepair-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root + "/networks", withIntermediateDirectories: true)
        return root
    }

    private func network(_ name: String, entity: String?, in root: String) throws {
        let folder = root + "/networks/" + name
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: URL(fileURLWithPath: folder + "/service.plist"))
        if let entity { try Data(entity.utf8).write(to: URL(fileURLWithPath: folder + "/entity.json")) }
    }

    @Test func findsOnlyUnreadableNetworkState() throws {
        let root = try appRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try network("default", entity: "", in: root)                                     // emptied by a power cut
        try network("apps", entity: #"{"name":"apps","mode":"nat""#, in: root)            // half-written
        try network("good", entity: #"{"name":"good","mode":"nat"}"#, in: root)
        try network("nofile", entity: nil, in: root)
        try network("default.corrupted.bak", entity: "", in: root)                       // set aside before
        #expect(ContainerNetworkRepair.unreadableNetworks(appRoot: root) == ["apps", "default"])
        #expect(ContainerNetworkRepair.unreadableNetworks(appRoot: root + "/missing").isEmpty)
    }

    @Test func setsThemAsideOutsideContainersFolders() throws {
        let root = try appRoot()
        let quarantine = root + "-quarantine"
        defer { try? FileManager.default.removeItem(atPath: root); try? FileManager.default.removeItem(atPath: quarantine) }
        try network("default", entity: "", in: root)
        try network("good", entity: "{}", in: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let moved = try ContainerNetworkRepair.setAside(["default"], appRoot: root, quarantine: quarantine, now: now)
        #expect(moved == ["default"])
        #expect(!FileManager.default.fileExists(atPath: root + "/networks/default"))
        #expect(FileManager.default.fileExists(atPath: root + "/networks/good/entity.json"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: quarantine)
        #expect(kept.count == 1 && kept[0].hasPrefix("default-"))
        // A second set-aside at the same moment doesn't overwrite the first.
        try network("default", entity: "", in: root)
        _ = try ContainerNetworkRepair.setAside(["default"], appRoot: root, quarantine: quarantine, now: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: quarantine).count == 2)
        // Names that aren't network names are refused, so nothing outside networks/ can be moved.
        #expect(throws: MacServError.self) { try ContainerNetworkRepair.setAside(["../apiserver"], appRoot: root, quarantine: quarantine) }
    }
}
