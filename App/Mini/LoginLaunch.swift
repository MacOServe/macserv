#if !SYSTEM_SERVICES
import AppKit
import ServiceManagement
import SwiftUI

/// Whether macOS opened the app because the user logged in (rather than the user opening it), so it can stay in the menu bar instead of putting a window on screen.
@MainActor
final class LoginLaunchDelegate: NSObject, NSApplicationDelegate {
    static private(set) var startedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        Self.startedAtLogin = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// Closes the window the app opens by itself, once, when it was started at login and the menu bar item is there to come back through.
    static func hideWindowIfStartedAtLogin() {
        guard startedAtLogin, UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool ?? true else { return }
        startedAtLogin = false
        for window in NSApp.windows where window.canBecomeMain && !(window is NSPanel) { window.close() }
    }
}

/// The "open at login" switch, shown where people look for it as well as in Settings.
struct OpenAtLoginToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled
    @State private var message: String?

    var body: some View {
        Toggle("Open \(Edition.productName) when I log in", isOn: $enabled)
            .onChange(of: enabled) { _, on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    message = SMAppService.mainApp.status == .requiresApproval ? "Allow it in System Settings > General > Login Items." : nil
                } catch {
                    message = error.localizedDescription
                    enabled = SMAppService.mainApp.status == .enabled
                }
            }
        if let message { Text(message).font(.callout).foregroundStyle(.red) }
    }
}
#endif
