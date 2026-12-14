#if !SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Every website at a glance: whether it's answering, and a button to open it or copy its link.
struct WebsitesView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    @State private var up: Set<Int> = []

    private var web: CaddyModule? { model.controller(id: "caddy")?.module as? CaddyModule }
    private var sites: [WebSite] { (web?.sites ?? []).filter { !(web?.isInternal($0) ?? false) } }

    var body: some View {
        Form {
            Section {
                if sites.isEmpty {
                    Text("No websites yet. Add one in Web.").foregroundStyle(.secondary)
                }
                ForEach(sites) { site in
                    let link = Self.link(for: site)
                    let answering = site.isEnabled && up.contains(site.port)
                    HStack {
                        Image(systemName: "circle.fill").foregroundStyle(answering ? .green : (site.isEnabled ? .orange : .secondary)).imageScale(.small)
                            .help(answering ? "Answering" : (site.isEnabled ? "Turned on, but not answering. Is Web running?" : "Turned off"))
                        VStack(alignment: .leading) {
                            Text(Self.title(for: site)).font(.headline)
                            Text(link).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Settings") { ServiceNavigation.open("caddy", tab: .settings, site: site.id, selection: $selection) }
                            .help("Change this website in Web's settings")
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                        }
                        Button("Open") { if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
                            .disabled(!answering)
                    }
                }
            } header: {
                HStack {
                    Text("Websites")
                    Spacer()
                    Button("Add a Website…") { ServiceNavigation.open("caddy", tab: .settings, selection: $selection) }.buttonStyle(.link)
                }
            } footer: {
                Text("Green means the website is answering now.").foregroundStyle(.secondary)
            }
            Section {
                OpenAtLoginToggle()
            } footer: {
                Text("Websites only run while \(Edition.productName) is open. Opened at login, it stays in the menu bar without a window.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Websites")
        .task {
            while !Task.isCancelled {
                let ports = sites.map(\.port)
                up = await Task.detached { Set(ports.filter { ProxyPresets.isListening($0) }) }.value
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    static func title(for site: WebSite) -> String {
        site.isProxy ? "Forwards to \(site.proxyTarget)" : URL(fileURLWithPath: site.documentRoot).lastPathComponent
    }

    /// The address to open on this Mac: the website's own name if it has one.
    static func link(for site: WebSite) -> String {
        let host = CaddyfileRenderer.isHostName(site.domainName) ? site.domainName : "localhost"
        return "\(site.https ? "https" : "http")://\(host):\(site.port)/"
    }
}
#endif
