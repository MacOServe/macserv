#if SYSTEM_SERVICES
import Foundation

/// Quick set-up for the common jobs: a few questions, then a list of steps that each use what
/// MacServ's own panes use (Web, Certificates, File Sharing, Users & Groups, Apps, Backups), so a
/// wizard sets nothing up that can't be seen and changed there afterwards.
///
/// This part is only the plan: which steps, from which answers. `WizardRunner` carries them out.
enum Wizard: String, CaseIterable, Identifiable, Sendable {
    case homeServer, fileServer, photos, website, teamDocs, passwords, backups

    var id: Self { self }

    var title: String {
        switch self {
        case .homeServer: "Home server"
        case .fileServer: "Office file server"
        case .photos: "Family photos"
        case .website: "A website with WordPress"
        case .teamDocs: "Team wiki or documents"
        case .passwords: "Passwords"
        case .backups: "Backups"
        }
    }

    var summary: String {
        switch self {
        case .homeServer: "A website of your own with HTTPS, and the status dashboard for the local network."
        case .fileServer: "A shared folder for everyone, accounts for each person, and Time Machine backups for their Macs."
        case .photos: "Immich: photos and videos backed up from phones, in albums you can share."
        case .website: "WordPress at your address, with its database and HTTPS."
        case .teamDocs: "Docmost (documents and wikis that people edit together) or MediaWiki (a classic wiki)."
        case .passwords: "Vaultwarden: a password manager for everyone, used with Bitwarden's apps."
        case .backups: "A nightly copy of websites, apps' files and database backups to another disk."
        }
    }

    var symbol: String {
        switch self {
        case .homeServer: "house"
        case .fileServer: "folder.badge.person.crop"
        case .photos: "photo.on.rectangle"
        case .website: "globe"
        case .teamDocs: "doc.text"
        case .passwords: "key"
        case .backups: "externaldrive.badge.timemachine"
        }
    }

    /// The questions it asks.
    var asks: Set<Question> {
        switch self {
        case .homeServer: Self.hasDashboard ? [.domain, .https, .email, .dashboard] : [.domain, .https, .email]
        case .fileServer: [.share, .people, .timeMachine]
        case .photos, .passwords: [.domain, .https, .email, .admin]
        case .website: [.domain, .https, .email, .title, .admin]
        case .teamDocs: [.domain, .https, .email, .docsApp, .admin]
        case .backups: [.backup]
        }
    }

    /// This edition has the web dashboard.
    static var hasDashboard: Bool {
        #if DASHBOARD
        true
        #else
        false
        #endif
    }

    enum Question: Sendable { case domain, https, email, dashboard, title, admin, share, people, timeMachine, docsApp, backup }

    /// Apps it installs (catalog IDs), for checking this edition has them.
    func appIDs(_ answers: Answers) -> [String] {
        switch self {
        case .photos: ["immich"]
        case .website: ["wordpress"]
        case .teamDocs: [answers.docsApp]
        case .passwords: ["vaultwarden"]
        case .homeServer, .fileServer, .backups: []
        }
    }

    /// Apps whose pages only work over HTTPS.
    static let httpsOnly: Set<String> = ["vaultwarden", "immich"]

    struct Person: Equatable, Sendable, Identifiable {
        var id = UUID()
        var shortName = ""
        var fullName = ""
        var password = ""
    }

    struct Answers: Equatable, Sendable {
        var domain = ""
        /// A Let's Encrypt certificate for the address (its port 80 must reach this Mac).
        var https = true
        var email = ""
        var dashboard = true
        var dashboardDomain = ""
        var title = ""
        var adminUser = "admin"
        var adminPassword = ""
        var shareName = "Office"
        var sharePath = "/Users/Shared/Office"
        var people: [Person] = []
        var timeMachine = true
        var timeMachinePath = ""
        var docsApp = "docmost"
        var backupSources: [String] = []
        var backupDestination = ""
        var backupHour = 4
    }

    enum Step: Equatable, Sendable {
        /// Turns a service on in Components, installs and starts it (Web, File Sharing).
        case service(String)
        case fileSharingOn
        /// A Let's Encrypt certificate covering these, unless one MacServ has already does.
        case certificate(domains: [String], email: String)
        /// A website for files in a folder (made, with a first page, if it isn't there).
        case website(domain: String, folder: String)
        case dashboard(domain: String)
        case account(shortName: String, fullName: String, password: String)
        case share(ShareSpec, access: [ShareAccess])
        case app(AppRequest)
        case wordpress(WordPressRequest)
        case backup(BackupJob)

        var title: String {
            switch self {
            case .service(let id): "Set up \(Self.serviceNames[id] ?? id)"
            case .fileSharingOn: "Turn File Sharing on"
            case .certificate(let domains, _): "Get a certificate for \(domains.joined(separator: ", "))"
            case .website(let domain, _): "Make the website \(domain)"
            case .dashboard(let domain): "Turn the dashboard on at \(domain)"
            case .account(let shortName, _, _): "Make an account for \(shortName)"
            case .share(let spec, _): "Share \(spec.name)\(spec.timeMachine ? " for Time Machine" : "")"
            case .app(let request): "Install \(AppDefinition.named(request.appID)?.name ?? request.appID) at \(request.domain)"
            case .wordpress(let request): "Install \(request.isMediaWiki ? "MediaWiki" : "WordPress") at \(request.domain)"
            case .backup(let job): "Schedule the backup \(job.name)"
            }
        }

        static let serviceNames = ["apache": "Web", "php": "PHP", "mariadb": "MariaDB", "postgresql": "PostgreSQL", "containers": "Containers"]
    }

    // MARK: - The plan

    /// The steps for these answers, after checking them. Nothing is changed.
    func plan(_ answers: Answers) throws -> [Step] {
        let domain = answers.domain.lowercased().trimmingCharacters(in: .whitespaces)
        let email = answers.email.trimmingCharacters(in: .whitespaces)
        if asks.contains(.domain) {
            guard WebSite.isHostName(domain) else { throw MacServError("Enter the address it'll have, such as \(examples[self] ?? "www.example.com").") }
        }
        let wantsHTTPS = asks.contains(.https) && (answers.https || appIDs(answers).contains(where: Self.httpsOnly.contains))
        if asks.contains(.https), !answers.https, let app = appIDs(answers).first(where: Self.httpsOnly.contains) {
            throw MacServError("\(AppDefinition.named(app)?.name ?? app) only works over HTTPS. Leave HTTPS on: Let's Encrypt's certificates are free.")
        }
        // Let's Encrypt and the apps' administrators both need it.
        if wantsHTTPS || asks.contains(.admin) { try ManagedCertificate.validate(email: email) }
        if asks.contains(.admin) {
            if answers.adminPassword.count < 10 { throw MacServError("Use an administrator password of at least 10 characters.") }
        }
        var steps: [Step] = []
        let certificate: (String) -> [Step] = { wantsHTTPS ? [.certificate(domains: [$0], email: email)] : [] }

        switch self {
        case .homeServer:
            steps.append(.service("apache"))
            steps += certificate(domain)
            steps.append(.website(domain: domain, folder: WordPressRequest.defaultFolder(for: domain, appID: "site")))
            if answers.dashboard, asks.contains(.dashboard) {
                let dashboard = answers.dashboardDomain.lowercased().trimmingCharacters(in: .whitespaces)
                guard WebSite.isHostName(dashboard), dashboard != domain else {
                    throw MacServError("Enter a different address for the dashboard, such as status.example.com.")
                }
                steps.append(.dashboard(domain: dashboard))
            }

        case .fileServer:
            try ShareSpec.validate(name: answers.shareName)
            try ShareSpec.validate(path: answers.sharePath)
            guard !answers.people.isEmpty else { throw MacServError("Add the people who'll use it.") }
            var names = Set<String>()
            for person in answers.people {
                let spec = NewAccountSpec(shortName: person.shortName, fullName: person.fullName)
                try spec.validate()
                try DirectorySpec.validate(password: person.password)
                guard names.insert(person.shortName).inserted else { throw MacServError("\(person.shortName) is in the list twice.") }
            }
            steps.append(.fileSharingOn)
            steps += answers.people.map { .account(shortName: $0.shortName, fullName: $0.fullName, password: $0.password) }
            let everyone = answers.people.map { ShareAccess(kind: .user, name: $0.shortName, level: .readWrite) }
            steps.append(.share(ShareSpec(name: answers.shareName, path: answers.sharePath, encrypted: true), access: everyone))
            if answers.timeMachine {
                try ShareSpec.validate(path: answers.timeMachinePath)
                guard answers.timeMachinePath != answers.sharePath else { throw MacServError("Use a separate folder for Time Machine, ideally on another disk.") }
                steps.append(.share(ShareSpec(name: "Time Machine", path: answers.timeMachinePath, encrypted: true, timeMachine: true), access: everyone))
            }

        case .photos, .passwords:
            // Web first: Let's Encrypt checks the address through it.
            steps.append(.service("apache"))
            steps += certificate(domain)
            steps.append(.app(appRequest(answers, domain: domain, email: email)))

        case .teamDocs:
            steps.append(.service("apache"))
            if answers.docsApp == "mediawiki" { steps += [.service("php"), .service("mariadb")] }
            steps += certificate(domain)
            if answers.docsApp == "mediawiki" {
                steps.append(.wordpress(wordPressRequest(answers, appID: "mediawiki", domain: domain, email: email)))
            } else {
                steps.append(.app(appRequest(answers, domain: domain, email: email)))
            }

        case .website:
            guard !answers.title.trimmingCharacters(in: .whitespaces).isEmpty else { throw MacServError("Give the website a title.") }
            steps += [.service("apache"), .service("php"), .service("mariadb")]
            steps += certificate(domain)
            steps.append(.wordpress(wordPressRequest(answers, appID: "wordpress", domain: domain, email: email)))

        case .backups:
            var job = BackupJob()
            job.name = "Nightly server backup"
            job.kind = .copy
            job.sources = answers.backupSources
            job.destination = answers.backupDestination
            job.schedule = .daily(hour: answers.backupHour, minute: 0)
            job.runAsRoot = true
            job.mirrorDeletions = false
            guard answers.backupDestination.hasPrefix("/Volumes/") else {
                throw MacServError("Back up to another disk (one in /Volumes), so a failed disk doesn't take the backup with it.")
            }
            try job.validate()
            steps.append(.backup(job))
        }
        return steps
    }

    private var examples: [Wizard: String] {
        [.homeServer: "www.example.com", .photos: "photos.example.com", .website: "www.example.com",
         .teamDocs: "docs.example.com", .passwords: "vault.example.com"]
    }

    private func appRequest(_ answers: Answers, domain: String, email: String) -> AppRequest {
        var request = AppRequest()
        request.appID = appIDs(answers).first ?? ""
        request.domain = domain
        request.adminUser = answers.adminUser
        request.adminEmail = email
        request.adminPassword = answers.adminPassword
        return request
    }

    private func wordPressRequest(_ answers: Answers, appID: String, domain: String, email: String) -> WordPressRequest {
        var request = WordPressRequest()
        request.appID = appID
        request.domain = domain
        request.title = answers.title.isEmpty ? domain : answers.title.trimmingCharacters(in: .whitespaces)
        request.adminUser = answers.adminUser
        request.adminEmail = email
        request.adminPassword = answers.adminPassword
        request.folder = WordPressRequest.defaultFolder(for: domain, appID: appID)
        return request
    }

    /// Folders worth backing up that exist on this Mac: websites, apps' files, and the folders
    /// where MariaDB and PostgreSQL keep their nightly backups.
    static func suggestedBackupSources(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        [WordPressRequest.sitesFolder, "/Users/Shared/Apps", MariaDBPaths.backupsDirectory, PostgreSQLPaths.backupsDirectory].filter(exists)
    }

    /// A first page for a new website, so it shows something.
    static func firstPage(domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>\(escaped)</title></head>
        <body><h1>\(escaped)</h1><p>This website is ready. Put its files in this folder.</p></body></html>

        """
    }
}
#endif
