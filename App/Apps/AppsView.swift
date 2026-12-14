#if SYSTEM_SERVICES
import SwiftUI
import UniformTypeIdentifiers

/// Apps MacServ can set up, and the ones it has.
struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var installing: AppDefinition?
    @State private var removing: InstalledApp?
    @State private var updating: InstalledApp?
    @State private var showingLog: InstalledApp?
    /// The catalog, read again when profiles change.
    @State private var catalog = AppDefinition.catalog
    @State private var profileProblems = ProfileCatalog.shared.problems
    @State private var checkingProfiles = false
    @State private var profileMessage: String?
    @State private var importing: ComposeImporter.Draft?

    private var store: AppsStore { model.apps }
    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !store.installed.isEmpty {
                    Text("Installed").font(.title2.bold())
                    VStack(spacing: 10) {
                        ForEach(store.installed) { app in installedRow(app) }
                    }
                }
                if let error = store.lastError, installing == nil {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
                    if FullDiskAccess.isRefusal(error) { FullDiskAccessHelp() }
                }
                availableHeader
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(catalog) { app in catalogCard(app) }
                }
                Text("Every app gets its own website, with HTTPS when you have a certificate for its address. Native apps and services keep running without anyone logged in. Apps in containers, and Mac apps such as Jellyfin, run while you're logged in, so for a server turn on automatic login. Back up apps' folders and volumes with This Mac › Backups, and databases with MariaDB's backups.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Apps")
        .sheet(item: $installing) { app in
            if app.kind == .nativePHP { WordPressInstaller(appID: app.id) } else { AppInstaller(definition: app) }
        }
        .task {
            while !Task.isCancelled {
                await store.refreshStatus(model: model)
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(item: $showingLog) { app in AppLogSheet(app: app) }
        .sheet(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } })) {
            if let importing {
                ProfileImportSheet(draft: importing) { name in
                    reloadCatalog()
                    profileMessage = "\(name) was added to Available. Its profile is in \(ProfileCatalog.myDirectory)."
                }
            }
        }
        .confirmationDialog("Update \(updating?.name ?? "")?", isPresented: Binding(get: { updating != nil }, set: { if !$0 { updating = nil } }),
                            presenting: updating) { app in
            Button("Update") { Task { await store.update(app, model: model) } }
        } message: { app in
            Text(store.updateDescription(app, model: model))
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { app in
            Button("Remove", role: .destructive) { Task { await store.remove(app, model: model) } }
        } message: { app in
            Text(removalMessage(app))
        }
    }

    @ViewBuilder private var availableHeader: some View {
        HStack {
            Text("Available").font(.title2.bold())
            Spacer()
            if checkingProfiles { ProgressView().controlSize(.small) }
            if Edition.communityProfiles {
                Button("Check for New Apps") { Task { await checkForNewApps() } }
                    .disabled(checkingProfiles)
                    .help("Download the newest app profiles from the MacServ apps repository")
            }
            if Edition.approvedApps == nil {
                Button("Import docker-compose.yml…") { chooseComposeFile() }
                    .help("Make an app from a docker-compose.yml, checked by you before it's saved")
            }
        }
        if let profileMessage {
            Text(profileMessage).font(.callout).foregroundStyle(.secondary)
        }
        ForEach(profileProblems, id: \.self) { problem in
            Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).textSelection(.enabled)
        }
    }

    private func installedRow(_ app: InstalledApp) -> some View {
        let definition = store.definition(of: app)
        let status = store.statuses[app.id]
        let busy = store.busy.contains(app.id)
        return HStack(spacing: 12) {
            Image(systemName: definition?.symbol ?? "app").font(.title).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name).font(.headline)
                    if let status {
                        StatusDot(state: status.state == .running ? .running : status.state == .unknown ? .notInstalled : status.state == .stopped ? .stopped : .failed)
                        Text(status.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    if status?.updateAvailable == true {
                        Text("Update available").font(.caption).foregroundStyle(.orange)
                    }
                    if app.profileVersion != nil, store.newerProfileVersion(of: app) != nil {
                        Text("Newer profile").font(.caption).foregroundStyle(.orange)
                            .help("Its profile has a newer version: Manage › Update… applies it")
                    }
                }
                Text("\(definition?.name ?? app.appID)\(app.installedVersion.isEmpty ? "" : " \(app.installedVersion)") · \(app.url)\(app.testOnThisMac == true ? " · test address, this Mac only" : "")")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if app.setupPending == true, let steps = definition?.nextSteps, !steps.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Label {
                            Text("**Next steps:** \(steps)").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        } icon: {
                            Image(systemName: "list.bullet.clipboard").foregroundStyle(.orange)
                        }
                        .font(.callout)
                        Button("Done") { store.finishSetup(app) }
                            .controlSize(.small)
                            .help("You've done these: stop showing them, and the alert in Overview")
                    }
                    .padding(.top, 4)
                }
            }
            Spacer()
            if busy || store.isWorking { ProgressView().controlSize(.small) }
            Button("Open") { open(app.url) }
            if !app.adminURL.isEmpty, app.adminURL != app.url {
                Button("Dashboard") { open(app.adminURL) }
                    .help("Manage it in its own dashboard")
            }
            Menu {
                if definition?.controls.canStop == true {
                    if status?.state == .stopped {
                        Button("Start") { Task { await store.control(app, .start, model: model) } }
                    } else {
                        Button("Stop") { Task { await store.control(app, .stop, model: model) } }
                    }
                    Button("Restart") { Task { await store.control(app, .restart, model: model) } }
                    Divider()
                }
                Button(updateTitle(definition)) { updating = app }
                if definition?.kind != .nativePHP { Button("Log…") { showingLog = app } }
                if let folder = [app.folder, app.dataFolder ?? ""].first(where: { !$0.isEmpty }) {
                    Button("Show Files") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) }
                }
                Divider()
                Button("Remove…", role: .destructive) { removing = app }
            } label: {
                Text("Manage")
            }
            .fixedSize()
            .disabled(busy || store.isWorking)
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func catalogCard(_ app: AppDefinition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: app.symbol).font(.title2).frame(width: 30)
                Text(app.name).font(.headline)
                Spacer()
                if app.isAvailable {
                    Button("Install…") { installing = app }.disabled(store.isWorking)
                } else {
                    Text("Coming soon").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(app.summary).font(.callout)
            HStack(spacing: 6) {
                Text(app.kindTitle).font(.caption).foregroundStyle(.secondary)
                if let badge = sourceBadge(app.source) {
                    Text(badge).font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .help(app.source == .community ? "From the MacServ apps repository, written by its contributors"
                              : app.source == .updated ? "A newer version of this app's profile, from the MacServ apps repository" : "Your own app profile")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .opacity(app.isAvailable ? 1 : 0.6)
    }

    private func sourceBadge(_ source: AppDefinition.Source) -> String? {
        switch source {
        case .community: "Community"
        case .updated: "Updated"
        case .mine: "Yours"
        case .builtIn, .included: nil
        }
    }

    private func reloadCatalog() {
        ProfileCatalog.shared.reload()
        catalog = AppDefinition.catalog
        profileProblems = ProfileCatalog.shared.problems
    }

    private func checkForNewApps() async {
        checkingProfiles = true
        defer { checkingProfiles = false }
        let before = Set(catalog.map(\.id))
        do {
            _ = try await ProfileCatalog.shared.updateCommunityProfiles()
            reloadCatalog()
            let added = catalog.filter { !before.contains($0.id) }.map(\.name)
            profileMessage = added.isEmpty ? "No new apps." : "New: \(added.joined(separator: ", "))."
        } catch {
            profileMessage = error.localizedDescription
        }
    }

    private func chooseComposeFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a docker-compose.yml (or compose.yaml)"
        panel.allowedContentTypes = [.yaml, .plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 256_000 else { throw MacServError("That file is too big for a docker-compose.yml.") }
            importing = try ComposeImporter.draft(fromCompose: String(decoding: data, as: UTF8.self))
            profileMessage = nil
        } catch {
            profileMessage = "Couldn't import \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    private func updateTitle(_ definition: AppDefinition?) -> String {
        switch definition?.controls.updates {
        case .ownDashboard: "Update in Its Dashboard…"
        case .instructions: "How to Update…"
        default: "Update…"
        }
    }

    private func removalMessage(_ app: InstalledApp) -> String {
        var parts = ["Its website is deleted."]
        if app.containerID != nil { parts.append("Its container is deleted, but its data volume is kept (installing it again uses it; delete it in Containers › Volumes).") }
        if !app.database.isEmpty { parts.append("Its database is deleted: MariaDB › Settings › Backups has last night's copy.") }
        if !app.folder.isEmpty { parts.append("Its files (\(app.folder)) go to the Trash.") }
        if let folder = app.dataFolder { parts.append("Its files in \(folder) are kept.") }
        if app.rootFolder != nil { parts.append("Its settings and statistics are deleted. Point your devices or router at another DNS server first, or they'll stop finding websites.") }
        if let database = app.postgresDatabase { parts.append("Its PostgreSQL database \(database) is kept (installing it again uses it).") }
        if app.launchAgentLabel != nil { parts.append("Jellyfin stays in Applications with its settings and library, but no longer opens at login.") }
        return parts.joined(separator: " ")
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}

/// WordPress and MediaWiki: PHP websites with a MariaDB database.
private struct WordPressInstaller: View {
    let appID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var request = WordPressRequest()
    @State private var confirmation = ""
    @State private var folderEdited = false
    @State private var error: String?
    @State private var finished = false

    private var store: AppsStore { model.apps }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install \(name)").font(.headline)
            if store.steps.isEmpty || (!store.isWorking && !finished && error != nil) || store.steps.allSatisfy({ $0.state == .waiting }) {
                form
            } else {
                progress
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                if finished {
                    if let app = store.installed.last {
                        Button("Open Dashboard") { if let url = URL(string: app.adminURL) { NSWorkspace.shared.open(url) } }
                    }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(store.isWorking)
                    Button("Install") { Task { await install() } }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isWorking)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            request.appID = appID
            if request.isMediaWiki { request.adminUser = "Admin" }
        }
    }

    private var name: String { request.isMediaWiki ? "MediaWiki" : "WordPress" }

    private var wordPressAddressFooter: String {
        #if TEST_ADDRESSES
        if request.testOnThisMac {
            return "MacServ points the address at this Mac (in /etc/hosts), so it works in any browser here but not on other computers. Use a name ending in .\(LocalHostNames.homeDomain), such as \(LocalHostNames.suggestion(for: hostWord)), so Sign-in can protect it too. Removing the app removes the address."
        }
        #endif
        return "The address needs to reach this Mac: for a public site, point the domain at your internet connection (Help › Reach your server from the internet). If you have a certificate for it, the site uses HTTPS."
    }
    private var hostWord: String { request.isMediaWiki ? "wiki" : "blog" }

    private var addressPrompt: String {
        #if TEST_ADDRESSES
        if request.testOnThisMac { return LocalHostNames.suggestion(for: hostWord) }
        #endif
        return "\(hostWord).example.com"
    }

    private var form: some View {
        Form {
            Section {
                #if TEST_ADDRESSES
                Toggle("Just on this Mac (no domain needed)", isOn: $request.testOnThisMac)
                    .onChange(of: request.testOnThisMac) { _, test in
                        let suggested = LocalHostNames.suggestion(for: hostWord)
                        if test, request.domain.isEmpty { request.domain = suggested } else if !test, request.domain == suggested { request.domain = "" }
                    }
                #endif
                TextField("Website address", text: $request.domain, prompt: Text(addressPrompt))
                    .onChange(of: request.domain) { _, domain in
                        if !folderEdited { request.folder = WordPressRequest.defaultFolder(for: domain.lowercased(), appID: appID) }
                    }
                TextField(request.isMediaWiki ? "Wiki name" : "Site title", text: $request.title, prompt: Text(request.isMediaWiki ? "Our Wiki" : "My Blog"))
                LabeledContent("Folder", value: request.folder.isEmpty ? WordPressRequest.defaultFolder(for: "", appID: appID) : request.folder)
            } footer: {
                Text(wordPressAddressFooter)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("\(name) administrator") {
                TextField("User name", text: $request.adminUser)
                if !request.isMediaWiki {
                    TextField("Email", text: $request.adminEmail, prompt: Text("you@example.com"))
                }
                SecureField("Password", text: $request.adminPassword)
                SecureField("Confirm password", text: $confirmation)
            }
        }
        .formStyle(.grouped)
        .frame(height: 400)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(store.steps) { step in
                HStack(spacing: 10) {
                    Group {
                        switch step.state {
                        case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
                        case .working: ProgressView().controlSize(.small)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        }
                    }
                    .frame(width: 20)
                    Text(step.title)
                }
            }
            if finished, let app = store.installed.last {
                Text(request.isMediaWiki
                     ? "MediaWiki is ready at \(app.url). Log in with the administrator you chose. Anyone can read it; only people with accounts can edit, and you make accounts at Special:CreateAccount. Its settings are in LocalSettings.php in its folder."
                     : "WordPress is ready at \(app.url). Log in to the dashboard with the administrator you chose. WordPress installs its own updates from its dashboard.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 8)
    }

    private func install() async {
        error = nil
        request.domain = request.domain.trimmingCharacters(in: .whitespaces).lowercased()
        if request.folder.isEmpty { request.folder = WordPressRequest.defaultFolder(for: request.domain, appID: appID) }
        guard request.adminPassword == confirmation else { error = "The passwords don't match."; return }
        do { try request.validate() } catch { self.error = error.localizedDescription; return }
        finished = request.isMediaWiki ? await store.installMediaWiki(request, model: model) : await store.installWordPress(request, model: model)
        if !finished { error = store.lastError }
    }
}

/// Installs any app other than WordPress: an address (or a test address on this Mac) and
/// whatever administrator details the app needs.
private struct AppInstaller: View {
    let definition: AppDefinition
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var request = AppRequest()
    @State private var confirmation = ""
    @State private var error: String?
    @State private var finished = false
    @State private var started = false

    private var store: AppsStore { model.apps }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install \(definition.name)").font(.headline)
            if !started || (!store.isWorking && !finished && error != nil) {
                form
            } else {
                progress
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                if finished {
                    if let app = store.installed.last {
                        Button("Open \(definition.name)") { if let url = URL(string: app.url) { NSWorkspace.shared.open(url) } }
                    }
                    Button("Done") { store.oneTimeSecret = nil; dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(store.isWorking)
                    Button("Install") { Task { await install() } }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isWorking)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            request.appID = definition.id
            if definition.id == "forgejo" { request.adminUser = NSUserName().lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" } }
        }
        .interactiveDismissDisabled(store.isWorking)
    }

    private var form: some View {
        Form {
            Section {
                #if TEST_ADDRESSES
                Toggle("Just on this Mac (no domain needed)", isOn: $request.testOnThisMac)
                    .onChange(of: request.testOnThisMac) { _, test in
                        let suggested = LocalHostNames.suggestion(for: definition.id)
                        if test, request.domain.isEmpty { request.domain = suggested } else if !test, request.domain == suggested { request.domain = "" }
                    }
                TextField("Website address", text: $request.domain,
                          prompt: Text(request.testOnThisMac ? LocalHostNames.suggestion(for: definition.id) : definition.addressPrompt))
                #else
                TextField("Website address", text: $request.domain, prompt: Text(definition.addressPrompt))
                #endif
            } footer: {
                Text(addressFooter).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if definition.fields.contains(.adminUser) || definition.fields.contains(.adminPassword) {
                Section("\(definition.name) administrator") {
                    if definition.fields.contains(.adminUser) {
                        TextField("User name", text: $request.adminUser)
                    } else {
                        LabeledContent("User name", value: "admin")
                    }
                    if definition.fields.contains(.adminEmail) {
                        TextField("Email", text: $request.adminEmail, prompt: Text("you@example.com"))
                    }
                    if definition.fields.contains(.adminPassword) {
                        SecureField("Password", text: $request.adminPassword)
                        SecureField("Confirm password", text: $confirmation)
                    }
                }
            }
            if !definition.choosableFolders.isEmpty {
                Section {
                    ForEach(definition.choosableFolders, id: \.name) { folder in
                        ChosenFolderRow(folder: folder, chosen: $request.folders[folder.name], domain: request.domain)
                    }
                } header: {
                    Text("Folders")
                } footer: {
                    Text("Use folders you already have, or let MacServ make new ones in the app's folder. MacServ never deletes a folder you choose, even when the app is removed.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            #if DNS_SERVER
            if definition.fields.contains(.dnsAddress) {
                Section {
                    Picker("Answer DNS on", selection: $request.dnsAddress) {
                        ForEach(AdGuardRecipe.networkAddresses(), id: \.self) { Text($0).tag($0) }
                    }
                    .onAppear { if request.dnsAddress.isEmpty { request.dnsAddress = AdGuardRecipe.networkAddresses().first ?? "" } }
                } header: {
                    Text("DNS")
                } footer: {
                    Text("Devices use this address as their DNS server. Give this Mac a fixed address first (a DHCP reservation on your router), then point your router's DNS setting at it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            #endif
            Section {
                Text(definition.summary)
                Text(requirements).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(height: (definition.fields.isEmpty ? 300 : 440) + CGFloat(min(definition.choosableFolders.count, 3)) * 60)
    }

    private var addressFooter: String {
        #if TEST_ADDRESSES
        if request.testOnThisMac {
            return "MacServ points the address at this Mac (in /etc/hosts) and makes it a certificate this Mac trusts, so it works with HTTPS in browsers here but not on other computers. Use a name ending in .\(LocalHostNames.homeDomain), such as \(LocalHostNames.suggestion(for: definition.id)), so Sign-in can protect it too."
        }
        #endif
        var text = "Point the address at your server first (Help › Reach your server from the internet)."
        text += definition.needsHTTPS
            ? " \(definition.name) needs HTTPS, so get a certificate for the address in Certificates before installing."
            : " If you have a certificate for it, the site uses HTTPS."
        return text
    }

    private var requirements: String {
        switch definition.kind {
        case .container: "MacServ downloads its container image (installing Containers if needed), keeps its data in a volume, and passes the website's requests to it."
        #if DNS_SERVER
        case .homebrewService where definition.id == "adguard":
            "MacServ downloads AdGuard Home from AdGuard, checks AdGuard's signature, and runs it as a system service (DNS needs root) from a folder only root can change. Its admin pages are behind the website."
        #endif
        case .homebrewService: "MacServ installs it from Homebrew and runs it as its own hidden account, keeping its files in /Users/Shared/Apps."
        case .macApp: "MacServ installs the Jellyfin app from Homebrew and opens it whenever you log in."
        case .nativePHP: "Needs Web, PHP and MariaDB (running)."
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(store.steps) { step in
                HStack(spacing: 10) {
                    Group {
                        switch step.state {
                        case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
                        case .working: ProgressView().controlSize(.small)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        }
                    }
                    .frame(width: 20)
                    Text(step.title)
                }
            }
            if finished, let app = store.installed.last {
                Text("\(definition.name) is ready at \(app.url).")
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                if !definition.nextSteps.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(definition.nextSteps).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            Text("Apps keeps showing these, with an alert in Overview, until you click Done beside the app.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Label("Next steps", systemImage: "list.bullet.clipboard")
                    }
                }
                if let secret = store.oneTimeSecret {
                    GroupBox {
                        Text(secret).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text("Note this now: it isn't shown again")
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func install() async {
        error = nil
        request.domain = request.domain.trimmingCharacters(in: .whitespaces).lowercased()
        request.adminUser = request.adminUser.trimmingCharacters(in: .whitespaces)
        request.adminEmail = request.adminEmail.trimmingCharacters(in: .whitespaces)
        if definition.fields.contains(.adminPassword), request.adminPassword != confirmation { error = "The passwords don't match."; return }
        do { try request.validate(definition) } catch { self.error = error.localizedDescription; return }
        started = true
        finished = await store.install(request, model: model)
        if !finished { error = store.lastError }
    }
}

private struct AppLogSheet: View {
    let app: InstalledApp
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Log for \(app.name)").font(.headline)
            ScrollView {
                Text(!loaded ? "Loading…" : text.map { $0.isEmpty ? "Nothing logged yet." : $0 } ?? "MacServ doesn't know where \(app.name) keeps its log.")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            HStack {
                Spacer()
                Button("Refresh") { Task { await load() } }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 500)
        .task { await load() }
    }

    private func load() async {
        text = await model.apps.log(of: app, model: model)
        loaded = true
    }
}

/// A profile made from a docker-compose.yml: what didn't carry over, and the profile to check
/// and change before it's saved.
private struct ProfileImportSheet: View {
    let draft: ComposeImporter.Draft
    let saved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import docker-compose.yml").font(.headline)
            Text("Check the profile below before saving it. Change its id, name and summary, and make sure each setting in environment is right: MacServ's PostgreSQL and Valkey are used instead of the file's own databases.")
                .font(.callout).foregroundStyle(.secondary)
            if !draft.notes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(draft.notes, id: \.self) { note in
                            Label(note, systemImage: "info.circle").font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .autocorrectionDisabled()
                .border(.separator)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if let format = URL(string: Links.profilesRepository) { Link("Profile format", destination: format) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 640)
        .onAppear { text = (try? draft.profile.encoded()) ?? "" }
    }

    private func save() {
        do {
            let profile = try AppProfile.decode(text)
            if ProfileCatalog.shared.entry(profile.id).map({ $0.source != .mine }) == true {
                throw MacServError("There's already an app with the id “\(profile.id)”: choose another.")
            }
            _ = try ProfileCatalog.shared.save(profile)
            saved(profile.name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One folder in an app's installer: the app's own (the default) or one you choose.
private struct ChosenFolderRow: View {
    let folder: AppDefinition.ChoosableFolder
    @Binding var chosen: String?
    let domain: String

    var body: some View {
        LabeledContent {
            HStack {
                if chosen != nil {
                    Button("Use a New Folder") { chosen = nil }
                }
                Button("Choose…") { choose() }
            }
        } label: {
            Text(folder.label)
            Text(description)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private var description: String {
        if let chosen { return chosen + (folder.readOnly ? " (read only)" : "") }
        let base = domain.isEmpty ? "/Users/Shared/Apps/<address>" : AppRequest.folder(for: domain)
        return "New: " + AppRecipes.folderPath(base, folder.name)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder for \(folder.label)."
        panel.prompt = "Use Folder"
        if let chosen { panel.directoryURL = URL(fileURLWithPath: chosen) }
        if panel.runModal() == .OK, let url = panel.url { chosen = url.standardizedFileURL.path }
    }
}
#endif
