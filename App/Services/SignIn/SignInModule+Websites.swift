#if SIGN_IN
import Foundation

/// The sign-in page's own website, and which websites need sign-in. These change Web's
/// settings, so they need the whole app model.
extension SignInModule {
    /// Makes (or moves) the website for the sign-in page: HTTPS, passing requests to Authelia.
    /// A test address gets an /etc/hosts entry and a certificate trusted on this Mac.
    func setUpPortal(domain: String, test: Bool, model: AppModel) async throws {
        let domain = domain.lowercased().trimmingCharacters(in: .whitespaces)
        try SignInSettings.validate(portal: domain)
        guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule else { throw MacServError("Web is needed.") }
        guard apache.isPackageInstalled else { throw MacServError("Install Web first.") }
        let others = ([web.settings.defaultSite] + web.settings.sites).filter { $0.id != settings.portalWebsiteID }
        guard !others.flatMap({ [$0.domainName] + $0.serverAliases }).map({ $0.lowercased() }).contains(domain) else {
            throw MacServError("A website called \(domain) already exists.")
        }

        // Not the old test certificate: removing the old page deletes it.
        var certificateID = model.certificates.readyCertificates.first {
            $0.id != settings.portalCertificateID && model.certificates.info[$0.id]?.covers(domain) == true
        }?.id
        guard certificateID != nil || test else {
            throw MacServError("The sign-in page needs HTTPS. Get a certificate for \(domain) in Certificates first (Let's Encrypt's are free), or tick “Just for testing on this Mac”.")
        }

        try await removePortal(model: model, keepSettings: true)
        var updated = settings
        updated.portalDomain = domain
        updated.portalIsTest = test
        if test, certificateID == nil {
            let id = try await model.certificates.createSelfSigned(name: "Test: \(domain)", domains: [domain])
            updated.portalCertificateID = id
            certificateID = id
            do { try await model.certificates.trustOnThisMac(id) } catch {
                context(model).activity.add(displayName, "The test certificate for \(domain) isn't trusted, so browsers will warn about it: \(error.localizedDescription)")
            }
        }
        var site = WebSite()
        site.domainName = domain
        site.https = true
        site.certificateID = certificateID
        site.redirectToHTTPS = true
        site.useServerCache = false
        site.proxyTarget = "http://127.0.0.1:\(SignInPorts.authelia)"
        updated.portalWebsiteID = site.id
        try update(updated)
        if test { try await model.apps.applyTestAddresses(model: model) }
        try await model.apps.addWebsite(site, model: model)
        context(model).activity.add(displayName, "The sign-in page is at https://\(domain)/.")
    }

    /// Removes the sign-in page's website (and its test certificate and address).
    func removePortal(model: AppModel, keepSettings: Bool = false) async throws {
        let old = settings
        if let id = old.portalWebsiteID { _ = try await model.apps.removeWebsite(id, model: model) }
        if let id = old.portalCertificateID { try? await model.certificates.delete(id) }
        var updated = settings
        updated.portalWebsiteID = nil
        updated.portalCertificateID = nil
        if !keepSettings { updated.portalDomain = ""; updated.portalIsTest = false }
        let wasTest = old.portalIsTest
        updated.portalIsTest = keepSettings ? updated.portalIsTest : false
        try update(updated)
        if wasTest { try? await model.apps.applyTestAddresses(model: model) }
    }

    /// Turns sign-in on or off for a website (nil turns it off), then applies Web; Sign-in
    /// follows through Web's change hook.
    func setRule(_ rule: SignInRule?, forWebsite id: UUID, model: AppModel) async throws {
        guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule else { throw MacServError("Web is needed.") }
        var updated = web.settings
        guard let index = updated.sites.firstIndex(where: { $0.id == id }) else { throw MacServError("That website no longer exists.") }
        let previous = updated.sites[index].signIn
        updated.sites[index].signIn = rule
        try updated.validate()
        try web.update(updated)
        guard await apache.applySettings() else {
            updated.sites[index].signIn = previous
            try? web.update(updated)
            _ = await apache.applySettings()
            throw MacServError(apache.lastError ?? "Web couldn't be updated.")
        }
        // Who may use it (groups, second factor) is only in Authelia's settings, which Web's
        // change hook doesn't see when Web's own files are the same.
        if let signIn = model.controller(id: "signin") {
            await signIn.syncConfiguration()
            if let error = signIn.lastError, signIn.isRunning { throw MacServError("Sign-in couldn't be updated: \(error)") }
        }
        if rule != nil, let signIn = model.controller(id: "signin"), !signIn.isRunning {
            context(model).activity.add(displayName, "\(updated.sites[index].displayName) now needs sign-in, but Sign-in isn't running, so it can't be reached until you start it.")
        }
    }

    private func context(_ model: AppModel) -> ServiceContext { model.context }
}
#endif
