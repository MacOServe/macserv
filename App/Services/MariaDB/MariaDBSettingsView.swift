#if SYSTEM_SERVICES
import SwiftUI

/// MariaDB's settings. General and the backup schedule are saved with Save like other services;
/// databases, users and restores take effect straight away, because they're changes inside
/// the running server.
struct MariaDBSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case databases = "Databases"
        case users = "Users"
        case backups = "Backups"
        var id: Self { self }
    }

    let module: MariaDBModule
    let controller: ServiceController

    @State private var draft = MariaDBSettings()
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
            .frame(maxWidth: 420)
            .padding(.vertical, 10)

            switch pane {
            case .general: MariaDBGeneralPane(draft: $draft, module: module, context: controller.context)
            case .databases: needsServer { MariaDBDatabasesPane(module: module, context: controller.context) }
            case .users: needsServer { MariaDBUsersPane(module: module, context: controller.context) }
            case .backups: MariaDBBackupsPane(draft: $draft, module: module, controller: controller)
            }

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .lineLimit(6)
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

    @ViewBuilder private func needsServer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if controller.isRunning {
            content()
        } else {
            ContentUnavailableView("MariaDB isn't running", systemImage: "cylinder.split.1x2",
                                   description: Text("Start MariaDB to manage its databases and users."))
                .frame(maxHeight: .infinity)
        }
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
            savedMessage = wasRunning ? "Saved. MariaDB has restarted with the new settings." : "Saved."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }
}

// MARK: - General

private struct MariaDBGeneralPane: View {
    @Binding var draft: MariaDBSettings
    let module: MariaDBModule
    let context: ServiceContext

    var body: some View {
        Form {
            Section {
                if module.isSetUp {
                    LabeledContent("Version", value: context.homebrew.formulae[draft.formula]?.installedVersion ?? draft.formula)
                } else {
                    Picker("Version", selection: $draft.formula) {
                        ForEach(module.availableFormulae(in: context), id: \.self) { formula in
                            Text(title(formula)).tag(formula)
                        }
                    }
                }
            } footer: {
                Text(module.isSetUp
                     ? "MariaDB can't move its data back to an older version, so the version is fixed once it's set up. Upgrades within this version come from Homebrew."
                     : "Choose before the first start. Long-term-support (LTS) versions get fixes for years and suit a server; the newest has the latest features. If you change this, click Install on the Overview tab.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow other computers to connect", isOn: $draft.allowNetwork)
                TextField("Port", value: $draft.port, format: .number.grouping(.never))
            } header: {
                Text("Network")
            } footer: {
                Text("Websites on this Mac always can. Even when allowed, each database user must also be set to “Anywhere” in Users. Leave this off unless another computer needs the database.")
                    .foregroundStyle(.secondary)
            }
            Section {
                number("Maximum connections", value: $draft.maxConnections, unit: "")
                number("Buffer pool (memory for data)", value: $draft.bufferPoolMB, unit: "MB")
            } header: {
                Text("Performance")
            } footer: {
                Text("A buffer pool around the size of your databases keeps them in memory; on a shared Mac, a quarter of its memory is plenty.")
                    .foregroundStyle(.secondary)
            }
            Section("Administration") {
                LabeledContent("Administrator", value: "\(module.adminName) (your Mac account)")
                Text("MacServ manages MariaDB as your Mac account through its local socket, so there's no root password to remember or store. For other tools on this Mac, use the socket \(MariaDBPaths.socket) with your Mac user name and no password.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .task { await context.homebrew.refresh(["mariadb"]) }
    }

    private func title(_ formula: String) -> String {
        if formula == "mariadb" {
            return "Newest (\(context.homebrew.formulae["mariadb"]?.latestVersion ?? "latest"))"
        }
        let version = formula.split(separator: "@").last.map(String.init) ?? formula
        return "MariaDB \(version)" + (["11.8", "11.4", "10.11", "10.6"].contains(version) ? " LTS" : "")
    }

    private func number(_ title: String, value: Binding<Int>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number.grouping(.never))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - Databases

private struct MariaDBDatabasesPane: View {
    let module: MariaDBModule
    let context: ServiceContext

    @State private var databases: [MariaDBModule.Database] = []
    @State private var error: String?
    @State private var isAdding = false
    @State private var credentials: (user: String, password: String)?
    @State private var deleting: MariaDBModule.Database?

    var body: some View {
        VStack(spacing: 0) {
            List {
                if databases.isEmpty {
                    Text("No databases yet. Click Add Database to create one, for example for a WordPress website.")
                        .foregroundStyle(.secondary)
                }
                ForEach(databases) { database in
                    HStack {
                        Image(systemName: "cylinder")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(database.name).font(.headline)
                            Text("\(database.tables) table\(database.tables == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: database.bytes, countStyle: .file))")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { deleting = database } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete \(database.name)")
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).padding(8).textSelection(.enabled)
            }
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
            NewDatabaseSheet { name, withUser in
                credentials = try await module.createDatabase(name, withUser: withUser, in: context)
                await load()
            }
        }
        .sheet(isPresented: Binding(get: { credentials != nil }, set: { if !$0 { credentials = nil } })) {
            if let credentials { CredentialsSheet(user: credentials.user, password: credentials.password, database: credentials.user) }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { database in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await module.dropDatabase(database.name, in: context) } catch { self.error = error.localizedDescription }
                    await load()
                }
            }
        } message: { _ in
            Text("Everything in it is deleted. The most recent backup still has a copy, if there is one.")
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

private struct NewDatabaseSheet: View {
    let create: (String, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var withUser = true
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Database").font(.headline)
            Form {
                TextField("Name", text: $name, prompt: Text("wordpress"))
                Toggle("Also create a user with full access to it", isOn: $withUser)
            }
            .formStyle(.grouped)
            Text(withUser
                 ? "The user has the same name and a new random password, which MacServ shows you once. Websites on this Mac connect with host “localhost”."
                 : "Give users access to it in Users.")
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
                        do { try await create(name, withUser); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Shown once after MacServ makes a password: the details a website's set-up asks for.
private struct CredentialsSheet: View {
    let user: String
    let password: String
    let database: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Database Details").font(.headline)
            Text("Copy these now: MacServ doesn't keep the password. You can set a new one in Users if it's lost.")
                .foregroundStyle(.secondary)
            Form {
                LabeledContent("Database", value: database)
                LabeledContent("User", value: user)
                LabeledContent("Password") { Text(password).font(.body.monospaced()).textSelection(.enabled) }
                LabeledContent("Host", value: "localhost")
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

// MARK: - Users

private struct MariaDBUsersPane: View {
    let module: MariaDBModule
    let context: ServiceContext

    @State private var users: [MariaDBModule.User] = []
    @State private var databases: [String] = []
    @State private var error: String?
    @State private var isAdding = false
    @State private var editing: MariaDBModule.User?
    @State private var settingPassword: MariaDBModule.User?
    @State private var deleting: MariaDBModule.User?

    var body: some View {
        VStack(spacing: 0) {
            List {
                if users.isEmpty {
                    Text("No database users yet. Websites usually each get their own user (Databases › Add Database can make one).")
                        .foregroundStyle(.secondary)
                }
                ForEach(users) { user in
                    HStack {
                        Image(systemName: "person.circle")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.name).font(.headline)
                            Text(describe(user)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button("Access…") { editing = user }
                        Button("Set Password…") { settingPassword = user }
                        Button(role: .destructive) { deleting = user } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete \(user.name)")
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(8).textSelection(.enabled) }
            Divider()
            HStack {
                Button { isAdding = true } label: { Label("Add User…", systemImage: "plus") }
                    .buttonStyle(.borderless)
                Spacer()
                Text("Your Mac account and MariaDB's own accounts aren't listed.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .task { await load() }
        .sheet(isPresented: $isAdding) {
            NewUserSheet(databases: databases) { name, host, password, database, access in
                try await module.createUser(name, host: host, password: password, database: database, access: access, in: context)
                await load()
            }
        }
        .sheet(item: $editing) { user in
            AccessSheet(user: user, databases: databases) { database, access in
                try await module.setAccess(access, database: database, for: user, in: context)
                await load()
            }
        }
        .sheet(item: $settingPassword) { user in
            PasswordSheet(title: "New Password for \(user.name)") { password in
                try await module.setPassword(user, password: password, in: context)
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { user in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await module.dropUser(user, in: context) } catch { self.error = error.localizedDescription }
                    await load()
                }
            }
        } message: { _ in
            Text("Websites and apps using this user will no longer be able to connect. Its databases are kept.")
        }
    }

    private func describe(_ user: MariaDBModule.User) -> String {
        let place = user.host == "localhost" ? "This Mac" : (user.host == "%" ? "Anywhere" : user.host)
        let access = user.access.filter { $0.value != .none }.sorted { $0.key < $1.key }
            .map { "\($0.key) (\($0.value == .full ? "full" : "read only"))" }
        return "\(place) · " + (access.isEmpty ? "No databases" : access.joined(separator: ", "))
    }

    private func load() async {
        do {
            async let users = module.users(in: context)
            async let databases = module.databases(in: context)
            self.users = try await users
            self.databases = try await databases.map(\.name)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct NewUserSheet: View {
    let databases: [String]
    let create: (String, String, String, String?, MariaDBSQL.Access) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var anywhere = false
    @State private var password = MariaDBSQL.generatePassword()
    @State private var database = ""
    @State private var access = MariaDBSQL.Access.full
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Database User").font(.headline)
            Form {
                TextField("User name", text: $name)
                Picker("Can connect from", selection: $anywhere) {
                    Text("This Mac").tag(false)
                    Text("Anywhere").tag(true)
                }
                HStack {
                    TextField("Password", text: $password).font(.body.monospaced())
                    Button("New") { password = MariaDBSQL.generatePassword() }
                }
                Picker("Database", selection: $database) {
                    Text("None yet").tag("")
                    ForEach(databases, id: \.self) { Text($0).tag($0) }
                }
                if !database.isEmpty {
                    Picker("Access", selection: $access) {
                        Text("Full").tag(MariaDBSQL.Access.full)
                        Text("Read only").tag(MariaDBSQL.Access.readOnly)
                    }
                }
            }
            .formStyle(.grouped)
            Text("Copy the password before you click Create; MacServ doesn't keep it. “Anywhere” also needs Allow other computers to connect in General.")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Button("Copy Password") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(password, forType: .string)
                }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        do {
                            try await create(name, anywhere ? "%" : "localhost", password, database.isEmpty ? nil : database, access)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

private struct AccessSheet: View {
    let user: MariaDBModule.User
    let databases: [String]
    let apply: (String, MariaDBSQL.Access) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access: [String: MariaDBSQL.Access] = [:]
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Database Access for \(user.name)").font(.headline)
            Form {
                if databases.isEmpty { Text("There are no databases yet.").foregroundStyle(.secondary) }
                ForEach(databases, id: \.self) { database in
                    Picker(database, selection: Binding(get: { access[database] ?? MariaDBSQL.Access.none }, set: { access[database] = $0 })) {
                        ForEach(MariaDBSQL.Access.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 160)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        do {
                            for database in databases where (access[database] ?? MariaDBSQL.Access.none) != (user.access[database] ?? MariaDBSQL.Access.none) {
                                try await apply(database, access[database] ?? MariaDBSQL.Access.none)
                            }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { access = user.access }
    }
}

private struct PasswordSheet: View {
    let title: String
    let apply: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = MariaDBSQL.generatePassword()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            HStack {
                TextField("Password", text: $password).font(.body.monospaced())
                Button("New") { password = MariaDBSQL.generatePassword() }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(password, forType: .string)
                }
            }
            Text("Update the website or app that uses this account too.").font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Password") {
                    Task {
                        do { try await apply(password); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Backups

private struct MariaDBBackupsPane: View {
    @Binding var draft: MariaDBSettings
    let module: MariaDBModule
    let controller: ServiceController

    @State private var backups: [MariaDBBackup] = []
    @State private var isWorking = false
    @State private var error: String?
    @State private var restoring: (database: String, backup: MariaDBBackup)?
    @State private var deleting: MariaDBBackup?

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
                Text("Backups run even when MacServ is closed (the Mac must be awake). Each database is saved in its own compressed file, so you can restore one at a time. Click Save to apply schedule changes.")
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Back Up Now") { run { try await module.backUpNow(in: context) } }
                        .disabled(!controller.isRunning || isWorking)
                    Button("Show in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: MariaDBPaths.backupsDirectory)
                    }
                    Spacer()
                    if isWorking { ProgressView().controlSize(.small) }
                }
                if backups.isEmpty {
                    Text("No backups yet.").foregroundStyle(.secondary)
                }
                ForEach(backups) { backup in
                    DisclosureGroup {
                        if backup.databases.isEmpty {
                            Text("No databases in this backup.").foregroundStyle(.secondary)
                        }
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
            } header: {
                Text("Backups")
            }

            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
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
                draft.backupMinute = parts.minute ?? 15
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
