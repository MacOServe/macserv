#if SYSTEM_SERVICES
import Foundation
import Observation

/// Settings › Email: the mail server MacServ sends through, and emailing alerts.
@MainActor @Observable
final class MailStore {
    private(set) var settings: MailSettings
    /// The last time each alert was emailed (in memory: a restart of MacServ may send one again).
    private var lastSent: [String: Date] = [:]
    /// The last sending error, shown in Settings › Email.
    private(set) var lastError: String?
    private let activity: ActivityLog
    /// Called after the settings change (AppModel passes them on to Sign-in).
    var onChange: (@MainActor () async -> Void)?

    /// `legacy`: Sign-in's own mail server from before Settings › Email, used once to fill it in.
    init(activity: ActivityLog, legacy: MailServer? = nil) {
        self.activity = activity
        if let saved = SettingsFile.load(MailSettings.self, name: MailSettings.settingsName) {
            settings = saved
        } else {
            settings = MailSettings()
            if var legacy {
                legacy.senderName = "MacServ"
                settings.server = legacy
                try? SettingsFile.save(settings, name: MailSettings.settingsName)
            }
        }
    }

    var password: String? { Keychain.password(for: MailSettings.keychainAccount) }

    /// The server wants a login but the keychain has no password (such as after moving the
    /// settings from Sign-in, whose copy MacServ can't read).
    var needsPassword: Bool { settings.server?.needsPassword == true && password == nil }

    /// Saves the settings; a non-empty `password` replaces the saved one.
    func save(_ updated: MailSettings, password newPassword: String?) async throws {
        try updated.validate()
        if let server = updated.server, server.needsPassword {
            if let newPassword, !newPassword.isEmpty {
                try MailServer.validate(password: newPassword)
                try Keychain.setPassword(newPassword, for: MailSettings.keychainAccount)
            } else if password == nil {
                throw MacServError("Enter the mail server's password.")
            }
        } else {
            Keychain.deletePassword(for: MailSettings.keychainAccount)
        }
        try SettingsFile.save(updated, name: MailSettings.settingsName)
        settings = updated
        lastError = nil
        activity.add("Email", updated.server.map { "Mail server set to \($0.host)." } ?? "Mail server removed.")
        await onChange?()
    }

    /// A test, with the password typed (if any) or the saved one.
    func sendTest(_ server: MailServer, password typed: String, to recipient: String) async throws {
        try await server.sendTest(password: typed.isEmpty ? (password ?? "") : typed, to: recipient)
    }

    /// Emails alerts that have just appeared, if Settings › Email says to.
    func send(newAlerts alerts: [ServerAlert]) async {
        guard settings.emailsAlerts, let server = settings.server else { return }
        let due = AlertMail.due(alerts, level: settings.alertLevel, lastSent: lastSent)
        guard !due.isEmpty else { return }
        let now = Date()
        for alert in due { lastSent[alert.id] = now }
        let name = Host.current().localizedName ?? "this Mac"
        do {
            try await server.send(subject: AlertMail.subject(due, server: name), body: AlertMail.body(due, server: name),
                                  to: settings.alertsTo, password: password ?? "")
            lastError = nil
        } catch {
            // Said once in Activity, not every time.
            if lastError == nil { activity.add("Email", "Couldn't email an alert: \(error.localizedDescription)", isError: true) }
            lastError = error.localizedDescription
        }
    }
}
#endif
