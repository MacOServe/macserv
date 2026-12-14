#if SYSTEM_SERVICES
import Foundation
import Observation

/// Carries out a wizard's steps in order, each through the store its own pane uses. A step that's
/// already done (the website, account, share or certificate exists) is skipped, so a wizard can
/// be run again after fixing whatever stopped it. It stops at the first step that fails; what was
/// done before stays, and can be seen and changed in its pane.
@MainActor @Observable
final class WizardRunner {
    enum State: Equatable { case waiting, working, done, skipped, failed }

    struct Item: Identifiable, Equatable {
        let id: Int
        let title: String
        var state = State.waiting
        var note: String?
    }

    private(set) var items: [Item] = []
    private(set) var isWorking = false
    private(set) var lastError: String?
    private(set) var finished = false

    func run(_ wizard: Wizard, steps: [Wizard.Step], model: AppModel) async {
        guard !isWorking else { return }
        items = steps.enumerated().map { Item(id: $0.offset, title: $0.element.title) }
        isWorking = true
        finished = false
        lastError = nil
        defer { isWorking = false }
        model.activity.add("Quick Set-up", "\(wizard.title): starting (\(steps.count) steps).")
        for (index, step) in steps.enumerated() {
            items[index].state = .working
            do {
                let skippedBecause = try await perform(step, model: model)
                items[index].state = skippedBecause == nil ? .done : .skipped
                items[index].note = skippedBecause
            } catch {
                items[index].state = .failed
                items[index].note = error.localizedDescription
                lastError = "\(step.title): \(error.localizedDescription)"
                model.activity.add("Quick Set-up", "\(wizard.title) stopped. \(lastError!)", isError: true)
                return
            }
        }
        finished = true
        model.activity.add("Quick Set-up", "\(wizard.title): done.")
    }

    /// Does one step; returns why it was skipped, or nil if it was done.
    private func perform(_ step: Wizard.Step, model: AppModel) async throws -> String? {
        switch step {
        case .service(let id):
            if let controller = model.controller(id: id), controller.isPackageInstalled, controller.isRunning,
               let component = Component(rawValue: id), model.components.isEnabled(component) {
                return "Already running."
            }
            _ = try await model.apps.prepareMacService(id, model: model)
            if id == "php", let php = model.controller(id: "php")?.module as? PHPModule, php.settings.versions.isEmpty {
                throw MacServError("PHP is installed but has no version set up. Add one in Web › PHP.")
            }
            return nil

        case .fileSharingOn:
            if !model.components.isEnabled(.fileSharing) { model.components.set(.fileSharing, enabled: true) }
            await model.fileSharing.refresh()
            if model.fileSharing.isEnabled { return "Already on." }
            await model.fileSharing.setEnabled(true)
            try check(model.fileSharing.lastError)
            return nil

        case .certificate(let domains, let email):
            if let existing = coveringCertificate(domains, model: model) { return "\(existing) already covers it." }
            try await model.certificates.requestLetsEncrypt(name: domains[0], domains: domains, email: email, staging: false)
            return nil

        case .website(let domain, let folder):
            guard let web = model.controller(id: "apache")?.module as? ApacheModule else { throw MacServError("Web isn't available.") }
            if web.settings.sites.contains(where: { $0.domainName.lowercased() == domain }) { return "It already exists." }
            if !FileManager.default.fileExists(atPath: folder) {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            }
            let index = folder + "/index.html"
            if ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
                try Data(Wizard.firstPage(domain: domain).utf8).write(to: URL(fileURLWithPath: index))
            }
            var site = WebSite()
            site.domainName = domain
            site.documentRoot = folder
            site.directoryIndex = ["index.html"]
            if let certificate = model.certificates.readyCertificates.first(where: { model.certificates.info[$0.id]?.covers(domain) == true }) {
                site.https = true
                site.certificateID = certificate.id
                site.redirectToHTTPS = true
            }
            try await model.addWebsite(site)
            return nil

        case .dashboard(let domain):
            #if DASHBOARD
            if model.dashboard.settings.isOn, model.dashboard.settings.domain == domain { return "It's already on." }
            await model.dashboard.turnOn(domain: domain, port: model.dashboard.settings.port, title: model.dashboard.settings.title, model: model)
            try check(model.dashboard.lastError)
            return nil
            #else
            _ = domain
            throw MacServError("This edition of MacServ doesn't have the dashboard.")
            #endif

        case .account(let shortName, let fullName, let password):
            await model.directory.refresh()
            if model.directory.users.contains(where: { $0.shortName == shortName }) { return "The account already exists; its password wasn't changed." }
            guard await model.directory.createAccount(NewAccountSpec(shortName: shortName, fullName: fullName), password: password, groups: []) else {
                throw MacServError(model.directory.lastError ?? "The account couldn't be made.")
            }
            return nil

        case .share(let spec, let access):
            await model.fileSharing.refresh()
            if model.fileSharing.shares.contains(where: { $0.name == spec.name }) { return "A share with that name already exists." }
            if !FileManager.default.fileExists(atPath: spec.path) {
                try FileManager.default.createDirectory(atPath: spec.path, withIntermediateDirectories: true)
            }
            guard await model.fileSharing.save(spec, access: access) else {
                throw MacServError(model.fileSharing.lastError ?? "The share couldn't be made.")
            }
            return nil

        case .app(let request):
            if model.apps.installed.contains(where: { $0.domain.lowercased() == request.domain }) { return "An app is already installed there." }
            guard await model.apps.install(request, model: model) else { throw MacServError(model.apps.lastError ?? "It wasn't installed.") }
            return nil

        case .wordpress(let request):
            if model.apps.installed.contains(where: { $0.domain.lowercased() == request.domain }) { return "An app is already installed there." }
            guard await model.apps.installWordPress(request, model: model) else { throw MacServError(model.apps.lastError ?? "It wasn't installed.") }
            return nil

        case .backup(let job):
            if model.backups.jobs.contains(where: { $0.name == job.name && $0.destination == job.destination }) { return "It's already scheduled." }
            guard await model.backups.save(job) else { throw MacServError(model.backups.lastError ?? "The backup couldn't be scheduled.") }
            return nil
        }
    }

    private func coveringCertificate(_ domains: [String], model: AppModel) -> String? {
        model.certificates.readyCertificates.first { certificate in
            domains.allSatisfy { model.certificates.info[certificate.id]?.covers($0) == true }
        }?.name
    }

    private func check(_ error: String?) throws {
        if let error { throw MacServError(error) }
    }
}
#endif
