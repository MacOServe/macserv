#if SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Settings › Move: export everything to one file, and import it on another Mac.
struct MoveSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var importPassphrase = ""
    @State private var importFile: URL?
    @State private var message: String?
    @State private var finishing = false

    var body: some View {
        let store = model.migration
        Form {
            if store.pending != nil {
                Section {
                    Text("An import is waiting to be finished.")
                    Button("Finish Import…") { finishing = true }
                }
            }
            Section {
                SecureField("Passphrase", text: $passphrase)
                SecureField("Passphrase again", text: $repeated)
                HStack {
                    if store.isWorking, importFile == nil { ProgressView().controlSize(.small); Text(store.status ?? "").foregroundStyle(.secondary) }
                    Spacer()
                    Button("Export…") { export() }
                        .disabled(store.isWorking || passphrase.count < ExportCrypto.minimumPassphrase || passphrase != repeated)
                }
            } header: {
                Text("Export")
            } footer: {
                Text("Saves MacServ's settings, websites' and apps' files, databases, container volumes and the passwords MacServ keeps into one file, encrypted with the passphrase (\(ExportCrypto.minimumPassphrase) characters or more). Apps are stopped for a moment while their volumes are copied. Certificates' private keys stay on this Mac: get certificates again on the new one. It needs free space of about twice the size of your data.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if let opened = store.opened {
                    summary(opened.manifest)
                    HStack {
                        Spacer()
                        Button("Cancel") { store.closeOpened(); importFile = nil }
                        Button("Import and Open Again") { Task { _ = await store.applyOpened(model: model) } }
                            .disabled(store.isWorking)
                    }
                } else if let importFile {
                    Text(importFile.lastPathComponent)
                    SecureField("Passphrase", text: $importPassphrase)
                    HStack {
                        if store.isWorking { ProgressView().controlSize(.small); Text(store.status ?? "").foregroundStyle(.secondary) }
                        Spacer()
                        Button("Cancel") { self.importFile = nil; importPassphrase = "" }
                        Button("Open") {
                            Task {
                                if await store.open(importFile, passphrase: importPassphrase, model: model) { importPassphrase = "" }
                            }
                        }
                        .disabled(store.isWorking || importPassphrase.isEmpty)
                    }
                } else {
                    HStack {
                        if let refusal = store.refusal(model: model) { Text(refusal).foregroundStyle(.secondary).font(.callout) }
                        Spacer()
                        Button("Import…") { chooseImport() }.disabled(store.refusal(model: model) != nil || !model.isSetUp)
                    }
                }
            } header: {
                Text("Import")
            } footer: {
                Text("Sets up this MacServ from an export made on another Mac. Use a MacServ that hasn't been used yet. Its settings come first, then MacServ opens again to install the services and put the rest back.")
                    .foregroundStyle(.secondary)
            }
            if let error = store.lastError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if let message {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $finishing) { FinishImportSheet() }
    }

    private func summary(_ manifest: ExportManifest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("From \(manifest.macName.isEmpty ? "another Mac" : manifest.macName), \(manifest.created.formatted(date: .abbreviated, time: .shortened))").font(.headline)
            Text("Services: " + (manifest.services.isEmpty ? "none" : manifest.services.map { Wizard.Step.serviceNames[$0] ?? $0 }.joined(separator: ", ")))
            Text("Databases: \(manifest.databases.flatMap(\.names).count) · folders: \(manifest.folders.count) · volumes: \(manifest.volumes.count) · shares: \(manifest.shares.count)")
            ForEach(manifest.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
        }
        .textSelection(.enabled)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MigrationPlan.fileName(macName: Host.current().localizedName ?? "")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let passphrase = passphrase
        Task {
            if await model.migration.export(to: url, passphrase: passphrase, model: model) {
                message = "Exported to \(url.path). Keep the passphrase somewhere safe."
                self.passphrase = ""
                repeated = ""
            }
        }
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile = url
        model.migration.lastError = nil
    }
}

/// The import's second part: services, databases, files, containers and the rest.
struct FinishImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEnd = false

    var body: some View {
        let store = model.migration
        VStack(alignment: .leading, spacing: 12) {
            Text("Finish Import").font(.title2.bold())
            if let pending = store.pending {
                Text("From \(pending.manifest.macName.isEmpty ? "another Mac" : pending.manifest.macName). Each step can be run again: it skips what's already here.")
                    .foregroundStyle(.secondary)
                List(store.steps) { step in
                    HStack(alignment: .firstTextBaseline) {
                        if let note = pending.finished[step.id] {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading) { Text(step.title); Text(note).font(.caption).foregroundStyle(.secondary) }
                        } else if let error = pending.failed[step.id] {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                            VStack(alignment: .leading) { Text(step.title); Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                        } else {
                            Image(systemName: "circle").foregroundStyle(.secondary)
                            Text(step.title)
                        }
                    }
                }
                .frame(minHeight: 240)
                let left = afterwards(pending)
                if !left.isEmpty {
                    Text("Afterwards").font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(left, id: \.self) { Text("• " + $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .frame(maxHeight: 140)
                }
                HStack {
                    if store.isWorking { ProgressView().controlSize(.small); Text(store.status ?? "").foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    Button("End Import…") { confirmEnd = true }.disabled(store.isWorking)
                    Button("Close") { dismiss() }.disabled(store.isWorking)
                    Button("Finish Import") { Task { await store.finish(model: model) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.isWorking || store.steps.allSatisfy { pending.finished[$0.id] != nil })
                }
            } else {
                Text("There's no import to finish.")
                HStack { Spacer(); Button("Close") { dismiss() } }
            }
        }
        .padding(20)
        .frame(width: 600)
        .interactiveDismissDisabled(store.isWorking)
        .confirmationDialog("End the import?", isPresented: $confirmEnd) {
            Button("End Import", role: .destructive) { store.endImport(); dismiss() }
        } message: {
            Text("Deletes the unpacked export from this Mac (it has passwords in it). Steps not finished can't be run afterwards, except by importing again.")
        }
    }

    private func afterwards(_ pending: MigrationStore.PendingImport) -> [String] {
        var notes: [String] = []
        if !pending.needHTTPS.isEmpty {
            notes.append("Websites use HTTP until their certificates are here. When their addresses point at this Mac, get certificates in Certificates (Let's Encrypt), then turn HTTPS on in Web › Sites: " + pending.needHTTPS.joined(separator: ", ") + ".")
        }
        if !pending.switchedOff.isEmpty {
            notes.append("Switched off because they used sign-in, which isn't imported: " + pending.switchedOff.joined(separator: ", ") + ".")
        }
        return notes + pending.manifest.notes
    }
}
#endif
