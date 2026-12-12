import ServiceManagement
import SwiftUI

/// MacServ › Settings… (⌘,), also in the menu bar menu and the sidebar: how MacServ itself
/// behaves, which components are on, and its privileged helper.
struct SettingsView: View {
    enum Tab: String { case general, components, dashboard, helper }
    @AppStorage("settingsTab") private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            #if SYSTEM_SERVICES
            ComponentsView()
                .tabItem { Label("Components", systemImage: "square.stack.3d.up") }
                .tag(Tab.components)
            #endif
            #if DASHBOARD
            #if SYSTEM_SERVICES
            DashboardSettingsView()
                .tabItem { Label("Dashboard", systemImage: "square.grid.2x2") }
                .tag(Tab.dashboard)
            #else
            MiniDashboardSettingsView()
                .tabItem { Label("Dashboard", systemImage: "square.grid.2x2") }
                .tag(Tab.dashboard)
            #endif
            #endif
            #if SYSTEM_SERVICES
            HelperView()
                .tabItem { Label("Helper", systemImage: "lock.shield") }
                .tag(Tab.helper)
            #endif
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
                Toggle("Open \(Edition.productName) when I log in", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError { Text(loginError).foregroundStyle(.red).font(.callout) }
                Toggle("Show \(Edition.productName) in the menu bar", isOn: $showMenuBarExtra)
            } footer: {
                Text(Edition.usesSystemServices ? "Services keep running whether or not MacServ is open. Graphs, alerts and update checks only happen while it's open, in a window or the menu bar." : "Websites only run while \(Edition.productName) is open, in a window or the menu bar. They start again when it opens.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Notify me about alerts", isOn: $monitor.notificationsEnabled)
                    .onChange(of: monitor.notificationsEnabled) { _, on in if on { monitor.requestNotificationPermission() } }
                #if SYSTEM_SERVICES
                Toggle("Check for package updates daily", isOn: $monitor.dailyUpdateCheck)
                #endif
            } footer: {
                Text(Edition.usesSystemServices
                     ? "Alerts cover services that keep stopping, clashes, certificates near expiry, low disk space and updates for MacServ's packages. Update checks only look; upgrading is always your choice."
                     : "Alerts cover websites that keep stopping, clashes over ports and low disk space.")
                    .foregroundStyle(.secondary)
            }
            if AppUpdates.isOffered {
                @Bindable var updates = model.appUpdates
                Section {
                    Toggle("Check for new versions of \(Edition.productName) daily", isOn: $updates.checksDaily)
                    LabeledContent("This version", value: updates.current?.description ?? "Unknown")
                    HStack {
                        if updates.isChecking {
                            ProgressView().controlSize(.small)
                        } else if let error = updates.lastError {
                            Text(error).foregroundStyle(.red).font(.callout)
                        } else if let version = updates.available?.version {
                            Text("\(Edition.productName) \(version.description) is available.")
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
