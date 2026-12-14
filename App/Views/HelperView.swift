#if SYSTEM_SERVICES
import SwiftUI

struct HelperView: View {
    @Environment(AppModel.self) private var model
    @State private var showingRemove = false
    @State private var fullDiskAccess: Bool?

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
            if helper.isReady {
                Section {
                    LabeledContent("Full Disk Access") {
                        HStack {
                            switch fullDiskAccess {
                            case true?: Text("On").foregroundStyle(.green)
                            case false?: Text("Off").foregroundStyle(.orange)
                            case nil: Text("Unknown").foregroundStyle(.secondary)
                            }
                            Button("Check Again") { Task { fullDiskAccess = await helper.hasFullDiskAccess() } }
                        }
                    }
                    if fullDiskAccess != true { FullDiskAccessHelp() }
                } footer: {
                    Text("Only needed to delete the hidden accounts MacServ makes for websites and apps, when you remove an app or MacServ: macOS doesn't let anything delete accounts without it. Without it, those accounts are left behind.")
                        .foregroundStyle(.secondary)
                }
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
        .task(id: helper.isReady) { if helper.isReady { fullDiskAccess = await helper.hasFullDiskAccess() } }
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
    @State private var fullDiskAccess: Bool?
    @State private var step: String?
    @State private var outcome: Uninstaller.Outcome?
    @State private var putBack = Uninstaller.PutBack()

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
                    if outcome.problems.contains(where: FullDiskAccess.isRefusal) {
                        Text("macOS didn't let MacServ delete some hidden accounts. They do no harm, but to delete one yourself, run sudo dscl . -delete /Users/NAME and then sudo dscl . -delete /Groups/NAME in Terminal, with the account's name from the list.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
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
                if fullDiskAccess == false {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Without Full Disk Access for its helper, MacServ can't delete its hidden accounts. Give it first to remove them too.")
                                .fixedSize(horizontal: false, vertical: true)
                            FullDiskAccessHelp()
                            Button("Check Again") { Task { fullDiskAccess = await model.helper.hasFullDiskAccess() } }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text("Put back in macOS:").bold().padding(.top, 4)
                Toggle("Energy settings to macOS's defaults, and no power schedule", isOn: $putBack.power)
                Toggle("macOS's own Apache, switched on (only if you used it before MacServ: it's off on a new Mac)", isOn: $putBack.apache)
                TextField("Type \(Self.word) to confirm", text: $confirmation)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Remove MacServ", role: .destructive) {
                        step = "Starting"
                        Task {
                            outcome = await Uninstaller.removeEverything(model: model, putBack: putBack) { step = $0 }
                        }
                    }
                    .disabled(confirmation != Self.word)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .interactiveDismissDisabled(step != nil)
        .task { fullDiskAccess = await model.helper.hasFullDiskAccess() }
    }
}
#endif
