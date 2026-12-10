import Foundation
import Testing

struct ProfileUpgradeTests {
    /// An app as version 1 of its profile installs it.
    static func recipe(image: String = "example/app:1", memoryMB: Int = 1024, secrets: [String] = ["key"], needs: [AppRecipes.Need] = [.postgresql],
                       folders: [(name: String, path: String, readOnly: Bool)] = [],
                       environment: @escaping @Sendable (AppRecipes.ContainerServices) -> [String: String] = { s in
                           ["APP_URL": s.siteURL, "SECRET_KEY": s.secrets["key"] ?? "", "DATABASE_URL": s.postgresURL,
                            "ADMIN_EMAIL": s.request.adminEmail, "ADMIN_PASSWORD": s.request.adminPassword]
                       }) -> AppRecipes.ContainerRecipe {
        var recipe = AppRecipes.ContainerRecipe(image: image, containerPort: 8080, volumes: [("data", "/data")], memoryMB: memoryMB, environment: environment)
        recipe.secrets = secrets
        recipe.needs = needs
        recipe.folders = folders
        recipe.setupOnlyVariables = ["ADMIN_PASSWORD"]
        return recipe
    }

    static let install = ProfileUpgrade.Install(appID: "example", siteURL: "https://example.test", domain: "example.test",
                                                postgres: ("example", 5432))

    /// The container a version 1 install made, after its first start.
    static func installed(_ recipe: AppRecipes.ContainerRecipe, request: AppRequest = AppRequest()) -> ManagedContainer {
        var services = AppRecipes.ContainerServices()
        services.secrets = ["key": "s3cretKEY"]
        services.database = ("example", "dbPASS", 5432)
        var request = request
        request.domain = "example.test"
        request.adminEmail = "me@example.test"
        request.adminPassword = "first-password"
        var container = AppRecipes.container(appID: "example", name: "example", recipe: recipe, siteURL: "https://example.test",
                                             request: request, others: [], excludingPorts: [], services: services)
        container.environment.removeAll { recipe.setupOnlyVariables.contains($0.name) }
        container.ports[0].hostPort = 20_123
        return container
    }

    static func value(_ name: String, in container: ManagedContainer) -> String? {
        container.environment.first { $0.name == name }?.value
    }

    @Test func keepsWhatTheInstallMade() throws {
        let current = Self.installed(Self.recipe())
        let newer = Self.recipe(image: "example/app:2", memoryMB: 2048, secrets: ["key", "jwt"]) { s in
            ["APP_URL": s.siteURL, "SECRET_KEY": s.secrets["key"] ?? "", "JWT_SECRET": s.secrets["jwt"] ?? "",
             "DB_HOST": s.host, "DB_PASSWORD": s.database?.password ?? "", "ADMIN_EMAIL": s.request.adminEmail, "LOG_LEVEL": "info"]
        }
        let plan = try ProfileUpgrade.plan(current: current, recipe: newer, install: Self.install, makeSecret: { "NEWSECRET" })
        let container = plan.container
        #expect(container.id == current.id && container.name == "example")
        #expect(container.ports.first?.hostPort == 20_123)
        #expect(container.image == "example/app:2" && container.memoryMB == 2048)
        #expect(container.mounts == current.mounts)
        #expect(Self.value("SECRET_KEY", in: container) == "s3cretKEY")
        // Not in a setting it had, so it gets a new one.
        #expect(plan.needsDatabasePassword)
        #expect(plan.changes.contains("Its PostgreSQL database gets a new password"))
        var withPassword = Self.install
        withPassword.databasePassword = "resetPASS"
        let again = try ProfileUpgrade.plan(current: current, recipe: newer, install: withPassword, makeSecret: { "NEWSECRET" })
        #expect(Self.value("DB_PASSWORD", in: again.container) == "resetPASS" && !again.needsDatabasePassword)
        #expect(Self.value("ADMIN_EMAIL", in: container) == "me@example.test")
        #expect(Self.value("APP_URL", in: container) == "https://example.test")
        #expect(Self.value("JWT_SECRET", in: container) == "NEWSECRET")
        #expect(Self.value("DATABASE_URL", in: container) == nil)
        #expect(plan.newSecrets == ["jwt"])
        #expect(plan.changes.contains("Image: example/app:1 → example/app:2"))
        #expect(plan.changes.contains("New settings: DB_HOST, DB_PASSWORD, JWT_SECRET, LOG_LEVEL"))
        #expect(plan.changes.contains("Settings it no longer has: DATABASE_URL"))
        // Changes are named, never shown.
        let text = plan.changes.joined()
        #expect(!text.contains("s3cretKEY") && !text.contains("dbPASS") && !text.contains("NEWSECRET"))
    }

    @Test func readsTheDatabasePasswordBack() throws {
        let current = Self.installed(Self.recipe())
        let plan = try ProfileUpgrade.plan(current: current, recipe: Self.recipe(image: "example/app:2"), install: Self.install)
        #expect(!plan.needsDatabasePassword)
        #expect(Self.value("DATABASE_URL", in: plan.container) == Self.value("DATABASE_URL", in: current))
        #expect(Self.value("DATABASE_URL", in: current)?.contains("dbPASS") == true)
    }

    @Test func sameProfileChangesNothing() throws {
        let recipe = Self.recipe()
        let current = Self.installed(recipe)
        let plan = try ProfileUpgrade.plan(current: current, recipe: recipe, install: Self.install)
        #expect(plan.changes.isEmpty)
        #expect(plan.container == current)
    }

    @Test func keepsChoicesMadeSince() throws {
        var current = Self.installed(Self.recipe())
        current.memoryMB = 4096
        current.ports[0].access = .network
        current.keepRunning = false
        let plan = try ProfileUpgrade.plan(current: current, recipe: Self.recipe(memoryMB: 2048), install: Self.install)
        #expect(plan.container.memoryMB == 4096)
        #expect(plan.container.ports[0].access == .network)
        #expect(plan.container.keepRunning == false)
    }

    @Test func keepsTheAddressItsSettingsHave() throws {
        // Installed at http, and the site has HTTPS since.
        var current = Self.installed(Self.recipe())
        current.environment = current.environment.map { variable in
            var variable = variable
            if variable.name == "APP_URL" { variable.value = "http://example.test" }
            return variable
        }
        let plan = try ProfileUpgrade.plan(current: current, recipe: Self.recipe(image: "example/app:2"), install: Self.install)
        #expect(Self.value("APP_URL", in: plan.container) == "http://example.test")
    }

    @Test func keepsChosenFolders() throws {
        let folders: [(name: String, path: String, readOnly: Bool)] = [("photos", "/photos", true)]
        var request = AppRequest()
        request.folders = ["photos": "/Volumes/Big/Photos"]
        let current = Self.installed(Self.recipe(folders: folders), request: request)
        let plan = try ProfileUpgrade.plan(current: current, recipe: Self.recipe(image: "example/app:2", folders: folders), install: Self.install)
        let photos = plan.container.mounts.first { $0.containerPath == "/photos" }
        #expect(photos?.hostPath == "/Volumes/Big/Photos")
        #expect(photos?.chosen == true)
    }

    @Test func stopsRatherThanGuess() throws {
        let current = Self.installed(Self.recipe())
        // The secret is now part of a bigger setting MacServ can't read it back from.
        let reshaped = Self.recipe { s in ["SECRET_KEY": "base64:" + (s.secrets["key"] ?? "")] }
        #expect(throws: MacServError.self) { try ProfileUpgrade.plan(current: current, recipe: reshaped, install: Self.install) }

        // Valkey wasn't set up when it was installed.
        let needsValkey = Self.recipe(needs: [.postgresql, .valkey])
        #expect(throws: MacServError.self) { try ProfileUpgrade.plan(current: current, recipe: needsValkey, install: Self.install) }

        // The administrator's password was only used for the first start, so it can't be found.
        let wantsPassword = Self.recipe { s in ["SECRET_KEY": s.secrets["key"] ?? "", "ADMIN_PASSWORD_ALWAYS": s.request.adminPassword] }
        #expect(throws: MacServError.self) { try ProfileUpgrade.plan(current: current, recipe: wantsPassword, install: Self.install) }
    }

    @Test func markersMatchSettings() {
        let markers = ProfileUpgrade.Markers(secrets: ["a", "b"])
        let template = "postgresql://user:\(markers.databasePassword)@host/db?key=\(markers.secret("a"))"
        let found = markers.match(template, against: "postgresql://user:p.w*d@host/db?key=XYZ")
        #expect(found == [markers.databasePassword: "p.w*d", markers.secret("a"): "XYZ"])
        #expect(markers.match(template, against: "mysql://user:pw@host/db?key=XYZ") == nil)
        // The same marker twice must have the same value.
        let twice = "\(markers.secret("b")):\(markers.secret("b"))"
        #expect(markers.match(twice, against: "x:x") == [markers.secret("b"): "x"])
        #expect(markers.match(twice, against: "x:y") == nil)
    }
}
