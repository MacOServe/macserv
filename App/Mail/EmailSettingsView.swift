#if SYSTEM_SERVICES
import SwiftUI

/// Settings › Email: the mail server MacServ sends through (alerts, and Sign-in's messages),
/// and who gets alerts.
struct EmailSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var on = false
    @State private var server = MailServer()
    @State private var password = ""
    @State private var alertsOn = false
    @State private var alertsTo = ""
    @State private var alertLevel = MailSettings.AlertLevel.warnings
    @State private var testAddress = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var message: String?

    private var store: MailStore { model.mail }

    var body: some View {
        Form {
            Section {
                Toggle("Send email through a mail server", isOn: $on)
            } footer: {
                Text("MacServ can email you its alerts, and Sign-in uses the same server for its messages. Use your email provider's server (its SMTP settings), or a sending service.")
                    .foregroundStyle(.secondary)
            }

            if on {
                Section {
                    TextField("Server", text: $server.host, prompt: Text("smtp.example.com"))
                    Picker("Security", selection: $server.security) {
                        ForEach(MailServer.Security.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: server.security) { old, new in
                        if server.port == old.defaultPort { server.port = new.defaultPort }
                    }
                    TextField("Port", value: $server.port, format: .number.grouping(.never))
                    TextField("User name", text: $server.username, prompt: Text("Leave empty if the server doesn't need one"))
                    if !server.username.isEmpty {
                        SecureField("Password", text: $password,
                                    prompt: Text(store.password != nil ? "Saved (type to change)" : "Required"))
                    }
                    TextField("From address", text: $server.sender, prompt: Text("server@example.com"))
                    TextField("From name", text: $server.senderName)
                } header: {
                    Text("Mail server")
                } footer: {
                    Text(store.needsPassword
                         ? "Type the password again: it moved from Sign-in, which keeps its copy where MacServ can't read it. It's kept in your login keychain."
                         : "The password is kept in your login keychain.")
                        .foregroundStyle(store.needsPassword ? .orange : .secondary)
                }

                Section {
                    Toggle("Email alerts", isOn: $alertsOn)
                    if alertsOn {
                        TextField("To", text: $alertsTo, prompt: Text("you@example.com"))
                        Picker("Which", selection: $alertLevel) {
                            ForEach(MailSettings.AlertLevel.allCases) { Text($0.title).tag($0) }
                        }
                    }
                } header: {
                    Text("Alerts")
                } footer: {
                    Text("Sent when an alert first appears in Overview, at most every 6 hours for the same one. Like the other alerts, only while MacServ is open (in a window or the menu bar).")
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Send a test to", text: $testAddress, prompt: Text("you@example.com"))
                    HStack {
                        if let lastError = store.lastError {
                            Label("Last alert email failed: \(lastError)", systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Send Test Email") {
                            work {
                                try await store.sendTest(server, password: password, to: testAddress)
                                message = "Sent. Check \(testAddress)'s inbox (and junk folder)."
                            }
                        }
                        .disabled(isWorking || server.host.isEmpty || testAddress.isEmpty)
                    }
                } header: {
                    Text("Test")
                }
            }

            Section {
                HStack {
                    if isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Save") {
                        work {
                            try await store.save(edited, password: password.isEmpty ? nil : password)
                            password = ""
                            message = "Saved."
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || !changed)
                }
            }

            if let error { Section { Text(error).foregroundStyle(.red).textSelection(.enabled) } }
            if let message, error == nil { Section { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
    }

    private var edited: MailSettings {
        var settings = MailSettings()
        settings.server = on ? server : nil
        settings.alertsTo = on && alertsOn ? alertsTo.trimmingCharacters(in: .whitespaces) : ""
        settings.alertLevel = alertLevel
        return settings
    }

    private var changed: Bool { edited != store.settings || !password.isEmpty }

    private func load() {
        let settings = store.settings
        on = settings.server != nil
        server = settings.server ?? MailServer()
        alertsOn = !settings.alertsTo.isEmpty
        alertsTo = settings.alertsTo
        alertLevel = settings.alertLevel
    }

    private func work(_ body: @escaping () async throws -> Void) {
        Task {
            isWorking = true
            error = nil
            message = nil
            defer { isWorking = false }
            do { try await body() } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
