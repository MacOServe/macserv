import ServiceManagement
import SwiftUI

/// MacServ › Settings… (⌘,), also in the menu bar menu and the sidebar: how MacServ itself
/// behaves, which components are on, and its privileged helper.
struct SettingsView: View {
    enum Tab: String { case general, components, helper }
    @AppStorage("settingsTab") private var tab = Tab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            ComponentsView()
                .tabItem { Label("Components", systemImage: "square.stack.3d.up") }
                .tag(Tab.components)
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
                    }
                if let loginError { Text(loginError).foregroundStyle(.red).font(.callout) }
                Toggle("Show MacServ in the menu bar", isOn: $showMenuBarExtra)
            } footer: {
                Text("Services keep running whether or not MacServ is open. Graphs, alerts and update checks only happen while it's open, in a window or the menu bar.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Notify me about alerts", isOn: $monitor.notificationsEnabled)
                    .onChange(of: monitor.notificationsEnabled) { _, on in if on { monitor.requestNotificationPermission() } }
                Toggle("Check for package updates daily", isOn: $monitor.dailyUpdateCheck)
            } footer: {
                Text("Alerts cover services that keep stopping, clashes, certificates near expiry, low disk space and updates for MacServ's packages. Update checks only look; upgrading is always your choice.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
