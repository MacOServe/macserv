#if SYSTEM_SERVICES
import SwiftUI

/// Server Admin's Users & Groups: sharing-only accounts, groups, and who can use File Sharing.
struct UsersView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: Sheet?
    @State private var deletingUser: LocalUser?
    @State private var deletingGroup: LocalGroup?

    enum Sheet: Identifiable {
        case newUser, newGroup
        case password(LocalUser)
        case enableSMB(LocalUser)
        case members(LocalGroup)
        var id: String {
            switch self {
            case .newUser: "newUser"
            case .newGroup: "newGroup"
            case .password(let user): "password-\(user.id)"
            case .enableSMB(let user): "smb-\(user.id)"
            case .members(let group): "members-\(group.id)"
            }
        }
    }

    private var store: DirectoryStore { model.directory }

    var body: some View {
        Form {
            Section {
                Label("Sharing-only accounts can use File Sharing but can't log in to this Mac. MacServ can only change or delete the accounts and groups it made.",
                      systemImage: "person.2")
                    .foregroundStyle(.secondary)
                if !model.helper.isReady {
                    Text("MacServ needs its helper to change accounts.").foregroundStyle(.secondary)
                }
                if let error = store.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
                    if FullDiskAccess.isRefusal(error) { FullDiskAccessHelp() }
                }
            }

            Section {
                ForEach(store.users) { user in
                    userRow(user)
                }
                Button("New Sharing-Only Account…") { sheet = .newUser }
                    .disabled(!model.helper.isReady)
            } header: {
                HStack {
                    Text("Accounts")
                    Spacer()
                    if store.isWorking { ProgressView().controlSize(.small) }
                }
            } footer: {
                Text("“File Sharing (SMB)” means the account can log in to shares from other computers. For an account MacServ didn't make, turning it on needs that account's password, which macOS checks.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(store.visibleGroups) { group in
                    groupRow(group)
                }
                Button("New Group…") { sheet = .newGroup }
                    .disabled(!model.helper.isReady)
            } header: {
                Text("Groups")
            } footer: {
                Text("Give a group access to a share in File Sharing, then add people to the group here. Groups MacServ made can have their members changed or be deleted.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Users & Groups")
        .task { await store.refresh() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newUser: NewAccountSheet()
            case .newGroup: NewGroupSheet()
            case .password(let user): PasswordSheet(user: user, mode: .set)
            case .enableSMB(let user): PasswordSheet(user: user, mode: .enableSMB)
            case .members(let group): MembersSheet(group: group)
            }
        }
        .confirmationDialog("Delete \(deletingUser?.shortName ?? "")?", isPresented: Binding(get: { deletingUser != nil }, set: { if !$0 { deletingUser = nil } }),
                            presenting: deletingUser) { user in
            Button("Delete Account", role: .destructive) { Task { await store.delete(user) } }
        } message: { _ in
            Text("They can no longer use File Sharing. Files they made stay where they are.")
        }
        .confirmationDialog("Delete the group \(deletingGroup?.name ?? "")?", isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } }),
                            presenting: deletingGroup) { group in
            Button("Delete Group", role: .destructive) { Task { await store.delete(group) } }
        } message: { _ in
            Text("Its members keep their accounts, but lose any access given to the group.")
        }
    }

    private func userRow(_ user: LocalUser) -> some View {
        let managed = store.managedUsers.contains(user.shortName)
        let smb = store.smbUsers?.contains(user.shortName)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: user.isSharingOnly ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(user.fullName).font(.headline)
                    Text(user.shortName).foregroundStyle(.secondary)
                }
                Text([user.isSharingOnly ? "Sharing only" : "Mac account",
                      smb.map { $0 ? "File Sharing (SMB): on" : "File Sharing (SMB): off" },
                      store.groups(of: user).isEmpty ? nil : "Groups: " + store.groups(of: user).joined(separator: ", ")]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if smb == false {
                Button("Allow File Sharing…") { sheet = managed ? .password(user) : .enableSMB(user) }
                    .disabled(!model.helper.isReady)
            }
            if managed {
                Button("Set Password…") { sheet = .password(user) }
                Button(role: .destructive) { deletingUser = user } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this account")
            }
        }
        .padding(.vertical, 2)
    }

    private func groupRow(_ group: LocalGroup) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.3").foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(group.fullName).font(.headline)
                    if group.fullName != group.name { Text(group.name).foregroundStyle(.secondary) }
                }
                Text(group.members.isEmpty ? "No members" : group.members.sorted().joined(separator: ", "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if group.isManaged {
                Button("Members…") { sheet = .members(group) }
                Button(role: .destructive) { deletingGroup = group } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this group")
            } else {
                Text("macOS").font(.caption).foregroundStyle(.secondary).help("Made outside MacServ, so it's not changed here")
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Sheets

private struct NewAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var spec = NewAccountSpec()
    @State private var password = ""
    @State private var confirmation = ""
    @State private var groups: Set<String> = []
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Sharing-Only Account").font(.headline)
            Form {
                TextField("Full name", text: $spec.fullName, prompt: Text("Alex Morgan"))
                    .onChange(of: spec.fullName) { old, new in
                        // Suggest a short name until they type their own.
                        if spec.shortName.isEmpty || spec.shortName == Self.shortName(from: old) { spec.shortName = Self.shortName(from: new) }
                    }
                TextField("Account name", text: $spec.shortName, prompt: Text("alex"))
                SecureField("Password", text: $password)
                SecureField("Confirm password", text: $confirmation)
                let managedGroups = model.directory.visibleGroups.filter(\.isManaged)
                if !managedGroups.isEmpty {
                    Section("Groups") {
                        ForEach(managedGroups) { group in
                            Toggle(group.fullName, isOn: Binding(
                                get: { groups.contains(group.name) },
                                set: { if $0 { groups.insert(group.name) } else { groups.remove(group.name) } }
                            ))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Text("They log in to shares with the account name and password, from Macs and Windows. They can't log in to this Mac itself.")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    guard password == confirmation else { error = "The passwords don't match."; return }
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        if await model.directory.createAccount(spec, password: password, groups: Array(groups)) {
                            dismiss()
                        } else {
                            error = model.directory.lastError
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(spec.shortName.isEmpty || spec.fullName.isEmpty || password.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    static func shortName(from fullName: String) -> String {
        let first = fullName.split(separator: " ").first.map(String.init) ?? ""
        return String(first.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }.prefix(31))
    }
}

private struct PasswordSheet: View {
    enum Mode { case set, enableSMB }
    let user: LocalUser
    let mode: Mode
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mode == .set ? "New Password for \(user.shortName)" : "Allow \(user.shortName) to Use File Sharing").font(.headline)
            Text(mode == .set
                 ? "Setting the password also lets them use File Sharing (SMB)."
                 : "Enter \(user.fullName)'s current Mac password. macOS checks it, then keeps the extra copy SMB needs. Their password doesn't change.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                SecureField(mode == .set ? "New password" : "Their current password", text: $password)
                if mode == .set { SecureField("Confirm password", text: $confirmation) }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .set ? "Set Password" : "Allow") {
                    if mode == .set, password != confirmation { error = "The passwords don't match."; return }
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        let ok = mode == .set
                            ? await model.directory.setPassword(user, password: password)
                            : await model.directory.enableSMB(user, password: password)
                        if ok { dismiss() } else { error = model.directory.lastError }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

private struct NewGroupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var spec = NewAccountSpec()
    @State private var members: Set<String> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Group").font(.headline)
            Form {
                TextField("Name", text: $spec.fullName, prompt: Text("Design Team"))
                    .onChange(of: spec.fullName) { old, new in
                        let slug = { (text: String) in String(text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(31)) }
                        if spec.shortName.isEmpty || spec.shortName == slug(old) { spec.shortName = slug(new) }
                    }
                TextField("Short name", text: $spec.shortName, prompt: Text("design"))
                Section("Members") {
                    ForEach(model.directory.users) { user in
                        Toggle("\(user.fullName) (\(user.shortName))", isOn: Binding(
                            get: { members.contains(user.shortName) },
                            set: { if $0 { members.insert(user.shortName) } else { members.remove(user.shortName) } }
                        ))
                    }
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        if await model.directory.createGroup(spec, members: members.sorted()) { dismiss() } else { error = model.directory.lastError }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(spec.shortName.isEmpty || spec.fullName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460, height: 520)
    }
}

private struct MembersSheet: View {
    let group: LocalGroup
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var members: Set<String> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Members of \(group.fullName)").font(.headline)
            Form {
                ForEach(model.directory.users) { user in
                    Toggle("\(user.fullName) (\(user.shortName))", isOn: Binding(
                        get: { members.contains(user.shortName) },
                        set: { if $0 { members.insert(user.shortName) } else { members.remove(user.shortName) } }
                    ))
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        if await model.directory.setMembers(group, members: members.sorted()) { dismiss() } else { error = model.directory.lastError }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440, height: 460)
        .onAppear { members = Set(group.members) }
    }
}
#endif
