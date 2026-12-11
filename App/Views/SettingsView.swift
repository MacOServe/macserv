import ServiceManagement
import SwiftUI

/// MacServ › Settings… (⌘,), also in the menu bar menu and the sidebar: how MacServ itself
/// behaves, which components are on, and its privileged helper.
struct SettingsView: View {
    enum Tab: String { case general, components, email, dashboard, move, helper }
    @AppStorage("settingsTab") private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            ComponentsView()
                .tabItem { Label("Components", systemImage: "square.stack.3d.up") }
                .tag(Tab.components)
            EmailSettingsView()
                .tabItem { Label("Email", systemImage: "envelope") }
                .tag(Tab.email)
            #if DASHBOARD
            DashboardSettingsView()
                .tabItem { Label("Dashboard", systemImage: "square.grid.2x2") }
                .tag(Tab.dashboard)
            #endif
            MoveSettingsView()
                .tabItem { Label("Move", systemImage: "arrow.right.doc.on.clipboard") }
                .tag(Tab.move)
            HelperView()
                .tabItem { Label("Helper", systemImage: "lock.shield") }
                .tag(Tab.helper)
        }
        .frame(width: 600, height: 560)
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var monitor = model.monitor
        Form {
            Section {
                Toggle("Open MacServ when I log in", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                        Task { await model.monitor.refreshReadiness() }
                    }
                if let loginError { Text(loginError).foregroundStyle(.red).font(.callout) }
                Toggle("Show MacServ in the menu bar", isOn: $showMenuBarExtra)
            } footer: {
                Text("Services keep running whether or not MacServ is open. Graphs, alerts and update checks only happen while it's open, in a window or the menu bar.")
                    .foregroundStyle(.secondary)
            }
            AfterRestartSection(monitor: monitor)
            Section {
                Toggle("Notify me about alerts", isOn: $monitor.notificationsEnabled)
                    .onChange(of: monitor.notificationsEnabled) { _, on in if on { monitor.requestNotificationPermission() } }
                Toggle("Check for package updates daily", isOn: $monitor.dailyUpdateCheck)
            } footer: {
                Text("Alerts cover services that keep stopping, clashes, certificates near expiry, low disk space and updates for MacServ's packages. Update checks only look; upgrading is always your choice.")
                    .foregroundStyle(.secondary)
            }
            if AppUpdates.isOffered {
                @Bindable var updates = model.appUpdates
                Section {
                    Toggle("Check for new versions of MacServ daily", isOn: $updates.checksDaily)
                    LabeledContent("This version", value: updates.current?.description ?? "Unknown")
                    HStack {
                        if updates.isChecking {
                            ProgressView().controlSize(.small)
                        } else if let error = updates.lastError {
                            Text(error).foregroundStyle(.red).font(.callout)
                        } else if let version = updates.available?.version {
                            Text("MacServ \(version.description) is available.")
                            Button("What's New…") { updates.openReleasePage() }
                        } else if let checked = updates.lastChecked {
                            Text("Up to date (checked \(checked.formatted(.relative(presentation: .named))))").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Check Now") { Task { await updates.check() } }
                            .disabled(updates.isChecking)
                    }
                } footer: {
                    Text("Looks at MacServ's releases on GitHub. Updating is your choice: download the new version, or use Homebrew if it installed MacServ. A beta is offered newer betas as well as releases.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Whether the server comes back by itself after a restart or a power cut. Container apps run as
/// you, so they need you logged in (automatic login) and MacServ open; macOS services don't.
private struct AfterRestartSection: View {
    let monitor: Monitor
    @Environment(\.openURL) private var openURL

    var body: some View {
        let user = NSUserName()
        Section {
            if let readiness = monitor.readiness {
                row(readiness.autoLoginUser == user && !readiness.autoLoginBlockedByProfile,
                    readiness.autoLoginBlockedByProfile ? "Automatic login is turned off by a profile"
                        : readiness.autoLoginUser == user ? "Logs in as you automatically"
                        : readiness.autoLoginUser.map { "Logs in automatically as “\($0)”" } ?? "Doesn't log in automatically") {
                    Button("Users & Groups…") { open("com.apple.Users-Groups-Settings.extension") }
                }
                row(!readiness.fileVaultOn, readiness.fileVaultOn ? "FileVault is on, so automatic login can't be" : "FileVault is off") {
                    if readiness.fileVaultOn { Button("FileVault…") { open("com.apple.settings.PrivacySecurity.extension?FileVault") } }
                }
                row(readiness.opensAtLogin, readiness.opensAtLogin ? "MacServ opens when you log in" : "MacServ doesn't open when you log in") { EmptyView() }
                if let power = readiness.restartsAfterPowerFailure {
                    row(power, power ? "Starts up again after a power cut" : "Stays off after a power cut (This Mac › Power)") { EmptyView() }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        } header: {
            Text("After a Restart")
        } footer: {
            Text("Websites, databases and other macOS services start by themselves. Container apps run as you, so they only come back once you're logged in and MacServ is open: that needs automatic login, which macOS doesn't allow while FileVault is on. Automatic login means anyone who can reach the Mac gets your account, so keep it somewhere safe.")
                .foregroundStyle(.secondary)
        }
        .task { await monitor.refreshReadiness() }
    }

    private func row(_ good: Bool, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack {
            Label(text, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(good ? Color.green : Color.orange)
            Spacer()
            action()
        }
    }

    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { openURL(url) }
    }
}
