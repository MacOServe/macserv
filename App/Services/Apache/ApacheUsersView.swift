#if SYSTEM_SERVICES
import SwiftUI

/// People who can log in to websites' realms. Changes are kept in the settings draft until Save.
struct ApacheUsersPane: View {
    @Binding var draft: ApacheSettings
    /// (password, user name) → bcrypt hash.
    let hashPassword: (String, String) async throws -> String

    @State private var selection: WebUser.ID?
    @State private var sheet: PasswordSheet.Mode?

    var body: some View {
        VStack(spacing: 0) {
            if draft.webUsers.isEmpty {
                ContentUnavailableView {
                    Label("No web users", systemImage: "person.2")
                } description: {
                    Text("Web users can log in to password-protected parts of your websites (realms). Later, MacServ's directory (Stage 7) will provide users and groups instead.")
                } actions: {
                    Button("Add User…") { sheet = .add }
                }
            } else {
                List(selection: $selection) {
                    ForEach(draft.webUsers) { user in
                        HStack {
                            Image(systemName: "person.circle")
                            Text(user.name)
                            Spacer()
                            let realms = draft.realmCount(forUser: user.name)
                            if realms > 0 {
                                Text("In \(realms) realm\(realms == 1 ? "" : "s")").foregroundStyle(.secondary)
                            }
                            Button("Set Password…") { sheet = .setPassword(user.id) }
                            Button {
                                delete(user.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help(realms > 0 ? "Delete \(user.name) and take them out of their realms" : "Delete \(user.name)")
                        }
                        .padding(.vertical, 2)
                        .tag(user.id)
                    }
                }
                .contextMenu(forSelectionType: WebUser.ID.self) { ids in
                    if let id = ids.first {
                        Button("Set Password…") { sheet = .setPassword(id) }
                        Button("Delete", role: .destructive) { delete(id) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first { sheet = .setPassword(id) }
                }
            }
            Divider()
            HStack {
                Button { sheet = .add } label: { Label("Add User…", systemImage: "plus") }
                    .help("Add a web user")
                Spacer()
                Text("Passwords are stored only as bcrypt hashes. Changes apply when you click Save.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .sheet(item: $sheet) { mode in
            PasswordSheet(mode: mode, existingNames: Set(draft.webUsers.map(\.name)), userName: name(for: mode), hashPassword: hashPassword) { name, hash in
                switch mode {
                case .add:
                    draft.webUsers.append(WebUser(name: name, passwordHash: hash))
                case .setPassword(let id):
                    if let index = draft.webUsers.firstIndex(where: { $0.id == id }) {
                        draft.webUsers[index].passwordHash = hash
                    }
                }
            }
        }
    }

    private func name(for mode: PasswordSheet.Mode) -> String {
        if case .setPassword(let id) = mode { return draft.webUsers.first { $0.id == id }?.name ?? "" }
        return ""
    }

    /// Deleting a user also takes them out of every realm, on every website.
    private func delete(_ id: WebUser.ID) {
        guard let name = draft.webUsers.first(where: { $0.id == id })?.name else { return }
        draft.removeWebUser(named: name)
        if selection == id { selection = nil }
    }
}

private struct PasswordSheet: View {
    enum Mode: Identifiable, Hashable {
        case add
        case setPassword(WebUser.ID)
        var id: Self { self }
    }

    let mode: Mode
    let existingNames: Set<String>
    @State var userName: String
    let hashPassword: (String, String) async throws -> String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: String?
    @State private var isWorking = false

    init(mode: Mode, existingNames: Set<String>, userName: String,
         hashPassword: @escaping (String, String) async throws -> String,
         onSave: @escaping (String, String) -> Void) {
        self.mode = mode
        self.existingNames = existingNames
        self._userName = State(initialValue: userName)
        self.hashPassword = hashPassword
        self.onSave = onSave
    }

    private var isAdding: Bool { mode == .add }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isAdding ? "New Web User" : "Set Password for \(userName)").font(.headline)
            Form {
                if isAdding {
                    TextField("User name", text: $userName)
                }
                SecureField("Password", text: $password)
                SecureField("Confirm password", text: $confirmation)
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isAdding ? "Add" : "Set Password") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || password.isEmpty || userName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func save() async {
        error = nil
        let name = userName.trimmingCharacters(in: .whitespaces)
        if isAdding, existingNames.contains(name) {
            error = "There's already a web user called \(name)."
            return
        }
        guard password == confirmation else {
            error = "The passwords don't match."
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let hash = try await hashPassword(password, name)
            onSave(name, hash)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif
