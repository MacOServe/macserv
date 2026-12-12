#if SYSTEM_SERVICES
import SwiftUI

struct HelperView: View {
    @Environment(AppModel.self) private var model
    @State private var showingRemove = false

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
            Section {
                HStack {
                    Text("Undo everything MacServ set up on this Mac, before you delete the app.")
                    Spacer()
                    Button("Remove MacServ from This Mac…", role: .destructive) { showingRemove = true }
                        .disabled(!helper.isReady)
                }
            } footer: {
                Text("To stop using MacServ for a while instead, stop its services and keep everything as it is.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingRemove) { RemoveMacServView() }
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

/// Confirms, then runs the uninstaller and shows what happened.
private struct RemoveMacServView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation = ""
    @State private var step: String?
    @State private var outcome: Uninstaller.Outcome?

    private static let word = "REMOVE"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let outcome {
                Text(outcome.problems.isEmpty ? "MacServ has been removed" : "MacServ has been removed, with some problems").font(.title2)
                if outcome.problems.isEmpty {
                    Text("Quit MacServ and move it to the Bin. If you installed it with Homebrew, run brew uninstall --cask macserv instead.")
                } else {
                    Text("These weren't removed. The activity log has them too:")
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(outcome.problems, id: \.self) { Text("• " + $0).textSelection(.enabled) }
                        }
                    }
                    .frame(maxHeight: 160)
                }
                HStack {
                    Spacer()
                    Button("Quit MacServ") { NSApplication.shared.terminate(nil) }
                        .keyboardShortcut(.defaultAction)
                }
            } else if let step {
                Text("Removing MacServ…").font(.title2)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(step)
                }
                Text("This can take a few minutes. Keep MacServ open.").foregroundStyle(.secondary)
            } else {
                Text("Remove MacServ from this Mac?").font(.title2)
                Text("This deletes:").bold()
                ForEach(Uninstaller.removes, id: \.self) { Text("• " + $0) }
                Text("It keeps:").bold().padding(.top, 4)
                ForEach(Uninstaller.keeps, id: \.self) { Text("• " + $0) }
                Text("Databases and apps' data can't be recovered afterwards. Back up anything you need first.")
                    .foregroundStyle(.red)
                TextField("Type \(Self.word) to confirm", text: $confirmation)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Remove MacServ", role: .destructive) {
                        step = "Starting"
                        Task {
                            outcome = await Uninstaller.removeEverything(model: model) { step = $0 }
                        }
                    }
                    .disabled(confirmation != Self.word)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .interactiveDismissDisabled(step != nil)
    }
}
#endif
