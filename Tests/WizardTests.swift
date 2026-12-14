#if SYSTEM_SERVICES
import Foundation
import Testing

struct WizardTests {
    static func answers(_ change: (inout Wizard.Answers) -> Void = { _ in }) -> Wizard.Answers {
        var answers = Wizard.Answers()
        answers.domain = "WWW.Example.com "
        answers.email = "me@example.com"
        answers.adminPassword = "a-long-password"
        answers.title = "My site"
        answers.dashboardDomain = "status.example.com"
        change(&answers)
        return answers
    }

    @Test func homeServer() throws {
        let steps = try Wizard.homeServer.plan(Self.answers())
        let expected: [Wizard.Step] = [
            .service("apache"),
            .certificate(domains: ["www.example.com"], email: "me@example.com"),
            .website(domain: "www.example.com", folder: "/Users/Shared/Sites/www.example.com"),
        ] + (Wizard.hasDashboard ? [.dashboard(domain: "status.example.com")] : [])
        #expect(steps == expected)
        let plain = try Wizard.homeServer.plan(Self.answers { $0.https = false; $0.dashboard = false })
        #expect(plain == [.service("apache"), .website(domain: "www.example.com", folder: "/Users/Shared/Sites/www.example.com")])
        if Wizard.hasDashboard {
            #expect(throws: MacServError.self) { try Wizard.homeServer.plan(Self.answers { $0.dashboardDomain = "www.example.com" }) }
        }
        #expect(throws: MacServError.self) { try Wizard.homeServer.plan(Self.answers { $0.domain = "not a name" }) }
        #expect(throws: MacServError.self) { try Wizard.homeServer.plan(Self.answers { $0.email = "" }) }
    }

    @Test func fileServer() throws {
        let people = [Wizard.Person(shortName: "sam", fullName: "Sam Smith", password: "pass-word-1"),
                      Wizard.Person(shortName: "alex", fullName: "Alex Jones", password: "pass-word-2")]
        let steps = try Wizard.fileServer.plan(Self.answers { $0.people = people; $0.timeMachinePath = "/Volumes/Backup/Time Machine" })
        #expect(steps.first == .fileSharingOn)
        #expect(steps.contains(.account(shortName: "sam", fullName: "Sam Smith", password: "pass-word-1")))
        let shares = steps.compactMap { step -> ShareSpec? in if case .share(let spec, _) = step { return spec } else { return nil } }
        let names = shares.map(\.name), timeMachine = shares.map(\.timeMachine), encrypted = shares.allSatisfy(\.encrypted)
        #expect(names == ["Office", "Time Machine"])
        #expect(timeMachine == [false, true])
        #expect(encrypted)
        if case .share(_, let access) = steps.last {
            let names = access.map(\.name), readWrite = access.allSatisfy { $0.level == .readWrite }
            #expect(names == ["sam", "alex"] && readWrite)
        }
        // Nobody, the same person twice, or Time Machine in the shared folder.
        #expect(throws: MacServError.self) { try Wizard.fileServer.plan(Self.answers()) }
        #expect(throws: MacServError.self) { try Wizard.fileServer.plan(Self.answers { $0.people = [people[0], people[0]]; $0.timeMachine = false }) }
        #expect(throws: MacServError.self) { try Wizard.fileServer.plan(Self.answers { $0.people = people; $0.timeMachinePath = $0.sharePath }) }
        #expect(throws: (any Error).self) { try Wizard.fileServer.plan(Self.answers { $0.people = people; $0.sharePath = "/etc" }) }
    }

    @Test func apps() throws {
        let photos = try Wizard.photos.plan(Self.answers())
        #expect(photos.count == 3)
        guard case .app(let request) = photos.last else { Issue.record("No app step"); return }
        #expect(request.appID == "immich" && request.domain == "www.example.com" && request.adminEmail == "me@example.com")
        // Immich and Vaultwarden need HTTPS.
        #expect(throws: MacServError.self) { try Wizard.passwords.plan(Self.answers { $0.https = false }) }
        #expect(throws: MacServError.self) { try Wizard.photos.plan(Self.answers { $0.adminPassword = "short" }) }

        let wordpress = try Wizard.website.plan(Self.answers())
        #expect(Array(wordpress.prefix(3)) == [.service("apache"), .service("php"), .service("mariadb")])
        guard case .wordpress(let wp) = wordpress.last else { Issue.record("No WordPress step"); return }
        #expect(wp.appID == "wordpress" && wp.title == "My site" && wp.folder == "/Users/Shared/Sites/www.example.com")

        let wiki = try Wizard.teamDocs.plan(Self.answers { $0.docsApp = "mediawiki" })
        guard case .wordpress(let mw) = wiki.last else { Issue.record("No MediaWiki step"); return }
        #expect(mw.isMediaWiki)
        let docs = try Wizard.teamDocs.plan(Self.answers { $0.docsApp = "docmost" })
        let hasPHP = docs.contains(.service("php"))
        #expect(!hasPHP)
        guard case .app(let docmost) = docs.last else { Issue.record("No Docmost step"); return }
        #expect(docmost.appID == "docmost")
    }

    @Test func backups() throws {
        let steps = try Wizard.backups.plan(Self.answers { $0.backupSources = ["/Users/Shared/Sites"]; $0.backupDestination = "/Volumes/Backup/Server" })
        guard case .backup(let job) = steps.first else { Issue.record("No backup step"); return }
        #expect(job.schedule == .daily(hour: 4, minute: 0) && job.kind == .copy && job.runAsRoot)
        #expect(throws: MacServError.self) {
            try Wizard.backups.plan(Self.answers { $0.backupSources = ["/Users/Shared/Sites"]; $0.backupDestination = "/Users/Shared/Backup" })
        }
        #expect(throws: MacServError.self) { try Wizard.backups.plan(Self.answers { $0.backupDestination = "/Volumes/Backup" }) }
        let suggested = Wizard.suggestedBackupSources { $0 == "/Users/Shared/Apps" || $0.hasSuffix("/postgresql/backups") }
        #expect(suggested.count == 2 && suggested.first == "/Users/Shared/Apps")
    }

    @Test func passwordsNeverInTitles() throws {
        let people = [Wizard.Person(shortName: "sam", fullName: "Sam", password: "secret-pass-1")]
        for wizard in Wizard.allCases {
            let steps = (try? wizard.plan(Self.answers { $0.people = people; $0.timeMachine = false; $0.backupSources = ["/Users/Shared/Sites"]; $0.backupDestination = "/Volumes/B/S" })) ?? []
            for step in steps { #expect(!step.title.contains("secret-pass-1") && !step.title.contains("a-long-password")) }
        }
    }

    @Test func firstPageEscapes() {
        let page = Wizard.firstPage(domain: "a<b")
        #expect(page.contains("a&lt;b"))
    }
}
#endif
