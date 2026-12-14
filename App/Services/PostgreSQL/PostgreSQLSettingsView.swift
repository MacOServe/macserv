#if SYSTEM_SERVICES
import SwiftUI

/// PostgreSQL's settings. General and the backup schedule are saved with Save; databases and
/// restores take effect straight away.
struct PostgreSQLSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case databases = "Databases"
        case backups = "Backups"
        var id: Self { self }
    }

    let module: PostgreSQLModule
    let controller: ServiceController

    @State private var draft = PostgreSQLSettings()
    @State private var pane: Pane = .general
    @State private var error: String?
    @State private var savedMessage: String?
    @State private var isSaving = false

    private var hasChanges: Bool { draft != module.settings }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Pane", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            .padding(.vertical, 10)

            switch pane {
            case .general: PostgreSQLGeneralPane(draft: $draft, module: module, context: controller.context)
            case .databases:
                if controller.isRunning {
                    PostgreSQLDatabasesPane(module: module, context: controller.context)
                } else {
                    ContentUnavailableView("PostgreSQL isn't running", systemImage: module.symbolName,
                                           description: Text("Start PostgreSQL to manage its databases."))
                        .frame(maxHeight: .infinity)
                }
            case .backups: PostgreSQLBackupsPane(draft: $draft, module: module, controller: controller)
            }

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).textSelection(.enabled).lineLimit(6)
                } else if let savedMessage {
                    Label(savedMessage, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Revert") { draft = module.settings; error = nil }
                    .disabled(!hasChanges || isSaving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasChanges || isSaving)
            }
            .padding(12)
        }
        .onAppear { draft = module.settings }
        .onChange(of: draft) { savedMessage = nil }
        .onChange(of: module.settings.isInitialized) { draft.isInitialized = module.settings.isInitialized }
    }

    private func save() async {
        error = nil
        savedMessage = nil
        do { try draft.validate() } catch { self.error = error.localizedDescription; return }
        isSaving = true
        defer { isSaving = false }
        let previous = module.settings
        let wasRunning = controller.isRunning
        do { try module.update(draft) } catch { self.error = "Couldn't save settings: \(error.localizedDescription)"; return }
        if await controller.applySettings() {
            savedMessage = wasRunning ? "Saved. PostgreSQL has restarted with the new settings." : "Saved."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }
}

// MARK: - General

private struct PostgreSQLGeneralPane: View {
    @Binding var draft: PostgreSQLSettings
    let module: PostgreSQLModule
    let context: ServiceContext

    var body: some View {
        Form {
            Section {
                if module.isSetUp {
                    LabeledContent("Version", value: context.homebrew.formulae[draft.formula]?.installedVersion ?? draft.formula)
                } else {
                    Picker("Version", selection: $draft.formula) {
                        ForEach(module.availableFormulae(in: context), id: \.self) { formula in
                            Text("PostgreSQL \(formula.split(separator: "@").last.map(String.init) ?? formula)").tag(formula)
                        }
                    }
                }
            } footer: {
                Text(module.isSetUp
                     ? "A new major version needs its data converted, so the version is fixed once it's set up. Fixes within this version come from Homebrew."
                     : "Choose before the first start. If you change this, click Install on the Overview tab.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow containers on this Mac to connect", isOn: $draft.allowContainers)
                Toggle("Allow other computers to connect", isOn: $draft.allowNetwork)
                TextField("Port", value: $draft.port, format: .number.grouping(.never))
            } header: {
                Text("Network")
            } footer: {
                Text("Apps on this Mac always can. Containers connect to \(PostgreSQLConfigRenderer.containerGateway), this Mac's address on the container network. Every connection from outside this Mac needs a password; leave these off unless something needs them.")
                    .foregroundStyle(.secondary)
            }
            Section {
                number("Maximum connections", value: $draft.maxConnections, unit: "")
                number("Shared buffers (memory for data)", value: $draft.sharedBuffersMB, unit: "MB")
            } header: {
                Text("Performance")
            } footer: {
                Text("A quarter of the Mac's memory is the usual most for shared buffers; the default suits a few small apps.")
                    .foregroundStyle(.secondary)
            }
            Section("Administration") {
                LabeledContent("Administrator", value: "\(module.adminName) (your Mac account)")
                Text("MacServ manages PostgreSQL as your Mac account through its local socket, so there's no administrator password. In Terminal: psql -h \(PostgreSQLPaths.runDirectory) -p \(draft.port) postgres")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .task { await context.homebrew.refresh(["postgresql@18"]) }
    }

    private func number(_ title: String, value: Binding<Int>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - Databases

private struct PostgreSQLDatabasesPane: View {
    let module: PostgreSQLModule
    let context: ServiceContext

    @State private var databases: [PostgreSQLModule.Database] = []
    @State private var error: String?
    @State private var isAdding = false
    @State private var credentials: (database: String, password: String)?
    @State private var deleting: PostgreSQLModule.Database?
    @State private var resetting: PostgreSQLModule.Database?

    var body: some View {
        VStack(spacing: 0) {
            List {
                if databases.isEmpty {
                    Text("No databases yet. Click Add Database to create one for an app.").foregroundStyle(.secondary)
                }
                ForEach(databases) { database in
                    HStack {
                        Image(systemName: "cylinder")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(database.name).font(.headline)
                            Text("Owner \(database.owner) · \(ByteCountFormatter.string(fromByteCount: database.bytes, countStyle: .file))")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if database.owner != module.adminName {
                            Button("New Password…") { resetting = database }
                        }
                        Button(role: .destructive) { deleting = database } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete \(database.name)")
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(8).textSelection(.enabled) }
            Divider()
            HStack {
                Button { isAdding = true } label: { Label("Add Database…", systemImage: "plus") }
                Spacer()
                Button("Refresh") { Task { await load() } }
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .task { await load() }
        .sheet(isPresented: $isAdding) {
            NewPostgreSQLDatabaseSheet { name in
                let password = try await module.createDatabase(name, in: context)
                credentials = (name, password)
                await load()
            }
        }
        .sheet(isPresented: Binding(get: { credentials != nil }, set: { if !$0 { credentials = nil } })) {
            if let credentials {
                PostgreSQLCredentialsSheet(details: module.connectionDetails(database: credentials.database), password: credentials.password)
            }
        }
        .confirmationDialog("Give \(resetting?.owner ?? "") a new password?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }),
                            presenting: resetting) { database in
            Button("New Password") {
                Task {
                    do { credentials = (database.name, try await module.resetPassword(role: database.owner, in: context)) }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("Apps using the old password can't connect until you give them the new one.")
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { database in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await module.dropDatabase(database, in: context) } catch { self.error = error.localizedDescription }
                    await load()
                }
            }
        } message: { _ in
            Text("Everything in it is deleted, and apps connected to it are disconnected. Its role goes too if it owns nothing else. The most recent backup still has a copy, if there is one.")
        }
    }

    private func load() async {
        do {
            databases = try await module.databases(in: context)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct NewPostgreSQLDatabaseSheet: View {
    let create: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Database").font(.headline)
            Form { TextField("Name", text: $name, prompt: Text("myapp")) }
                .formStyle(.grouped)
            Text("It's owned by a new role (user) of the same name with a random password, which MacServ shows you once.")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        do { try await create(name); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Shown once after MacServ makes a password.
private struct PostgreSQLCredentialsSheet: View {
    let details: [(String, String)]
    let password: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Database Details").font(.headline)
            Text("Copy these now: MacServ doesn't keep the password. You can make a new one if it's lost.")
                .foregroundStyle(.secondary)
            Form {
                ForEach(details, id: \.0) { LabeledContent($0.0, value: $0.1) }
                LabeledContent("Password") { Text(password).font(.body.monospaced()).textSelection(.enabled) }
            }
            .formStyle(.grouped)
            HStack {
                Button("Copy Password") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(password, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Backups

private struct PostgreSQLBackupsPane: View {
    @Binding var draft: PostgreSQLSettings
    let module: PostgreSQLModule
    let controller: ServiceController

    @State private var backups: [PostgreSQLBackup] = []
    @State private var isWorking = false
    @State private var error: String?
    @State private var restoring: (database: String, backup: PostgreSQLBackup)?
    @State private var deleting: PostgreSQLBackup?

    private var context: ServiceContext { controller.context }

    var body: some View {
        Form {
            Section {
                Toggle("Back up every day", isOn: $draft.backupsEnabled)
                if draft.backupsEnabled {
                    DatePicker("At", selection: timeBinding, displayedComponents: .hourAndMinute)
                    Stepper("Keep the newest \(draft.backupsToKeep)", value: $draft.backupsToKeep, in: 1...365)
                }
            } header: {
                Text("Schedule")
            } footer: {
                Text("Backups run even when MacServ is closed (the Mac must be awake). Each database is saved in its own file, with the roles and their passwords alongside. Click Save to apply schedule changes.")
                    .foregroundStyle(.secondary)
            }

            Section("Backups") {
                HStack {
                    Button("Back Up Now") { run { try await module.backUpNow(in: context) } }
                        .disabled(!controller.isRunning || isWorking)
                    Button("Show in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: PostgreSQLPaths.backupsDirectory)
                    }
                    Spacer()
                    if isWorking { ProgressView().controlSize(.small) }
                }
                if backups.isEmpty { Text("No backups yet.").foregroundStyle(.secondary) }
                ForEach(backups) { backup in
                    DisclosureGroup {
                        if backup.databases.isEmpty { Text("No databases in this backup.").foregroundStyle(.secondary) }
                        ForEach(backup.databases, id: \.self) { database in
                            HStack {
                                Text(database)
                                Spacer()
                                Button("Restore…") { restoring = (database, backup) }
                                    .disabled(!controller.isRunning || isWorking)
                            }
                        }
                    } label: {
                        HStack {
                            Text(backup.date.formatted(date: .abbreviated, time: .shortened))
                            if backup.name.hasSuffix("before-restore") {
                                Text("Saved before a restore").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: backup.bytes, countStyle: .file)).foregroundStyle(.secondary)
                            Button(role: .destructive) { deleting = backup } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Delete this backup")
                        }
                    }
                }
            }

            if let error { Section { Text(error).foregroundStyle(.red).textSelection(.enabled) } }
        }
        .formStyle(.grouped)
        .task { backups = module.backups() }
        .confirmationDialog("Restore \(restoring?.database ?? "")?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            presenting: restoring) { item in
            Button("Restore") { run { try await module.restore(item.database, from: item.backup, in: context) } }
        } message: { item in
            Text("\(item.database) goes back to how it was on \(item.backup.date.formatted(date: .abbreviated, time: .shortened)). MacServ first saves its current contents as a separate backup, so you can undo this.")
        }
        .confirmationDialog("Delete this backup?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { backup in
            Button("Delete", role: .destructive) { run { try await module.deleteBackup(backup, in: context) } }
        } message: { _ in
            Text("This can't be undone.")
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: draft.backupHour, minute: draft.backupMinute, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft.backupHour = parts.hour ?? 3
                draft.backupMinute = parts.minute ?? 30
            }
        )
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            error = nil
            isWorking = true
            defer { isWorking = false }
            do { try await action() } catch { self.error = error.localizedDescription }
            backups = module.backups()
        }
    }
}
#endif
