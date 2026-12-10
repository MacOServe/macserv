import Foundation

/// Settings › Email: one mail server for everything MacServ sends, and who gets alerts.
/// Saved as mail.json; the password is in your login keychain (`MailSettings.keychainAccount`).
struct MailSettings: Codable, Equatable, Sendable {
    static let settingsName = "mail"
    static let keychainAccount = "Mail server"

    /// Which alerts are emailed.
    enum AlertLevel: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Warnings and anything critical: services stopping, certificates, disk space.
        case warnings
        /// Everything Overview shows, including reminders and updates waiting.
        case all
        var id: Self { self }
        var title: String {
            switch self {
            case .warnings: "Warnings and critical alerts"
            case .all: "Every alert"
            }
        }
        func includes(_ severity: ServerAlert.Severity) -> Bool {
            self == .all || severity != .info
        }
    }

    var server: MailServer?
    /// Empty: alerts aren't emailed.
    var alertsTo = ""
    var alertLevel = AlertLevel.warnings

    var emailsAlerts: Bool { server != nil && !alertsTo.isEmpty }

    func validate() throws {
        try server?.validate()
        if !alertsTo.isEmpty {
            guard server != nil else { throw MacServError("Set up the mail server before choosing who gets alerts.") }
            guard MailServer.isAddress(alertsTo) else { throw MacServError("“\(alertsTo)” isn't an email address.") }
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decodeIfPresent(MailServer.self, forKey: .server)
        alertsTo = try c.decodeIfPresent(String.self, forKey: .alertsTo) ?? ""
        alertLevel = (try? c.decodeIfPresent(AlertLevel.self, forKey: .alertLevel)) ?? .warnings
    }

    private enum CodingKeys: String, CodingKey { case server, alertsTo, alertLevel }
}

/// What alert emails say, and when one is due.
enum AlertMail {
    /// The same alert is emailed at most this often, however often it comes and goes.
    static let repeatAfter: TimeInterval = 6 * 3600

    /// The new alerts to email now: the level allows them, and each wasn't emailed recently.
    static func due(_ alerts: [ServerAlert], level: MailSettings.AlertLevel, lastSent: [String: Date], now: Date = Date()) -> [ServerAlert] {
        alerts.filter { alert in
            level.includes(alert.severity) && lastSent[alert.id].map { now.timeIntervalSince($0) >= repeatAfter } ?? true
        }
    }

    static func subject(_ alerts: [ServerAlert], server: String) -> String {
        alerts.count == 1 ? "\(server): \(alerts[0].title)" : "\(server): \(alerts.count) alerts"
    }

    static func body(_ alerts: [ServerAlert], server: String) -> String {
        var lines = ["MacServ on \(server) has \(alerts.count == 1 ? "an alert" : "\(alerts.count) alerts"):", ""]
        for alert in alerts {
            let label = switch alert.severity {
            case .critical: "Critical"
            case .warning: "Warning"
            case .info: "Note"
            }
            lines.append("\(label): \(alert.title)")
            if !alert.message.isEmpty { lines.append(alert.message) }
            lines.append("")
        }
        lines.append("Open MacServ's Overview for more. You get these because of Settings › Email in MacServ.")
        return lines.joined(separator: "\n")
    }
}
