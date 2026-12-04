import AppKit

/// MacServ should run from /Applications: its helper's approval is tied to where the app is,
/// and an app run from a disk image or Downloads would lose it when moved later.
enum ApplicationsFolder {
    static let destination = "/Applications/MacServ.app"

    /// True when MacServ should offer to move itself: not in /Applications, and not a build
    /// run from Xcode.
    static var shouldOfferMove: Bool {
        let path = Bundle.main.bundlePath
        return !path.hasPrefix("/Applications/") && !path.contains("/DerivedData/") && !path.contains("/Build/Products/")
    }

    /// Copies MacServ into /Applications (replacing an older copy), opens that copy and quits.
    @MainActor
    static func moveAndRelaunch() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination) {
            try manager.trashItem(at: URL(fileURLWithPath: destination), resultingItemURL: nil)
        }
        try manager.copyItem(atPath: Bundle.main.bundlePath, toPath: destination)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: destination), configuration: configuration) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
