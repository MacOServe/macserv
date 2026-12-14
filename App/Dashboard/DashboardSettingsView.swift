#if DASHBOARD
#if SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Settings › Dashboard: turns the web dashboard on or off, and where it's found.
struct DashboardSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var domain = ""
    @State private var port = 80
    @State private var title = ""

    var body: some View {
        let store = model.dashboard
        let webInstalled = model.controller(id: "apache")?.isPackageInstalled == true
        Form {
            Section {
                if let url = store.address(model: model) {
                    LabeledContent("Address") {
                        HStack {
                            Text(url.absoluteString).textSelection(.enabled)
                            Button("Open") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                TextField("Address", text: $domain, prompt: Text(DashboardStore.suggestedDomain()))
                if let right = DashboardPaths.bonjourCorrection(for: chosenDomain, localHostName: DashboardStore.localHostName()) {
                    HStack {
                        Text("Other devices can't find “\(chosenDomain.lowercased())”: this Mac's Bonjour name is “\(right)” (System Settings › General › Sharing › Local hostname).")
                            .foregroundStyle(.orange).font(.callout)
                        Spacer()
                        Button("Use \(right)") { domain = right }
                    }
                }
                TextField("Port", value: $port, format: .number.grouping(.never))
                TextField("Title", text: $title, prompt: Text(Host.current().localizedName ?? "Server"))
                HStack {
                    if store.isWorking { ProgressView().controlSize(.small) }
                    if let error = store.lastError { Text(error).foregroundStyle(.red).font(.callout) }
                    Spacer()
                    if store.settings.isOn {
                        Button("Turn Off") { Task { await store.turnOff(model: model) } }
                        Button("Save") { Task { await store.turnOn(domain: chosenDomain, port: port, title: title, model: model) } }
                            .disabled(!changed)
                    } else {
                        Button("Turn On") { Task { await store.turnOn(domain: chosenDomain, port: port, title: title, model: model) } }
                            .disabled(!webInstalled)
                    }
                }
                .disabled(store.isWorking)
            } header: {
                Text("Web dashboard")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A page of tiles for this Mac's apps and websites, with the server's status: uptime, load, memory, disk, services and alerts. It only shows things; nothing on it changes the server.")
                    Text("Only this Mac and devices on the local network can open it. Its status is checked every minute, even when MacServ is closed; apps and alerts update while MacServ is open.")
                    if !webInstalled { Text("Install Web first: the dashboard is one of its websites.").foregroundStyle(.orange) }
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let settings = store.settings
            domain = settings.domain
            port = settings.port
            title = settings.title
        }
    }

    private var chosenDomain: String {
        domain.trimmingCharacters(in: .whitespaces).isEmpty ? DashboardStore.suggestedDomain() : domain
    }

    private var changed: Bool {
        let settings = model.dashboard.settings
        return chosenDomain.lowercased() != settings.domain || port != settings.port || title != settings.title
    }
}
#endif
#endif
