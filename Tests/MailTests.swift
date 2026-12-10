import Foundation
import Testing

struct MailTests {
    private var server: MailServer {
        var server = MailServer()
        server.host = "smtp.example.com"
        server.sender = "server@example.com"
        return server
    }

    @Test func settings() throws {
        var settings = MailSettings()
        try settings.validate()
        #expect(!settings.emailsAlerts)
        settings.alertsTo = "me@example.com"
        #expect(throws: MacServError.self) { try settings.validate() }
        settings.server = server
        try settings.validate()
        #expect(settings.emailsAlerts)
        for bad in ["me", "me@", "a b@example.com", "me@example.com\nBcc: x@y.zz"] {
            settings.alertsTo = bad
            #expect(throws: MacServError.self) { try settings.validate() }
        }
        // Saved before alert levels existed, or with one this version doesn't know.
        let old = try JSONDecoder().decode(MailSettings.self, from: Data(#"{"alertsTo":"me@example.com","alertLevel":"loud"}"#.utf8))
        #expect(old.alertLevel == .warnings && old.server == nil)
    }

    @Test func whichAlertsAreSent() {
        let now = Date()
        let info = ServerAlert(id: "a", severity: .info, title: "Updates", message: "")
        let warning = ServerAlert(id: "b", severity: .warning, title: "Disk", message: "")
        let critical = ServerAlert(id: "c", severity: .critical, title: "Stopped", message: "")
        #expect(AlertMail.due([info, warning, critical], level: .warnings, lastSent: [:], now: now).map(\.id) == ["b", "c"])
        #expect(AlertMail.due([info, warning], level: .all, lastSent: [:], now: now).map(\.id) == ["a", "b"])
        // The same alert isn't sent again within 6 hours, however often it comes back.
        #expect(AlertMail.due([warning], level: .all, lastSent: ["b": now.addingTimeInterval(-3600)], now: now).isEmpty)
        #expect(AlertMail.due([warning], level: .all, lastSent: ["b": now.addingTimeInterval(-7 * 3600)], now: now).count == 1)
    }

    @Test func alertMessage() {
        let alerts = [ServerAlert(id: "b", severity: .warning, title: "Low disk space", message: "4 GB left."),
                      ServerAlert(id: "c", severity: .critical, title: "MariaDB keeps stopping", message: "")]
        #expect(AlertMail.subject([alerts[0]], server: "Office Mac") == "Office Mac: Low disk space")
        #expect(AlertMail.subject(alerts, server: "Office Mac") == "Office Mac: 2 alerts")
        let body = AlertMail.body(alerts, server: "Office Mac")
        #expect(body.contains("Warning: Low disk space\n4 GB left.\n"))
        #expect(body.contains("Critical: MariaDB keeps stopping\n"))
    }

    @Test func messageFormat() {
        let message = MailServer.message(from: "MacServ <server@example.com>", to: "me@example.com",
                                         subject: "Café\nBcc: evil@example.com", body: "one\n.two", domain: "example.com")
        let lines = message.components(separatedBy: "\r\n")
        // The subject stays on one header line (encoded, as it isn't ASCII), so nothing can add headers.
        #expect(lines.contains { $0.hasPrefix("Subject: =?utf-8?B?") })
        #expect(!lines.contains { $0.hasPrefix("Bcc:") })
        #expect(lines.contains("Content-Type: text/plain; charset=utf-8"))
        // Left as it is: curl does SMTP's escaping of lines starting with a dot.
        #expect(lines.contains(".two"))
        #expect(MailServer.message(from: "a <s@example.com>", to: "me@example.com", subject: "Plain", body: "", domain: "example.com")
            .contains("\r\nSubject: Plain\r\n"))
    }

    @Test func addresses() {
        #expect(MailServer.isAddress("me@example.com"))
        #expect(MailServer.isAddress("first.last+tag@mail.example.co.uk"))
        for bad in ["me", "me@example", "me@@example.com", "me@example.com>", "a b@example.com", ""] {
            #expect(!MailServer.isAddress(bad))
        }
    }

    /// Sending to a server that isn't there fails with curl's reason, and doesn't hang.
    @Test(.timeLimit(.minutes(1)))
    func sendingReportsFailure() async throws {
        var server = server
        server.host = "127.0.0.1"
        server.port = AppRecipes.freePort(excluding: [])
        server.security = .none
        await #expect(throws: MacServError.self) {
            try await server.send(subject: "Hi", body: "Hello", to: "someone@example.test", password: "")
        }
    }
}
