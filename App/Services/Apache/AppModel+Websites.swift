#if SYSTEM_SERVICES
import Foundation

/// Adding and removing websites, for whatever needs one (an app, the dashboard, the sign-in page).
extension AppModel {
    /// Adds a website and applies Web (and PHP, which runs websites' PHP accounts).
    func addWebsite(_ site: WebSite) async throws {
        guard let apache = controller(id: "apache"), let web = apache.module as? ApacheModule else { throw MacServError("Web isn't available.") }
        var settings = web.settings
        settings.sites.append(site)
        try settings.validate()
        try web.update(settings)
        guard await apache.applySettings() else {
            settings.sites.removeAll { $0.id == site.id }
            try? web.update(settings)
            _ = await apache.applySettings()
            throw MacServError(apache.lastError ?? "The website couldn't be set up.")
        }
        if let php = controller(id: "php"), php.isPackageInstalled, !site.phpVersion.isEmpty {
            guard await php.applySettings() else { throw MacServError(php.lastError ?? "PHP couldn't be set up for the website.") }
            if !php.isRunning { await php.start() }
        }
        if !apache.isRunning { await apache.start() }
    }

    /// Removes a website, then applies Web and PHP. Returns its PHP account name, if it had one.
    @discardableResult
    func removeWebsite(_ id: UUID) async throws -> String? {
        guard let apache = controller(id: "apache"), let web = apache.module as? ApacheModule else { return nil }
        var settings = web.settings
        let site = settings.sites.first { $0.id == id }
        settings.sites.removeAll { $0.id == id }
        try web.update(settings)
        _ = await apache.applySettings()
        if let php = controller(id: "php"), php.isPackageInstalled { _ = await php.applySettings() }
        return site.flatMap { $0.usesIsolatedPHP ? $0.phpAccount : nil }
    }
}
#endif
