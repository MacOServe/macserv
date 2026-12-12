#if !SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Database servers already running on this Mac, found by asking the usual ports. MacServ Mini only looks: it can't start or manage them.
struct DatabasesView: View {
    @Environment(AppModel.self) private var model
    @State private var found: [DetectedDatabase] = []
    @State private var scanned = false

    /// The Valkey that's part of this app, if it runs on a port other than the usual one.
    private var ownValkeyPort: [Int] {
        (model.controller(id: "valkey")?.module as? ValkeyMiniModule).map { [$0.settings.port] } ?? []
    }

    var body: some View {
        Form {
            Section {
                if !scanned {
                    HStack { ProgressView().controlSize(.small); Text("Looking…") }
                } else if found.isEmpty {
                    Text("No database server answered on this Mac.").foregroundStyle(.secondary)
                }
                ForEach(found) { database in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label(database.kind.rawValue + (database.version.isEmpty ? "" : " \(database.version)"), systemImage: "cylinder.split.1x2.fill")
                                .font(.headline)
                            Spacer()
                            Text("127.0.0.1:\(database.port)").foregroundStyle(.secondary).monospacedDigit()
                            Button("Copy Address") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(database.connectionURL, forType: .string)
                            }
                        }
                        Text(database.connectionURL).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HStack {
                    Text("Running Now")
                    Spacer()
                    Button("Look Again") { Task { await scan() } }.buttonStyle(.link)
                }
            } footer: {
                Text("Websites that run PHP can use these straight away (the bundled PHP has the MySQL, PostgreSQL, Redis and SQLite drivers). MacServ Mini doesn't start or look after databases: use the full MacServ, Homebrew or Docker for that. SQLite needs nothing running: a PHP site can keep a database file in its own folder.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Databases")
        .task {
            while !Task.isCancelled {
                await scan()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func scan() async {
        let extra = ownValkeyPort
        found = await Task.detached { DatabaseProbe.scan(extraValkeyPorts: extra) }.value
        scanned = true
    }
}
#endif
