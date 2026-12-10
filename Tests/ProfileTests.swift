import Foundation
import Testing

struct ProfileTests {
    static let minimal = """
        schema: 1
        id: whoami
        name: Who Am I
        summary: Shows the request.
        container:
          image: docker.io/traefik/whoami:v1.10
          port: 80
          secrets: [key]
          needs: [postgresql]
          environment:
            URL: "{{site.url}}"
            KEY: "{{secret.key}}"
            DB: "{{postgres.url}}"
        """

    @Test func includedProfilesAllLoad() {
        let catalog = ProfileCatalog()
        #expect(catalog.problems.filter { !$0.contains("community") }.isEmpty, "\(catalog.problems)")
        let included = Set(catalog.all.filter { $0.source == .included }.map(\.profile.id))
        for id in ["nextcloud", "vaultwarden", "paperless", "docmost", "immich"] where Edition.allows(id) {
            #expect(included.contains(id), "\(id)")
        }
        for entry in catalog.all { #expect(throws: Never.self, "\(entry.profile.id)") { try entry.profile.validate() } }
    }

    @Test func decodesAndRoundTrips() throws {
        let profile = try AppProfile.decode(Self.minimal)
        #expect(profile.id == "whoami" && profile.container.port == 80)
        #expect(try AppProfile.decode(profile.encoded()) == profile)
        #expect(profile.definition(source: .mine).source == .mine)
    }

    @Test func rendersPlaceholders() throws {
        let recipe = try AppProfile.decode(Self.minimal).recipe
        var services = AppRecipes.ContainerServices()
        services.siteURL = "https://who.test"
        services.secrets = ["key": "s3cret"]
        let environment = recipe.environment(services)
        #expect(environment["URL"] == "https://who.test")
        #expect(environment["KEY"] == "s3cret")
        #expect(ProfileTemplate.placeholders(in: "a {{site.url}} b {{ admin.user }}") == ["site.url", "admin.user"])
        #expect(ProfileTemplate.render("plain", services: services) == "plain")
    }

    @Test func refusesUnsafeOrUnknownSettings() throws {
        func refuses(_ change: (inout AppProfile) -> Void) throws {
            var profile = try AppProfile.decode(Self.minimal)
            change(&profile)
            #expect(throws: (any Error).self) { try profile.validate() }
        }
        try refuses { $0.id = "WordPress!" }
        try refuses { $0.id = "wordpress" }                       // a built-in app
        try refuses { $0.container.image = "bad image; rm -rf /" }
        try refuses { $0.container.port = 0 }
        try refuses { $0.container.memoryMB = 100_000 }
        try refuses { $0.container.volumes = [.init(name: "data", path: "../etc")] }
        try refuses { $0.container.needs = ["mysql"] }
        try refuses { $0.container.afterStart = "anything" }
        try refuses { $0.container.environment = ["X": "{{secret.missing}}"] }
        try refuses { $0.container.environment = ["X": "{{nope}}"] }
        try refuses { $0.schema = 99 }
    }

    // MARK: - docker-compose.yml

    static let compose = """
        services:
          app:
            image: ghcr.io/example/notes:2.1
            ports: ["8080:3000"]
            mem_limit: 2g
            volumes:
              - notes-data:/app/data
              - ./uploads:/app/uploads
              - /etc/localtime:/etc/localtime:ro
            environment:
              DATABASE_URL: postgres://notes:pw@db:5432/notes
              REDIS_HOST: cache
              SECRET: ${SECRET}
            env_file: .env
          db:
            image: postgres:16-alpine
          cache:
            image: redis:7
          worker:
            image: ghcr.io/example/notes-worker:2.1
        volumes:
          notes-data:
        """

    @Test func importsComposeIntoADraft() throws {
        let draft = try ComposeImporter.draft(fromCompose: Self.compose)
        let c = draft.profile.container
        #expect(draft.profile.id == "notes")
        #expect(c.image == "ghcr.io/example/notes:2.1" && c.port == 3000 && c.memoryMB == 2048)
        #expect(c.needs == ["valkey", "postgresql"] || c.needs == ["postgresql", "valkey"])
        #expect(c.volumes == [.init(name: "notes-data", path: "/app/data")])
        #expect(c.folders == [.init(name: "uploads", path: "/app/uploads")])
        #expect(c.environment?["DATABASE_URL"] == "postgres://notes:pw@{{postgres.host}}:5432/notes")
        #expect(c.environment?["REDIS_HOST"] == "{{valkey.host}}")
        #expect(draft.notes.contains { $0.contains("worker") })
        #expect(draft.notes.contains { $0.contains("SECRET") })
        #expect(draft.notes.contains { $0.contains("env_file") })
    }

    @Test func composeNotesSettingsItCantCarryOver() throws {
        let compose = """
            services:
              app:
                image: ghcr.io/example/app:1
                ports: ["8080:80"]
                command: ["serve", "--port", "80"]
                user: "1000:1000"
                extra_hosts: ["db.local:10.0.0.5"]
                privileged: true
                volumes: ["data:/data"]
            """
        let notes = try ComposeImporter.draft(fromCompose: compose).notes
        for key in ["command", "user", "extra_hosts", "privileged"] {
            #expect(notes.contains { $0.hasPrefix("Its \(key): setting isn't carried over") }, "no note for \(key)")
        }
        #expect(!notes.contains { $0.contains("entrypoint") || $0.contains("cap_add") })
        // A plain service gets none of these notes.
        let plain = try ComposeImporter.draft(fromCompose: "services:\n  app:\n    image: nginx\n    ports: [\"80:80\"]\n    volumes: [\"d:/d\"]\n").notes
        #expect(!plain.contains { $0.contains("isn't carried over") })
    }

    @Test func composeShapes() throws {
        #expect(ComposeImporter.ports(of: ["ports": [["target": 80, "published": 8080]]]) == [80])
        #expect(ComposeImporter.ports(of: ["ports": ["127.0.0.1:9000:9001/tcp"]]) == [9001])
        #expect(ComposeImporter.environmentPairs(["A=1", "B"]).map { "\($0.0)=\($0.1)" } == ["A=1", "B="])
        #expect(ComposeImporter.imageBase("docker.io/library/postgres:16") == "postgres")
        #expect(ComposeImporter.imageBase("localhost:5000/app") == "localhost:5000/app")
        #expect(ComposeImporter.memory(of: ["mem_limit": "512m"]) == 512)
        #expect(ComposeImporter.memory(of: ["deploy": ["resources": ["limits": ["memory": "64M"]]]]) == 256)
        #expect(throws: (any Error).self) { try ComposeImporter.draft(fromCompose: "services:\n  db:\n    image: postgres\n") }
        #expect(throws: (any Error).self) { try ComposeImporter.draft(fromCompose: "name: nothing\n") }
    }
}

/// Which copy of a profile MacServ uses: yours, then the higher version of MacServ's and the
/// repository's (MacServ's on a tie).
struct ProfileChoiceTests {
    private func entry(_ id: String, version: Int?, source: AppDefinition.Source, afterStart: String? = nil) throws -> ProfileCatalog.Entry {
        var text = "schema: 1\nid: \(id)\n"
        if let version { text += "version: \(version)\n" }
        text += "name: \(id)\nsummary: An app.\ncontainer:\n  image: docker.io/example/\(id):1\n  port: 80\n"
        if let afterStart { text += "  after_start: \(afterStart)\n" }
        return .init(profile: try AppProfile.decode(text), source: source, file: "/x/\(id).yaml")
    }

    @Test func newerRepositoryVersionWins() throws {
        let (found, refused) = ProfileCatalog.choose(
            included: [try entry("docmost", version: 1, source: .included), try entry("nextcloud", version: 3, source: .included),
                       try entry("vaultwarden", version: nil, source: .included)],
            community: [try entry("docmost", version: 2, source: .community), try entry("nextcloud", version: 3, source: .community),
                        try entry("vaultwarden", version: 1, source: .community), try entry("bentopdf", version: 1, source: .community)],
            mine: [])
        #expect(refused.isEmpty)
        #expect(found["docmost"]?.source == .updated && found["docmost"]?.profile.version == 2)
        #expect(found["nextcloud"]?.source == .included)      // a tie: MacServ's own
        #expect(found["vaultwarden"]?.source == .included)    // no version counts as 1
        #expect(found["bentopdf"]?.source == .community)
    }

    @Test func yoursAlwaysWins() throws {
        let (found, _) = ProfileCatalog.choose(included: [try entry("docmost", version: 1, source: .included)],
                                               community: [try entry("docmost", version: 9, source: .community)],
                                               mine: [try entry("docmost", version: nil, source: .mine)])
        #expect(found["docmost"]?.source == .mine)
    }

    @Test func repositoryCantAddBuiltInSteps() throws {
        let (found, refused) = ProfileCatalog.choose(
            included: [try entry("immich", version: 1, source: .included, afterStart: "immich"), try entry("docmost", version: 1, source: .included)],
            community: [try entry("immich", version: 2, source: .community, afterStart: "immich"),
                        try entry("docmost", version: 2, source: .community, afterStart: "immich"),
                        try entry("newapp", version: 1, source: .community, afterStart: "immich")],
            mine: [])
        #expect(found["immich"]?.source == .updated)          // same step as MacServ's own: fine
        #expect(found["docmost"]?.source == .included)        // adds a step: refused
        #expect(found["newapp"] == nil)
        #expect(refused.count == 2)
    }
}
