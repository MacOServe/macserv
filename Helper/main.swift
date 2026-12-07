import Foundation

// MacServHelper: the privileged (root) half of MacServ.
// launchd starts it on demand when the app connects to its Mach service, and it exits again
// once it has been idle for a while, so a rebuilt app never talks to a stale helper for long.

final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Only touched on the main queue.
    private var activeConnections = 0
    private let idleExitDelay: TimeInterval = 30

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: MacServHelperProtocol.self)
        connection.exportedObject = HelperService()
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async { self?.connectionEnded() }
        }
        DispatchQueue.main.async { self.activeConnections += 1 }
        connection.resume()
        return true
    }

    private func connectionEnded() {
        activeConnections -= 1
        guard activeConnections == 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + idleExitDelay) { [weak self] in
            if self?.activeConnections == 0 { exit(0) }
        }
    }
}

// Before anything connects: Apache's configuration check needs this folder to exist.
try? HelperService.ensureLogsDirectory()

let delegate = HelperListenerDelegate()
let listener = NSXPCListener(machServiceName: MSConstants.helperLabel)
// Only accept connections from the MacServ app: pinned to our team when the build has one, and
// otherwise to the exact app this helper came in (…/MacServ.app/Contents/MacOS/MacServHelper).
let appBundle = Bundle.main.executableURL?.resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
listener.setConnectionCodeSigningRequirement(
    CodeSigning.requirement(forIdentifier: MSConstants.appBundleIdentifier, adHocBundle: appBundle ?? URL(fileURLWithPath: "/nonexistent")))
listener.delegate = delegate
listener.resume()
dispatchMain()
