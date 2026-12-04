import SwiftUI

struct HelperView: View {
    @Environment(AppModel.self) private var model

    private var helper: HelperClient { model.helper }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    HStack {
                        Text(statusText).foregroundStyle(helper.isReady ? .green : .orange)
                        if let version = helper.reportedProtocolVersion {
                            Text("· version \(version)").foregroundStyle(.secondary)
                        }
                    }
                }
                if helper.isOutdated, let deadline = helper.replacementDeadline {
                    HelperReplacementCountdown(deadline: deadline)
                }
                if let note {
                    Text(note).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack {
                    switch helper.registration {
                    case .enabled:
                        if helper.isUnresponsive {
                            Button("Open Login Items…") { helper.openLoginItemsSettings() }
                                .buttonStyle(.borderedProminent)
                            Button("Repair Helper") { Task { await helper.repair() } }
                        }
                        Button("Unregister") { Task { await helper.unregister() } }
                    case .requiresApproval:
                        Button("Open Login Items…") { helper.openLoginItemsSettings() }
                            .buttonStyle(.borderedProminent)
                        Button("Check Again") { Task { await helper.refresh() } }
                    default:
                        Button("Enable Helper") { Task { await helper.register() } }
                    }
                }
                if let error = helper.lastError {
                    Text(error).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
                }
            } header: {
                Text("Helper (runs as root to start services and write their settings)")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Helper")
        .task { await helper.refresh() }
    }

    /// One line for whatever needs saying.
    private var note: String? {
        if helper.registration == .requiresApproval || helper.isUnresponsive {
            return "Turn on MacServ under “Allow in the Background” in Login Items."
        }
        if helper.isOutdated, helper.replacementDeadline == nil {
            return "From a different build: click Unregister, then Enable Helper."
        }
        if helper.teamIdentifier == nil {
            return "Unsigned build: macOS asks for approval again after each rebuild."
        }
        return nil
    }

    private var statusText: String {
        if helper.isUnresponsive { return "Not responding — needs turning on in System Settings" }
        if helper.isOutdated { return helper.replacementDeadline == nil ? "Running an older version" : "Being replaced by the updated version" }
        switch helper.registration {
        case .enabled: return helper.isReady ? "Enabled" : "Enabled, but not responding"
        case .requiresApproval: return "Waiting for your approval"
        case .notRegistered: return "Not enabled"
        case .notFound: return "Not found in the app bundle"
        case .unknown: return "Checking…"
        }
    }
}
