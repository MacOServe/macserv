#if SYSTEM_SERVICES
import Foundation

/// Updating a container app to a newer version of its profile (see ProfileUpgrade).
extension AppsStore {
    /// The newer profile version it can be brought up to, if any. Apps installed before MacServ
    /// kept track count as older, and are checked against their container.
    func newerProfileVersion(of app: InstalledApp) -> Int? {
        guard definition(of: app)?.kind == .container,
              let version = ProfileCatalog.shared.all.first(where: { $0.profile.id == app.appID })?.profile.version else { return nil }
        guard let installed = app.profileVersion else { return version }
        return version > installed ? version : nil
    }

    /// The new container for a newer profile, or why it can't be made; nil if there's nothing to change.
    func profileUpgrade(for app: InstalledApp, model: AppModel, databasePassword: String? = nil) -> Result<ProfileUpgrade.Plan, Error>? {
        guard newerProfileVersion(of: app) != nil, let recipe = AppRecipes.containers[app.appID],
              let current = container(of: app, model: model) else { return nil }
        var install = ProfileUpgrade.Install(appID: app.appID, siteURL: Self.siteURL(of: app), domain: app.domain)
        if let name = app.postgresDatabase, let module = model.controller(id: "postgresql")?.module as? PostgreSQLModule {
            install.postgres = (name, module.settings.port)
        }
        if let number = app.valkeyDatabase, let module = model.controller(id: "valkey")?.module as? ValkeyModule, let password = module.password {
            install.valkey = (password, module.settings.port, number)
        }
        install.databasePassword = databasePassword
        do {
            let plan = try ProfileUpgrade.plan(current: current, recipe: recipe, install: install)
            return plan.changes.isEmpty ? nil : .success(plan)
        } catch {
            return .failure(error)
        }
    }

    /// What the update will also change, for its confirmation.
    func profileUpgradeNote(_ app: InstalledApp, model: AppModel) -> String {
        switch profileUpgrade(for: app, model: model) {
        case .success(let plan):
            let version = newerProfileVersion(of: app).map { " (version \($0))" } ?? ""
            return "\n\nIts profile is newer\(version), so its container is also made again from it:\n"
                + plan.changes.map { "• " + $0 }.joined(separator: "\n")
                + "\nIts name, port, data and passwords stay the same."
        case .failure(let error):
            return "\n\nIts profile is newer, but MacServ can't apply it: \(error.localizedDescription) Only its image is updated."
        case nil:
            return ""
        }
    }

    /// PostgreSQL extensions the newer profile adds.
    func prepareProfileUpgrade(_ app: InstalledApp, model: AppModel) async throws {
        guard let recipe = AppRecipes.containers[app.appID], let name = app.postgresDatabase, !recipe.postgresExtensions.isEmpty,
              let module = model.controller(id: "postgresql")?.module as? PostgreSQLModule else { return }
        if let formula = recipe.postgresExtensionFormula { try await installExtensionPackage(formula, for: module, model: model) }
        try await module.query(AppRecipes.createExtensions(recipe.postgresExtensions), database: name, in: model.context)
    }

    /// Gives its PostgreSQL role a new password, and plans again with it.
    func withNewDatabasePassword(_ app: InstalledApp, model: AppModel) async throws -> ManagedContainer {
        guard let name = app.postgresDatabase, let module = model.controller(id: "postgresql")?.module as? PostgreSQLModule else {
            throw MacServError("PostgreSQL isn't available.")
        }
        let password = try await module.resetPassword(role: name, in: model.context)
        guard case .success(let plan) = profileUpgrade(for: app, model: model, databasePassword: password) else {
            throw MacServError("Its new settings couldn't be made again with the new database password.")
        }
        return plan.container
    }

    func recordProfileVersion(of app: InstalledApp) {
        guard let version = ProfileCatalog.shared.all.first(where: { $0.profile.id == app.appID })?.profile.version,
              let index = installed.firstIndex(where: { $0.id == app.id }) else { return }
        installed[index].profileVersion = version
        try? save()
    }

    /// Its address without the closing slash, as profiles' settings use it.
    static func siteURL(of app: InstalledApp) -> String {
        app.url.hasSuffix("/") ? String(app.url.dropLast()) : app.url
    }
}
#endif
