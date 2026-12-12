import SwiftUI

@main
struct MacServApp: App {
    #if !SYSTEM_SERVICES
    @NSApplicationDelegateAdaptor(LoginLaunchDelegate.self) private var loginDelegate
    #endif
    @State private var model = AppModel()
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    var body: some Scene {
        WindowGroup(Edition.productName, id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .task {
                    await model.start()
                    #if !SYSTEM_SERVICES
                    LoginLaunchDelegate.hideWindowIfStartedAtLogin()
                    #endif
                }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        Window("\(Edition.productName) Help", id: "help") {
            HelpView()
        }
        .commands {
            CommandGroup(replacing: .help) {
                HelpMenuButton()
            }
            if AppUpdates.isOffered {
                CommandGroup(after: .appInfo) {
                    CheckForUpdatesButton(updates: model.appUpdates)
                }
            }
        }

        // Keeps MacServ watching (graphs, alerts, update checks) with its window closed.
        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.monitor.alerts.contains { $0.severity >= .warning } ? "exclamationmark.triangle" : "server.rack")
                .task { await model.start() }
        }
    }
}

private struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(model.activeServices) { controller in
            Text("\(controller.module.displayName): \(controller.state.title)")
        }
        if model.keepAwake.isOn {
            Text("Preventing sleep")
        }
        if !model.monitor.alerts.isEmpty {
            Divider()
            ForEach(model.monitor.alerts.prefix(5)) { alert in
                Text("\(alert.severity.label): \(alert.title)")
            }
        }
        if let version = model.appUpdates.available?.version {
            Divider()
            Button("\(Edition.productName) \(version.description) Is Available…") { model.appUpdates.openReleasePage() }
        }
        Divider()
        Button("Open \(Edition.productName)") {
            openWindow(id: "main")
            NSApp.activate()
        }
        SettingsLink { Text("Settings…") }
        Button("\(Edition.productName) Help") {
            openWindow(id: "help")
            NSApp.activate()
        }
        Divider()
        Button("Quit \(Edition.productName)") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// Help › MacServ Help (⌘?).
private struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("\(Edition.productName) Help") { openWindow(id: "help") }
            .keyboardShortcut("?", modifiers: .command)
    }
}
