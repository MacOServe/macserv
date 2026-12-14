#if !SYSTEM_SERVICES
import ServiceManagement
import SwiftUI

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
