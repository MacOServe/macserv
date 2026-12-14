#if SYSTEM_SERVICES
import SwiftUI

struct HomebrewView: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?

    private var homebrew: Homebrew { model.homebrew }

    var body: some View {
        Form {
            if homebrew.isAvailable {
                Section("Homebrew") {
                    LabeledContent("Location", value: homebrew.brewPath ?? "")
                    LabeledContent("Version", value: homebrew.version ?? "Unknown")
                    LabeledContent("Last checked") {
                        Text(homebrew.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not this session")
                    }
                    HStack {
                        Button("Check for Updates") {
                            run { try await homebrew.checkForUpdates(model.managedFormulae) }
                        }
                        Button("Upgrade MacServ's Packages") {
                            run {
                                // Services' packages get the checked upgrade with rollback.
                                for controller in model.activeServices where !controller.outdatedFormulae.isEmpty {
                                    await controller.safeUpgrade()
                                    if let error = controller.lastError { throw MacServError(error) }
                                }
                                // Apple's container services must be stopped while `container` upgrades.
                                #if SYSTEM_SERVICES
                                if homebrew.formulae["container"]?.isOutdated == true {
                                    try await model.containers.upgradeTool()
                                }
                                #endif
                                let serviceFormulae = Set(model.services.flatMap(\.module.formulae) + ["container"])
                                let others = homebrew.formulae.values
                                    .filter { $0.isOutdated && !$0.isPinned && !serviceFormulae.contains($0.name) }
                                    .map(\.name).sorted()
                                if !others.isEmpty { try await homebrew.upgrade(others) }
                            }
                        }
                        .disabled(homebrew.outdatedCount == 0)
                        if homebrew.isBusy {
                            ProgressView().controlSize(.small)
                            Text("Working… (see Activity)").foregroundStyle(.secondary)
                        }
                    }
                    .disabled(homebrew.isBusy)
                    if homebrew.lastChecked != nil {
                        Text(updateSummary).foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(model.managedFormulae, id: \.self) { name in
                        FormulaRow(name: name, formula: homebrew.formulae[name]) { action in
                            run {
                                switch action {
                                case .install: try await homebrew.install([name])
                                case .upgrade:
                                    #if SYSTEM_SERVICES
                                    let isContainerTool = name == "container"
                                    #else
                                    let isContainerTool = false
                                    #endif
                                    if isContainerTool {
                                        #if SYSTEM_SERVICES
                                        try await model.containers.upgradeTool()
                                        #endif
                                    } else if let controller = model.services.first(where: { $0.module.formulae.contains(name) }) {
                                        await controller.safeUpgrade()
                                        if let error = controller.lastError { throw MacServError(error) }
                                    } else {
                                        try await homebrew.upgrade([name])
                                    }
                                }
                            }
                        }
                        .disabled(homebrew.isBusy)
                    }
                } header: {
                    Text("Packages used by MacServ")
                } footer: {
                    Text("Upgrading a package doesn't restart its service. Restart the service to use the new version.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Homebrew isn't installed") {
                    Text("MacServ uses Homebrew to install and update server software. Install it by running this command in Terminal, then come back and click Check Again.")
                    Text(Homebrew.installCommand)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Homebrew.installCommand, forType: .string)
                        }
                        Button("Check Again") {
                            Task {
                                await homebrew.detect()
                                await homebrew.refresh(model.managedFormulae)
                            }
                        }
                    }
                }
            }
            if let error {
                Section("Last error") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Homebrew")
    }

    private var updateSummary: String {
        let own = homebrew.outdatedCount == 0
            ? "MacServ's packages are up to date."
            : "\(homebrew.outdatedCount) of MacServ's packages can be upgraded."
        let others = homebrew.otherOutdated.count
        guard others > 0 else { return own }
        return own + " \(others) other Homebrew package\(others == 1 ? "" : "s") on this Mac \(others == 1 ? "has" : "have") updates too (Homebrew's message in Activity counts those). MacServ only upgrades its own; run “brew upgrade” in Terminal for the rest."
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                error = nil
                try await body()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct FormulaRow: View {
    enum Action { case install, upgrade }

    let name: String
    let formula: HomebrewFormula?
    let perform: (Action) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                if let summary = formula?.summary, !summary.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let formula, let installed = formula.installedVersion {
                if formula.isOutdated {
                    Text("\(installed) → \(formula.latestVersion ?? "?")").monospacedDigit()
                    Button("Upgrade") { perform(.upgrade) }
                } else {
                    Text(installed).monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                Text("Not installed").foregroundStyle(.secondary)
                Button("Install") { perform(.install) }
            }
        }
    }
}
#endif
