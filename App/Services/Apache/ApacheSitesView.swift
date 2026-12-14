#if SYSTEM_SERVICES
import AppKit
import SwiftUI

// MARK: - Sites pane

/// The list of websites, like Server Admin's Sites pane. Editing opens a sheet; changes are kept
/// in the settings draft until the main Save.
struct ApacheSitesPane: View {
    @Binding var draft: ApacheSettings
    var phpChoices: [PHPChoice] = []
    /// Set by Overview's Edit buttons: open this website's editor.
    @Binding var requestedEdit: UUID?
    @State private var selection: WebSite.ID?
    @State private var editing: WebSite?
    @State private var backupError: String?

    private var isDefaultSelected: Bool { selection == draft.defaultSite.id }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                row(for: draft.defaultSite, subtitle: "Every port · " + summary(draft.defaultSite, showAddress: false)) {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.secondary)
                        .help("The default website")
                } badge: {
                    Text("Default").font(.caption).foregroundStyle(.secondary)
                }

                ForEach($draft.sites) { $site in
                    row(for: site, subtitle: summary(site, showAddress: true)) {
                        Toggle("Enabled", isOn: $site.isEnabled)
                            .labelsHidden()
                            .help(site.isEnabled ? "Turn this website off" : "Turn this website on")
                    } badge: {
                        if !site.isEnabled { Text("Off").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .contextMenu(forSelectionType: WebSite.ID.self) { ids in
                if let id = ids.first {
                    Button("Edit…") { edit(id) }
                    if let site = site(id), !site.isProxy {
                        Button("Back Up Folder…") { backUp(site) }
                    }
                    if id != draft.defaultSite.id {
                        Button("Duplicate") { duplicate(id) }
                        Divider()
                        Button("Delete", role: .destructive) { delete(id) }
                    }
                }
            } primaryAction: { ids in
                if let id = ids.first { edit(id) }
            }

            Divider()
            HStack {
                Button { addSite() } label: { Image(systemName: "plus") }
                    .help("Add a website")
                Button { if let selection { delete(selection) } } label: { Image(systemName: "minus") }
                    .disabled(selection == nil || isDefaultSelected)
                    .help(isDefaultSelected ? "The default website can't be deleted" : "Delete the selected website")
                Spacer()
                Text(draft.sites.isEmpty
                     ? "Click + to host another website. Requests for any other name go to the default website."
                     : "Click Edit to change a website. Changes apply when you click Save.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .alert("The backup couldn't be made", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK") { backupError = nil }
        } message: {
            Text(backupError ?? "")
        }
        .task(id: requestedEdit) {
            guard let id = requestedEdit else { return }
            requestedEdit = nil
            selection = id
            edit(id)
        }
        .sheet(item: $editing) { site in
            let isDefault = site.id == draft.defaultSite.id
            SiteEditorView(site: site, isDefault: isDefault, userNames: draft.webUsers.map(\.name), phpChoices: phpChoices) { updated in
                if isDefault {
                    draft.defaultSite = updated
                } else if let index = draft.sites.firstIndex(where: { $0.id == updated.id }) {
                    draft.sites[index] = updated
                } else {
                    draft.sites.append(updated)
                }
                selection = updated.id
            }
        }
    }

    /// One website in the list, with an Edit button so it's obvious each site has settings.
    private func row<Leading: View, Badge: View>(
        for site: WebSite,
        subtitle: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder badge: () -> Badge
    ) -> some View {
        HStack(spacing: 10) {
            leading().frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(site.displayName).font(.headline)
                    badge()
                }
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Edit…") { edit(site.id) }
                .help("Change \(site.displayName)'s folder, options, aliases, realms and logging")
        }
        .padding(.vertical, 2)
        .tag(site.id)
    }

    private func summary(_ site: WebSite, showAddress: Bool) -> String {
        var parts = [site.documentRoot]
        if showAddress { parts.insert(site.address.isEmpty ? "All addresses" : site.address, at: 0) }
        if site.https { parts.append("HTTPS") }
        if site.webDAV { parts.append("WebDAV") }
        if !site.realms.isEmpty { parts.append("\(site.realms.count) realm\(site.realms.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func site(_ id: WebSite.ID) -> WebSite? {
        id == draft.defaultSite.id ? draft.defaultSite : draft.sites.first { $0.id == id }
    }

    /// Saves a zip of the website's folder where you choose, and shows it in the Finder.
    private func backUp(_ site: WebSite) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Backup Here"
        panel.message = "Choose where to save a zip of \(site.displayName)'s web folder."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let folder = URL(fileURLWithPath: site.documentRoot)
        Task {
            do {
                let made = try await SiteBackup.make(of: folder, into: destination)
                NSWorkspace.shared.activateFileViewerSelecting([made])
            } catch { backupError = error.localizedDescription }
        }
    }

    private func addSite() {
        editing = WebSite()
    }

    private func edit(_ id: WebSite.ID) {
        editing = id == draft.defaultSite.id ? draft.defaultSite : draft.sites.first { $0.id == id }
    }

    private func duplicate(_ id: WebSite.ID) {
        guard var copy = draft.sites.first(where: { $0.id == id }) else { return }
        copy.id = UUID()
        copy.domainName = "copy-of-" + copy.domainName
        copy.isEnabled = false
        draft.sites.append(copy)
        selection = copy.id
    }

    private func delete(_ id: WebSite.ID) {
        guard id != draft.defaultSite.id else { return }
        draft.sites.removeAll { $0.id == id }
        if selection == id { selection = nil }
    }
}

// MARK: - Site editor

/// Edits one website, with Server Admin's per-site panes.
struct SiteEditorView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case https = "HTTPS"
        case options = "Options"
        case aliases = "Aliases"
        case realms = "Realms"
        case logging = "Logging"
        var id: Self { self }
    }

    @State var site: WebSite
    /// The default website answers on every port and uses the main logs, so it has no address,
    /// port or Logging pane.
    var isDefault = false
    let userNames: [String]
    var phpChoices: [PHPChoice] = []
    let onSave: (WebSite) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pane: Pane = .general
    @State private var error: String?

    private var panes: [Pane] { isDefault ? Pane.allCases.filter { $0 != .logging } : Pane.allCases }

    var body: some View {
        VStack(spacing: 0) {
            if isDefault {
                Text("Default website: answers requests for any name that doesn't match another website.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            }
            Picker("Pane", selection: $pane) {
                ForEach(panes) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Group {
                switch pane {
                case .general: SiteGeneralPane(site: $site, isDefault: isDefault, phpChoices: phpChoices)
                case .https: SiteHTTPSPane(site: $site)
                case .options: SiteOptionsPane(site: $site)
                case .aliases: SiteAliasesPane(site: $site)
                case .realms: SiteRealmsPane(site: $site, userNames: userNames)
                case .logging: SiteLoggingPane(site: $site)
                }
            }
            .frame(maxHeight: .infinity)

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .lineLimit(3)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(width: 640, height: 600)
    }

    private func save() {
        site.domainName = site.domainName.trimmingCharacters(in: .whitespaces).lowercased()
        do {
            try site.validate(userNames: Set(userNames))
        } catch {
            self.error = error.localizedDescription
            return
        }
        onSave(site)
        dismiss()
    }
}

private struct SiteGeneralPane: View {
    @Binding var site: WebSite
    let isDefault: Bool
    let phpChoices: [PHPChoice]
    @Environment(AppModel.self) private var model
    @State private var choosingFolder = false
    @State private var askForWriteAccess = 0

    var body: some View {
        Form {
            Section {
                TextField("Domain name", text: $site.domainName, prompt: Text("www.example.com"))
                TextField("Other names", text: spaceSeparated($site.serverAliases), prompt: Text("example.com *.example.com"))
            } footer: {
                Text(isDefault
                     ? "This is also the server's name, which Apache uses when it builds links back to itself. The default website answers for any name, so other names are optional."
                     : "Visitors reach this website using any of these names. Each name must point to this Mac in DNS, or in /etc/hosts for testing.")
                    .foregroundStyle(.secondary)
            }
            if !isDefault {
                Section {
                    TextField("Address", text: $site.address, prompt: Text("All addresses"))
                    TextField("Port", value: $site.port, format: .number.grouping(.never))
                } footer: {
                    Text("Port 80 is the standard web port. MacServ also listens on any port you use here.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Serves", selection: Binding(
                    get: { site.isProxy },
                    set: { isProxy in site.proxyTarget = isProxy ? (site.proxyTarget.isEmpty ? "http://127.0.0.1:20000" : site.proxyTarget) : "" }
                )) {
                    Text("Files in a folder").tag(false)
                    Text("An app (proxy)").tag(true)
                }
                .pickerStyle(.segmented)
                if site.isProxy {
                    HStack {
                        TextField("App address", text: $site.proxyTarget, prompt: Text("http://127.0.0.1:20000"))
                        Menu("Framework") {
                            ForEach(ProxyPresets.all) { preset in
                                Button(ProxyPresets.title(preset, running: ProxyPresets.isListening(preset.port))) { site.proxyTarget = "http://127.0.0.1:\(preset.port)" }
                            }
                        }
                        .fixedSize()
                        Menu("Container") {
                            let choices = containerChoices
                            if choices.isEmpty { Text("No container publishes a port to this Mac yet") }
                            ForEach(choices, id: \.url) { choice in
                                Button(choice.title) { site.proxyTarget = choice.url }
                            }
                        }
                        .fixedSize()
                    }
                }
            } footer: {
                Text(site.isProxy
                     ? "Requests are passed to the app, which sees the visitor's address (X-Forwarded-For) and whether they used HTTPS (X-Forwarded-Proto). WebSockets work too. Realms, HTTPS, caching and Let's Encrypt still apply in front of it."
                     : "Serves the files in the web folder below.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Web folder") {
                    HStack {
                        Text(site.documentRoot).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Choose…") { choosingFolder = true }
                    }
                }
                WebFolderAccessRow(path: site.documentRoot, needed: site.webDAV, askToken: askForWriteAccess)
                TextField("Default index files", text: spaceSeparated($site.directoryIndex), prompt: Text("index.html index.php"))
                if let warning = indexWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                TextField("“Not found” page", text: $site.notFoundPage, prompt: Text("Apache's own, or a path such as /404.html"))
                if !isDefault {
                    TextField("Administrator email", text: $site.serverAdmin, prompt: Text("Same as the server's"))
                }
            } footer: {
                Text("Apache runs as the _www user, so it must be able to read the web folder. Folders inside your home folder usually aren't readable by _www; /Users/Shared or /opt/homebrew/var/www are simpler.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("PHP", selection: $site.phpVersion) {
                    Text("Off").tag("")
                    ForEach(phpChoices) { Text($0.title).tag($0.id) }
                    // A version that has since been removed from PHP's list.
                    if !site.phpVersion.isEmpty, !phpChoices.contains(where: { $0.id == site.phpVersion }) {
                        Text("\(site.phpVersion) (not set up)").tag(site.phpVersion)
                    }
                }
                .onChange(of: site.phpVersion) { old, version in
                    if !version.isEmpty, !site.directoryIndex.contains("index.php") { site.directoryIndex.append("index.php") }
                    // Turning PHP on: its own account is the safer default.
                    if old.isEmpty, !version.isEmpty { site.phpIsolated = true }
                }
                if !site.phpVersion.isEmpty {
                    Toggle("Run this website's PHP as its own account (recommended)", isOn: $site.phpIsolated)
                }
            } footer: {
                Text(phpChoices.isEmpty
                     ? "Set up PHP in Web › PHP to run .php files on this website."
                     : site.phpIsolated
                        ? "Its PHP runs as a hidden account (\(site.phpAccount)) that owns the web folder, so another website's PHP can't read its files. Apache can still read them, and so can you. Versions and their settings are in Web › PHP."
                        : "Its PHP runs as Apache's own user, which every such website shares. PHP applications that save uploads also need write access to their folder. Versions and their settings are in Web › PHP.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                site.documentRoot = url.path
                // WebDAV needs to change files, so offer access straight away.
                if site.webDAV { askForWriteAccess += 1 }
            }
        }
    }

    /// Containers' ports published to this Mac, for the proxy target menu.
    private var containerChoices: [(title: String, url: String)] {
        #if SYSTEM_SERVICES
        model.containers.containers.flatMap { container in
            container.ports.filter { $0.proto == "tcp" }.map { port in
                ("\(container.name) (port \(port.containerPort))", "http://127.0.0.1:\(port.hostPort)")
            }
        }
        #else
        []
        #endif
    }

    /// Without an index file (and with folder listing off) visitors get "403 Forbidden".
    private var indexWarning: String? {
        let manager = FileManager.default
        var isFolder: ObjCBool = false
        guard manager.fileExists(atPath: site.documentRoot, isDirectory: &isFolder) else {
            return "This folder doesn't exist yet."
        }
        guard isFolder.boolValue else { return "This is a file, not a folder." }
        let found = site.directoryIndex.contains { manager.fileExists(atPath: "\(site.documentRoot)/\($0)") }
        guard !found, !site.folderListing else { return nil }
        let names = site.directoryIndex.joined(separator: " or ")
        return "There's no \(names) in this folder, so visitors will see “403 Forbidden” until you add one (or turn on folder listing in Options)."
    }
}

private struct SiteHTTPSPane: View {
    @Binding var site: WebSite
    @Environment(AppModel.self) private var model
    @State private var isCreating = false
    @State private var error: String?

    private var store: CertificateStore { model.certificates }

    /// The website's names, for a new certificate.
    private var siteNames: [String] {
        var names = [site.domainName.lowercased()]
        for alias in site.serverAliases where !names.contains(alias.lowercased()) { names.append(alias.lowercased()) }
        return names.filter { !$0.isEmpty }
    }

    var body: some View {
        let ready = store.readyCertificates
        Form {
            Section {
                Toggle("Use HTTPS", isOn: $site.https)
                    .onChange(of: site.https) { _, isOn in
                        if isOn, site.certificateID == nil {
                            // Pick the first certificate that covers this website's name.
                            site.certificateID = ready.first { store.info[$0.id]?.covers(site.domainName) == true }?.id
                        }
                    }
                if site.https {
                    Picker("Certificate", selection: $site.certificateID) {
                        Text("None chosen").tag(UUID?.none)
                        ForEach(ready) { certificate in
                            Text(title(for: certificate)).tag(UUID?.some(certificate.id))
                        }
                    }
                    if let warning = coverageWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    if coverageWarning != nil {
                        HStack {
                            Button("Create Self-Signed Certificate") { Task { await createSelfSigned() } }
                                .disabled(isCreating || siteNames.isEmpty)
                            if isCreating { ProgressView().controlSize(.small) }
                        }
                        Text("A self-signed certificate for \(siteNames.joined(separator: ", ")) is fine for testing; browsers warn until you trust it (Certificates › Trust on This Mac). For a public website, get one from Let's Encrypt in Certificates instead.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    }
                    TextField("HTTPS port", value: $site.httpsPort, format: .number.grouping(.never))
                    Toggle("Send visitors from HTTP to HTTPS", isOn: $site.redirectToHTTPS)
                }
            } footer: {
                Text("HTTPS encrypts everything between visitors and this website, including realm passwords. Port 443 is the standard HTTPS port. Sending visitors to HTTPS still lets Let's Encrypt check the website over plain HTTP.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await store.refreshInfo() }
    }

    private func createSelfSigned() async {
        error = nil
        isCreating = true
        defer { isCreating = false }
        do {
            site.certificateID = try await store.createSelfSigned(name: "", domains: siteNames)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func title(for certificate: ManagedCertificate) -> String {
        guard let info = store.info[certificate.id], let days = info.daysLeft() else { return certificate.displayName }
        return "\(certificate.displayName) (\(certificate.kind.title), \(days < 0 ? "expired" : "\(days) days left"))"
    }

    /// Browsers reject a certificate that doesn't name the website.
    private var coverageWarning: String? {
        guard let id = site.certificateID else { return "Choose a certificate for HTTPS." }
        guard let info = store.info[id] else { return nil }
        let missing = ([site.domainName] + site.serverAliases.filter { !$0.hasPrefix("*.") }).filter { !info.covers($0) }
        guard !missing.isEmpty else { return nil }
        return "This certificate doesn't cover \(missing.joined(separator: ", ")), so browsers will warn visitors who use \(missing.count == 1 ? "that name" : "those names")."
    }
}

private struct SiteOptionsPane: View {
    @Binding var site: WebSite
    @State private var askForWriteAccess = 0

    var body: some View {
        Form {
            Section {
                Toggle("Folder listing", isOn: $site.folderListing)
                Toggle("CGI execution (.cgi files)", isOn: $site.cgiExecution)
                Toggle("Server-side includes (.shtml files)", isOn: $site.serverSideIncludes)
                Toggle("Allow .htaccess files to change settings", isOn: $site.allowOverrides)
                Toggle("Use the server cache (when it's on in Caching)", isOn: $site.useServerCache)
            } footer: {
                Text("Folder listings appear only when a folder has no index file. .htaccess files are common in PHP applications such as WordPress.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Let other websites' pages read this one (CORS)", isOn: $site.cors)
                Picker("Browser caching", selection: $site.browserCache) {
                    ForEach(SiteOptions.Cache.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("CORS suits an API that pages on other addresses call. “Never cache” stops browsers keeping old copies while you work on the site.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Only this Mac and the local network", isOn: $site.localNetworkOnly)
            } footer: {
                Text("Visitors from the internet get “Forbidden”, even if your router passes them on. Devices on your network (private addresses such as 192.168.x.x) and this Mac can visit it. Let's Encrypt can't check an address it can't reach, so use another certificate for HTTPS.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("WebDAV", isOn: $site.webDAV)
                    .onChange(of: site.webDAV) { _, isOn in if isOn { askForWriteAccess += 1 } }
                if site.webDAV {
                    WebFolderAccessRow(path: site.documentRoot, needed: true, askToken: askForWriteAccess)
                }
            } footer: {
                Text("WebDAV lets people open the website as a network drive (in the Finder: Go › Connect to Server) and change its files. Use Realms to choose who can change files.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SiteAliasesPane: View {
    @Binding var site: WebSite

    var body: some View {
        Form {
            Section {
                ForEach($site.aliases) { $alias in
                    HStack {
                        TextField("Path", text: $alias.urlPath, prompt: Text("/images")).frame(width: 140)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("Folder", text: $alias.folder, prompt: Text("/Users/Shared/Images"))
                        remove { site.aliases.removeAll { $0.id == alias.id } }
                    }
                }
                Button("Add Alias") { site.aliases.append(.init()) }
            } header: {
                Text("Aliases")
            } footer: {
                Text("Serve a folder from outside the web folder at a path on this website.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach($site.redirects) { $redirect in
                    HStack {
                        TextField("Path", text: $redirect.urlPath, prompt: Text("/old-page")).frame(width: 140)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("Address", text: $redirect.target, prompt: Text("https://www.example.com/new-page"))
                        Picker("Type", selection: $redirect.permanent) {
                            Text("Permanent").tag(true)
                            Text("Temporary").tag(false)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        remove { site.redirects.removeAll { $0.id == redirect.id } }
                    }
                }
                Button("Add Redirect") { site.redirects.append(.init()) }
            } header: {
                Text("Redirects")
            } footer: {
                Text("Send visitors of a path (and everything below it) to another address.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func remove(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .help("Remove")
    }
}

private struct SiteRealmsPane: View {
    @Binding var site: WebSite
    let userNames: [String]

    var body: some View {
        Form {
            if userNames.isEmpty {
                Section {
                    Label("Add people in Settings › Users first; realms let them log in to parts of this website.", systemImage: "person.crop.circle.badge.plus")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach($site.realms) { $realm in
                Section {
                    TextField("Name", text: $realm.name, prompt: Text("Private area"))
                    TextField("Path", text: $realm.urlPath, prompt: Text("/ for the whole website"))
                    Picker("Can browse", selection: $realm.browse) {
                        ForEach([WebSite.Realm.Access.everyone, .anyUser, .selectedUsers]) { Text($0.title).tag($0) }
                    }
                    if realm.browse == .selectedUsers {
                        userPicker(selection: $realm.browseUsers)
                    }
                    if site.webDAV {
                        Picker("Can author (WebDAV)", selection: $realm.author) {
                            ForEach([WebSite.Realm.Access.nobody, .anyUser, .selectedUsers]) { Text($0.title).tag($0) }
                        }
                        if realm.author == .selectedUsers {
                            userPicker(selection: $realm.authorUsers)
                        }
                    }
                    Button("Remove Realm", role: .destructive) {
                        site.realms.removeAll { $0.id == realm.id }
                    }
                } header: {
                    Text(realm.name.isEmpty ? "Realm" : realm.name)
                }
            }
            Section {
                Button("Add Realm") { site.realms.append(.init()) }
            } footer: {
                Text("A realm asks for a user name and password before showing part of the website. Passwords are sent unencrypted unless the website uses HTTPS (see its HTTPS pane).")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// Web users, plus any names this realm still lists that are no longer web users, so an
    /// out-of-date entry can be seen and switched off.
    private func userPicker(selection: Binding<[String]>) -> some View {
        let missing = selection.wrappedValue.filter { !userNames.contains($0) }
        return ForEach(userNames + missing, id: \.self) { name in
            Toggle(missing.contains(name) ? "\(name) (no longer a web user)" : name, isOn: Binding(
                get: { selection.wrappedValue.contains(name) },
                set: { isOn in
                    if isOn { selection.wrappedValue.append(name) } else { selection.wrappedValue.removeAll { $0 == name } }
                }
            ))
            .padding(.leading, 16)
        }
    }
}

private struct SiteLoggingPane: View {
    @Binding var site: WebSite

    var body: some View {
        Form {
            Section {
                Toggle("Access log", isOn: $site.accessLog)
                Toggle("Error log", isOn: $site.errorLog)
            } footer: {
                Text("Logs are kept in /Library/Logs/MacServ and appear in the Web service's Logs tab. When a log is off, this website's entries go to the server's main log instead.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Edits a list of words as one space-separated text field.
private func spaceSeparated(_ list: Binding<[String]>) -> Binding<String> {
    Binding(
        get: { list.wrappedValue.joined(separator: " ") },
        set: { list.wrappedValue = $0.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) }
    )
}

// MARK: - Web folder access

/// Whether the web server (the _www user) can change files in a website's folder, with a button
/// to allow it. Changing `askToken` re-checks the folder and asks if it isn't writable yet.
struct WebFolderAccessRow: View {
    let path: String
    /// True when the website needs to change files (WebDAV), so read-only access is a problem.
    let needed: Bool
    var askToken = 0

    @State private var status: WebFolderAccess.Status?
    @State private var isAsking = false
    @State private var isWorking = false
    @State private var error: String?

    private var folderName: String { (path as NSString).lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch status {
            case .writable:
                Label("The web server can change files in this folder.", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .readOnly:
                HStack {
                    if needed {
                        Label("The web server can't change files in this folder, so WebDAV uploads and changes will fail.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else {
                        Label("The web server can read this folder but not change it.", systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isWorking { ProgressView().controlSize(.small) }
                    Button("Give Write Access…") { isAsking = true }
                        .disabled(isWorking)
                }
            case .missing, nil:
                EmptyView()
            }
            if let error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .font(.callout)
        .task(id: path) { await check() }
        .onChange(of: askToken) {
            Task {
                await check()
                if status == .readOnly { isAsking = true }
            }
        }
        .alert("Let the web server change files in “\(folderName)”?", isPresented: $isAsking) {
            Button("Give Write Access") { Task { await grant() } }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("""
                MacServ will add a permission so the _www user, which Apache runs as, can add, change and \
                delete files in “\(path)” and everything in it. This happens now, not when you click Save. \
                Anyone a realm allows to author this website will be able to change these files.
                """)
        }
    }

    private func check() async {
        status = await WebFolderAccess.status(of: path)
    }

    private func grant() async {
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            try await WebFolderAccess.grantWrite(to: path)
        } catch {
            self.error = error.localizedDescription
        }
        await check()
    }
}
#endif
