import AppKit
import SwiftUI

/// macOS only lets the helper delete accounts (when removing an app or MacServ) if the helper
/// itself, MacServHelper inside the app, has Full Disk Access. Giving it to the MacServ app
/// isn't enough: macOS checks the helper.
enum FullDiskAccess {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!

    /// The helper program, to drag into the Full Disk Access list.
    static var helperURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/MacServHelper") }

    /// The helper's message when macOS refused it.
    static func isRefusal(_ message: String?) -> Bool {
        message?.contains(MSConstants.fullDiskAccessAdvice) == true
    }

    static func openSettings() { NSWorkspace.shared.open(settingsURL) }
    static func showHelper() { NSWorkspace.shared.activateFileViewerSelecting([helperURL]) }
}

/// The steps and buttons, wherever MacServ needs Full Disk Access.
struct FullDiskAccessHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In System Settings › Privacy & Security › Full Disk Access, drag in MacServHelper (Show Helper finds it inside the MacServ app) and make sure it's on. Only the helper needs it, and only to delete accounts.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Full Disk Access…") { FullDiskAccess.openSettings() }
                Button("Show Helper") { FullDiskAccess.showHelper() }
            }
        }
    }
}
