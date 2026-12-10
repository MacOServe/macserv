#if SIGN_IN
import SwiftUI

struct SignInSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case people = "People"
        case websites = "Websites"
        case email = "Email"
        case codes = "Codes"
        var id: Self { self }
    }

    let module: SignInModule
    let controller: ServiceController
    @State private var pane: Pane = .general

    var body: some View {
        VStack(spacing: 0) {
            Picker("Pane", selection: $pane) {
                ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)
            .padding(.vertical, 10)
            switch pane {
            case .general: SignInGeneralPane(module: module, controller: controller)
            case .people: SignInPeoplePane(module: module, context: controller.context)
            case .websites: SignInWebsitesPane(module: module)
            case .email: SignInEmailPane(module: module, controller: controller)
            case .codes: SignInCodesPane(module: module, controller: controller)
            }
        }
    }
}

// MARK: - General

private struct SignInGeneralPane: View {
    let module: SignInModule
    let controller: ServiceController
    @Environment(AppModel.self) private var model

    @State private var domain = ""
    @State private var test = false
    @State private var inactivity = 60
    @State private var hours = 12
    @State private var latest: String?
    @State private var isWorking = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Just on this Mac (no domain or certificate needed)", isOn: $test)
                    .onChange(of: test) { _, test in
                        let suggested = LocalHostNames.suggestion(for: "auth")
                        if test, domain.isEmpty { domain = suggested } else if !test, domain == suggested { domain = "" }
                    }
                TextField("Address", text: $domain, prompt: Text(test ? LocalHostNames.suggestion(for: "auth") : "auth.example.com"))
                HStack {
                    Spacer()
                    Button(module.settings.portalWebsiteID == nil ? "Set Up Sign-in Page" : "Move Sign-in Page") { work { try await module.setUpPortal(domain: domain, test: test, model: model) } }
                        .disabled(domain.isEmpty || isWorking || (domain == module.settings.portalDomain && test == module.settings.portalIsTest && module.settings.portalWebsiteID != nil))
                }
            } header: {
                Text("Sign-in page")
            } footer: {
                Text(module.settings.cookieDomain.isEmpty
                     ? "People sign in here. Websites that need sign-in must be in the same domain: with auth.example.com, they can be example.com or anything ending .example.com. It needs HTTPS: get a certificate for it in Certificates first. Without a domain of your own, use “Just on this Mac”: the page is \(LocalHostNames.suggestion(for: "auth")) and apps go under \(LocalHostNames.homeDomain), such as \(LocalHostNames.suggestion(for: "nextcloud")), with certificates this Mac trusts. Other computers can't reach these addresses."
                     : "Websites under \(module.settings.cookieDomain) can need sign-in, and people only sign in once for all of them.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Stepper("Sign out after \(inactivity) minutes unused", value: $inactivity, in: 5...1440, step: 5)
                Stepper("Sign in again after \(hours) hour\(hours == 1 ? "" : "s") at most", value: $hours, in: 1...720)
                HStack {
                    Spacer()
                    Button("Save") {
                        work {
                            var updated = module.settings
                            updated.inactivityMinutes = inactivity
                            updated.sessionHours = hours
                            try module.update(updated)
                            guard await controller.applySettings() else { throw MacServError(controller.lastError ?? "Couldn't apply the change.") }
                            message = "Saved."
                        }
                    }
                    .disabled(isWorking || (inactivity == module.settings.inactivityMinutes && hours == module.settings.sessionHours))
                }
            } header: {
                Text("Staying signed in")
            }

            Section {
                LabeledContent("Authelia", value: module.settings.builtVersion.isEmpty ? "Not built yet" : module.settings.builtVersion)
                if let latest, latest != module.settings.builtVersion, !module.settings.builtVersion.isEmpty {
                    LabeledContent("Newest", value: latest)
                }
                if let status = module.buildStatus {
                    HStack { ProgressView().controlSize(.small); Text(status).foregroundStyle(.secondary) }
                }
                HStack {
                    Spacer()
                    Button("Check for Update") { work { latest = try await SignInBuilder.latestVersion(); if latest == module.settings.builtVersion { message = "Authelia is up to date." } } }
                        .disabled(isWorking)
                    Button(module.settings.builtVersion.isEmpty ? "Build Authelia" : "Build Newest Version") {
                        work {
                            try await module.build(version: latest, in: controller.context)
                            guard await controller.applySettings() else { throw MacServError(controller.lastError ?? "Couldn't restart Sign-in.") }
                            message = "Authelia \(module.settings.builtVersion) is in place."
                        }
                    }
                    .disabled(isWorking || !controller.isPackageInstalled)
                }
            } header: {
                Text("Authelia")
            } footer: {
                Text("There's no Homebrew package or Mac download of Authelia, so MacServ builds it from its source with Go. Go checks the source against its public checksum database, and the web pages are checked against Authelia's published checksums.")
                    .foregroundStyle(.secondary)
            }

            if let error { Section { Text(error).foregroundStyle(.red).textSelection(.enabled) } }
            if let message, error == nil { Section { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
        }
        .formStyle(.grouped)
        .onAppear {
            domain = module.settings.portalDomain
            test = module.settings.portalIsTest
            inactivity = module.settings.inactivityMinutes
            hours = module.settings.sessionHours
        }
    }

    private func work(_ body: @escaping () async throws -> Void) {
        Task {
            isWorking = true
            error = nil
            message = nil
            defer { isWorking = false }
            do { try await body() } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - People

private struct SignInPeoplePane: View {
    let module: SignInModule
    let context: ServiceContext
    @State private var editing: SignInUser?
    @State private var isNew = false
    @State private var deleting: SignInUser?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            List {
                if module.settings.users.isEmpty {
                    Text("Nobody can sign in yet. Click Add Person.").foregroundStyle(.secondary)
                }
                ForEach(module.settings.users.sorted { $0.name < $1.name }) { user in
                    HStack {
                        Image(systemName: user.disabled ? "person.crop.circle.badge.xmark" : "person.crop.circle")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(user.displayName) (\(user.name))").font(.headline)
                            Text([user.email, user.groups.isEmpty ? "No groups" : user.groups.joined(separator: ", "), user.disabled ? "Can't sign in" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit…") { isNew = false; editing = user }
                        Button(role: .destructive) { deleting = user } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(8) }
            Divider()
            HStack {
                Button { isNew = true; editing = SignInUser() } label: { Label("Add Person…", systemImage: "plus") }
                    .buttonStyle(.borderless)
                Spacer()
                Text("Groups decide which websites each person can use.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .sheet(item: $editing) { user in
            SignInPersonSheet(user: user, isNew: isNew, module: module, context: context) { saved in
                var users = module.settings.users.filter { $0.id != saved.id }
                users.append(saved)
                try await module.savePeople(users, in: context)
            }
        }
        .confirmationDialog("Remove \(deleting?.displayName ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { user in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await module.savePeople(module.settings.users.filter { $0.id != user.id }, in: context) } catch { self.error = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("They can't sign in any more. Websites they're already signed in to may keep working until their sign-in expires.")
        }
    }
}

private struct SignInPersonSheet: View {
    @State var user: SignInUser
    let isNew: Bool
    let module: SignInModule
    let context: ServiceContext
    let save: (SignInUser) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var groups = ""
    @State private var password = ""
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Person" : "Edit \(user.displayName)").font(.headline)
            Form {
                TextField("Sign-in name", text: $user.name, prompt: Text("alice"))
                    .disabled(!isNew)
                TextField("Full name", text: $user.displayName, prompt: Text("Alice Smith"))
                TextField("Email", text: $user.email, prompt: Text("alice@example.com"))
                TextField("Groups", text: $groups, prompt: Text("staff, family"))
                SecureField(isNew ? "Password" : "New password (leave empty to keep)", text: $password)
                Toggle("Can sign in", isOn: Binding(get: { !user.disabled }, set: { user.disabled = !$0 }))
            }
            .formStyle(.grouped)
            Text("Passwords need at least 10 characters. Tell the person their password yourself; they set up a one-time code or passkey the first time a website asks for one (Sign-in › Codes shows the code Authelia sends them).")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    Task {
                        isWorking = true
                        defer { isWorking = false }
                        do {
                            var updated = user
                            updated.name = updated.name.lowercased().trimmingCharacters(in: .whitespaces)
                            updated.groups = groups.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                            try SignInUser.validate(name: updated.name)
                            if isNew, module.settings.users.contains(where: { $0.name == updated.name }) {
                                throw MacServError("Someone is already called \(updated.name).")
                            }
                            if !password.isEmpty || isNew {
                                updated.passwordHash = try await module.hashPassword(password, for: updated.name, in: context)
                            }
                            try updated.validate()
                            try await save(updated)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || user.name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { groups = user.groups.joined(separator: ", ") }
    }
}

// MARK: - Websites

private struct SignInWebsitesPane: View {
    let module: SignInModule
    @Environment(AppModel.self) private var model
    @State private var editing: WebSite?
    @State private var error: String?

    private var websites: [WebSite] {
        let web = model.controller(id: "apache")?.module as? ApacheModule
        return (web?.settings.sites ?? []).filter { $0.isProxy && $0.id != module.settings.portalWebsiteID }
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if websites.isEmpty {
                    Text("No websites pass requests to an app yet. Install an app in Apps, or set a website's app address in Web › Sites.")
                        .foregroundStyle(.secondary)
                }
                ForEach(websites) { site in
                    HStack {
                        Image(systemName: site.signIn == nil ? "lock.open" : "lock.fill")
                            .foregroundStyle(site.signIn == nil ? Color.secondary : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(site.displayName).font(.headline)
                            Text(describe(site)).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(site.signIn == nil ? "Require Sign-in…" : "Change…") { editing = site }
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(8).textSelection(.enabled) }
            Divider()
            Text("Only websites that pass requests to an app (such as those Apps installs) can need sign-in. The app is told who signed in (Remote-User and Remote-Groups headers), but most apps also have their own logins.")
                .font(.callout).foregroundStyle(.secondary).padding(8)
        }
        .sheet(item: $editing) { site in
            SignInRuleSheet(site: site, groups: Set(module.settings.users.flatMap(\.groups)).sorted()) { rule in
                try await module.setRule(rule, forWebsite: site.id, model: model)
            }
        }
    }

    private func describe(_ site: WebSite) -> String {
        guard let rule = site.signIn else { return "Anyone can reach it" }
        var parts = [rule.groups.isEmpty ? "Everyone who can sign in" : "Groups: " + rule.groups.joined(separator: ", ")]
        if rule.twoFactor { parts.append("with a one-time code or passkey") }
        if !([site.domainName] + site.serverAliases).contains(where: module.settings.covers) {
            parts.append(module.settings.cookieDomain.isEmpty ? "set up the sign-in page first" : "not under \(module.settings.cookieDomain), so nobody can sign in to it")
        }
        return parts.joined(separator: " · ")
    }
}

private struct SignInRuleSheet: View {
    let site: WebSite
    let groups: [String]
    let apply: (SignInRule?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var required = true
    @State private var allowed = ""
    @State private var twoFactor = false
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign-in for \(site.displayName)").font(.headline)
            Form {
                Toggle("Require sign-in", isOn: $required)
                if required {
                    TextField("Only these groups", text: $allowed, prompt: Text("Everyone who can sign in"))
                    if !groups.isEmpty {
                        Text("Groups in use: \(groups.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Also need a one-time code or passkey", isOn: $twoFactor)
                }
            }
            .formStyle(.grouped)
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
                            var rule = SignInRule()
                            rule.groups = allowed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                            rule.twoFactor = twoFactor
                            try await apply(required ? rule : nil)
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
        .frame(width: 460)
        .onAppear {
            required = true
            allowed = site.signIn?.groups.joined(separator: ", ") ?? ""
            twoFactor = site.signIn?.twoFactor ?? false
        }
    }
}

// MARK: - Email

private struct SignInEmailPane: View {
    let module: SignInModule
    let controller: ServiceController

    @State private var on = false
    @State private var email = SignInEmail()
    @State private var password = ""
    @State private var testAddress = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Send Sign-in's messages by email", isOn: $on)
            } footer: {
                Text("Authelia sends someone a code to prove it's them when they set up a one-time code or passkey. Without email, the latest message is in Codes, for you to read to them. People's addresses are in People.")
                    .foregroundStyle(.secondary)
            }

            if on {
                Section {
                    TextField("Server", text: $email.host, prompt: Text("smtp.example.com"))
                    Picker("Security", selection: $email.security) {
                        ForEach(SignInEmail.Security.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: email.security) { old, new in
                        if email.port == old.defaultPort { email.port = new.defaultPort }
                    }
                    TextField("Port", value: $email.port, format: .number.grouping(.never))
                    TextField("User name", text: $email.username, prompt: Text("Leave empty if the server doesn't need one"))
                    if !email.username.isEmpty {
                        SecureField("Password", text: $password,
                                    prompt: Text(hasSavedPassword ? "Saved (type to change)" : "Required"))
                    }
                } header: {
                    Text("Mail server")
                } footer: {
                    Text("The password is kept where only Sign-in can read it; MacServ can't show it again.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Address", text: $email.sender, prompt: Text(module.settings.cookieDomain.isEmpty ? "auth@example.com" : "auth@\(module.settings.cookieDomain)"))
                    TextField("Name", text: $email.senderName)
                } header: {
                    Text("Messages come from")
                }

                Section {
                    TextField("Send a test to", text: $testAddress, prompt: Text("you@example.com"))
                    HStack {
                        Spacer()
                        Button("Send Test Email") {
                            work {
                                guard email.username.isEmpty || !password.isEmpty else {
                                    throw MacServError("Type the password to send a test: MacServ can't read the saved one.")
                                }
                                try await email.sendTest(password: password, to: testAddress)
                                message = "Sent. Check \(testAddress)'s inbox (and junk folder)."
                            }
                        }
                        .disabled(isWorking || email.host.isEmpty || testAddress.isEmpty)
                    }
                } header: {
                    Text("Test")
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("Save") {
                        work {
                            try await module.setEmail(on ? email : nil, password: password.isEmpty ? nil : password, in: controller.context)
                            password = ""
                            guard await controller.applySettings() else { throw MacServError(controller.lastError ?? "Couldn't apply the change.") }
                            message = on ? "Saved. Sign-in sends its messages by email." : "Saved. Sign-in's messages are in Codes."
                        }
                    }
                    .disabled(isWorking || !changed)
                }
            }

            if let error { Section { Text(error).foregroundStyle(.red).textSelection(.enabled) } }
            if let message, error == nil { Section { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
        }
        .formStyle(.grouped)
        .onAppear {
            on = module.settings.email != nil
            email = module.settings.email ?? SignInEmail()
            if email.sender.isEmpty, !module.settings.cookieDomain.isEmpty { email.sender = "auth@\(module.settings.cookieDomain)" }
        }
    }

    private var hasSavedPassword: Bool { SignInModule.exists(SignInPaths.secret(SignInPaths.emailPasswordFile)) }

    private var changed: Bool {
        on ? (email != module.settings.email || !password.isEmpty) : module.settings.email != nil
    }

    private func work(_ body: @escaping () async throws -> Void) {
        Task {
            isWorking = true
            error = nil
            message = nil
            defer { isWorking = false }
            do { try await body() } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Codes

private struct SignInCodesPane: View {
    let module: SignInModule
    let controller: ServiceController
    @State private var messages: [String] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(module.settings.email == nil
                 ? "When someone sets up a one-time code or passkey, Authelia sends them a code to prove it's them. Sign-in isn't sending email (see Email), so the latest message is here: read the code to them."
                 : "Sign-in sends its messages by email now (see Email). Messages from before then are here.")
                .font(.callout).foregroundStyle(.secondary).padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if messages.isEmpty { Text("No messages yet.").foregroundStyle(.secondary) }
                    ForEach(messages, id: \.self) { text in
                        Text(text).font(.body.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .padding(12)
            }
            Divider()
            HStack {
                Spacer()
                Button("Refresh") { Task { await load() } }
            }
            .padding(8)
        }
        .task { await load() }
    }

    private func load() async {
        do {
            messages = try await module.messages(in: controller.context)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif
