#if !SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Shortcuts to the parts of macOS that share this Mac, and the links to websites shared from here.
/// A sandboxed app can't change those settings itself, so each button opens System Settings at the right place.
struct SharingView: View {
    @Environment(AppModel.self) private var model

    private var host: String { ProcessInfo.processInfo.hostName }
    private var sharedSites: [WebSite] {
        guard let web = model.controller(id: "caddy")?.module as? CaddyModule else { return [] }
        return web.sites.filter { $0.isEnabled && $0.address.isEmpty && !web.isInternal($0) }
    }

    /// macOS's own services, as System Settings names them.
    private let services: [(title: String, detail: String, symbol: String, pane: String)] = [
        ("File Sharing", "Share folders with other Macs and PCs (SMB), and set who can connect.", "folder.badge.person.crop", "com.apple.Sharing-Settings.extension"),
        ("Remote Login", "Let you or others sign in over SSH and SFTP.", "terminal", "com.apple.Sharing-Settings.extension"),
        ("Screen Sharing", "View and control this Mac from another.", "display", "com.apple.Sharing-Settings.extension"),
        ("Printer Sharing", "Let other computers use printers connected to this Mac.", "printer", "com.apple.Sharing-Settings.extension"),
        ("Content Caching", "Keep Apple updates and iCloud content here for the other Apple devices on your network.", "icloud.and.arrow.down", "com.apple.Sharing-Settings.extension"),
        ("Firewall", "Allow or block connections to this Mac.", "flame", "com.apple.Network-Settings.extension"),
    ]

    var body: some View {
        Form {
            Section {
                LabeledContent("This Mac's name", value: host)
                Text("Other computers on your network reach this Mac at that name.").font(.caption).foregroundStyle(.secondary)
            } header: { Text("Your Address") }

            Section {
                if sharedSites.isEmpty {
                    Text("No website is shared yet. Turn on “Share on the local network” for a website in Web.").foregroundStyle(.secondary)
                }
                ForEach(sharedSites) { site in
                    let scheme = site.https ? "https" : "http"
                    let link = "\(scheme)://\(host):\(site.port)/"
                    HStack {
                        VStack(alignment: .leading) {
                            Text(site.isProxy ? "Forwards to \(site.proxyTarget)" : URL(fileURLWithPath: site.documentRoot).lastPathComponent).font(.headline)
                            Text(link).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                        }
                    }
                }
            } header: { Text("Websites Shared From Here") }

            Section {
                ForEach(services, id: \.title) { service in
                    HStack {
                        Label {
                            VStack(alignment: .leading) {
                                Text(service.title)
                                Text(service.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: service.symbol) }
                        Spacer()
                        Button("Open…") { open(service.pane) }
                    }
                }
            } header: {
                Text("macOS Sharing")
            } footer: {
                Text("macOS keeps these switches. MacServ Mini opens System Settings so you can change them; it can't change them itself.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Sharing")
    }

    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }
}
#endif
