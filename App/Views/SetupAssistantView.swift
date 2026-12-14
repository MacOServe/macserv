#if SYSTEM_SERVICES
import SwiftUI

/// First-run walkthrough: Homebrew, then the privileged helper.
/// Re-checks every couple of seconds, so it notices when the user finishes a step elsewhere.
struct SetupAssistantView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "server.rack").font(.system(size: 40))
                VStack(alignment: .leading) {
                    Text("Welcome to MacServ").font(.title.bold())
                    Text("Two things need setting up before MacServ can run services on this Mac, then choose what you'd like to use.")
                        .foregroundStyle(.secondary)
                }
            }

            step(1, title: "Homebrew", done: model.homebrew.isAvailable) {
                Text("MacServ installs and updates server software (Apache, PHP, MariaDB…) with Homebrew. To install Homebrew, paste this command into Terminal and follow its instructions. It will ask for your Mac's password.")
                Text(Homebrew.installCommand)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button(copied ? "Copied" : "Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Homebrew.installCommand, forType: .string)
                        copied = true
                    }
                    Button("Open Terminal") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                    }
                }
            }

            step(2, title: "Background helper", done: model.helper.isReady) {
                Text("A small helper runs as an administrator so MacServ can start services on standard ports such as 80. macOS asks you to allow it in System Settings.")
                switch model.helper.registration {
                case .requiresApproval:
                    Text(HelperClient.allowInBackgroundInstructions)
                        .foregroundStyle(.orange)
                    Button("Open Login Items Settings…") { model.helper.openLoginItemsSettings() }
                        .buttonStyle(.borderedProminent)
                case .enabled where model.helper.isUnresponsive:
                    Text(HelperClient.allowInBackgroundInstructions)
                        .foregroundStyle(.orange)
                    HStack {
                        Button("Open Login Items Settings…") { model.helper.openLoginItemsSettings() }
                            .buttonStyle(.borderedProminent)
                        Button("Repair Helper") { Task { await model.helper.repair() } }
                            .help("Re-registers the helper. Try this if turning it on in System Settings doesn't help.")
                    }
                case .enabled where model.helper.isOutdated:
                    Text("The helper running now is from an older build of MacServ. It will be replaced automatically within a minute.")
                        .foregroundStyle(.orange)
                case .enabled:
                    EmptyView()
                default:
                    Button("Enable Helper") { Task { await model.helper.register() } }
                }
                if let error = model.helper.lastError,
                   model.helper.registration != .requiresApproval, !model.helper.isUnresponsive {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "3.circle").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose what to use").font(.headline)
                    ForEach(Component.allCases) { component in
                        Toggle(isOn: Binding(
                            get: { model.components.isEnabled(component) },
                            set: { on in
                                // Switching off here is only for things that haven't been set up yet.
                                if on || !(model.controller(id: component.rawValue)?.isRunning ?? false) {
                                    model.components.set(component, enabled: on)
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(component.title)
                                Text(component.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("Nothing is installed until you click Install on a service. Change this later in Settings › Components.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "4.circle").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keep it running").font(.headline)
                    Text("A server should stay awake and come back by itself after a restart or a power cut. Settings › General › After a Restart shows what's set up; This Mac › Power stops it sleeping. Overview reminds you of anything left to do, including the next steps for apps you install.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SettingsLink { Text("Open Settings…") }
                }
            }

            HStack {
                if !model.isSetUp {
                    Text("You can come back to this from the Overview.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if !model.homebrew.isAvailable {
                    await model.homebrew.detect()
                    if model.homebrew.isAvailable { await model.homebrew.refresh(model.managedFormulae) }
                }
                if !model.helper.isReady { await model.helper.refresh() }
            }
        }
    }

    private func step<Content: View>(_ number: Int, title: String, done: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if done {
                    Text("Done.").foregroundStyle(.secondary)
                } else {
                    content()
                }
            }
        }
    }
}
#endif
