#if !SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Web, for the sandboxed edition: the Caddy inside the app serves the folders you choose.
@MainActor @Observable
final class CaddyModule: ServiceModule {
    let id = "caddy"
    let displayName = "Web"
    let symbolName = "globe"
    let summary = "Serves your websites from folders you choose, using the Caddy web server inside this app."

    static let label = "com.macserv.mini.caddy"
    private static let settingsName = "sites"
    private static let bookmarksName = "site-bookmarks"

    private(set) var sites: [WebSite]
    private var bookmarks: [UUID: Data]
    /// Websites that ask for a password: the user name and the hash of the password.
    private(set) var logins: [UUID: SiteLogin]
    /// Compression, CORS, caching and the access log, per website.
    private(set) var options: [UUID: SiteOptions]
    private static let optionsName = "site-options"
    private static let loginsName = "site-logins"
    /// Folders whose access is open, so Caddy (a child of this app) can read them.
    private var open: [UUID: URL] = [:]

    init() {
        sites = SettingsFile.load([WebSite].self, name: Self.settingsName) ?? []
        bookmarks = SettingsFile.load([UUID: Data].self, name: Self.bookmarksName) ?? [:]
        logins = SettingsFile.load([UUID: SiteLogin].self, name: Self.loginsName) ?? [:]
        options = SettingsFile.load([UUID: SiteOptions].self, name: Self.optionsName) ?? [:]
    }

    // MARK: Sites

    /// Adds a site for a folder (chosen in an open panel, so the app may read it).
    func addSite(folder: URL) throws {
        let data = try folder.bookmarkData(options: .withSecurityScope)
        var site = WebSite()
        site.domainName = ""
        site.documentRoot = folder.path
        site.port = nextFreePort()
        site.address = Self.thisMacOnly
        site.folderListing = true
        sites.append(site)
        bookmarks[site.id] = data
        try save()
    }

    /// A website that forwards to another program, such as a development server on port 3000.
    func addProxy(target: String) throws {
        guard let clean = CaddyfileRenderer.normalizedTarget(target) else {
            throw MacServError("That isn't an address to forward to. Try a port (3000) or an address like http://localhost:3000.")
        }
        var site = WebSite()
        site.proxyTarget = clean
        site.port = nextFreePort()
        site.address = Self.thisMacOnly
        sites.append(site)
        try save()
    }

    /// A site for a folder inside the app's own container (the dashboard's): no bookmark needed, and not listed.
    @discardableResult
    func addInternalSite(folder: URL, port: Int) throws -> UUID {
        var site = WebSite()
        site.documentRoot = folder.path
        site.port = port
        sites.append(site)
        try save()
        return site.id
    }

    /// A new website answers only on this Mac until it's shared on the network.
    static let thisMacOnly = "127.0.0.1"

    /// True for sites the app made for itself, which Web's list leaves alone.
    func isInternal(_ site: WebSite) -> Bool {
        site.documentRoot.hasPrefix(Self.directory.appendingPathComponent("dashboard").path)
    }

    /// Opens the access you gave to a website's folder (once), and returns the folder.
    @discardableResult
    func openFolder(of site: WebSite) throws -> URL {
        if let url = open[site.id] { return url }
        guard let data = bookmarks[site.id] else { throw MacServError("MacServ Mini lost access to \(site.documentRoot). Remove the site and add it again.") }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else {
            throw MacServError("MacServ Mini can't open \(url.path) any more. Remove the site and add it again.")
        }
        open[site.id] = url
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { bookmarks[site.id] = fresh; try save() }
        return url
    }

    /// Zips a website's folder into a folder you choose.
    func backUp(_ site: WebSite, into destination: URL) async throws -> URL {
        let folder = isInternal(site) ? URL(fileURLWithPath: site.documentRoot) : try openFolder(of: site)
        return try await SiteBackup.make(of: folder, into: destination)
    }

    func removeSite(_ id: UUID) throws {
        open[id]?.stopAccessingSecurityScopedResource()
        open[id] = nil
        sites.removeAll { $0.id == id }
        bookmarks[id] = nil
        logins[id] = nil
        options[id] = nil
        try save()
    }

    func setOptions(_ new: SiteOptions, for id: UUID) throws {
        options[id] = new == SiteOptions() ? nil : new
        try save()
    }

    /// Where a website's access log is written (inside the app's own Logs folder, so it shows in the Logs tab).
    static func accessLogPath(for site: WebSite) -> String { UserServiceHost.logPath(for: "access-\(site.port)") }

    func update(_ site: WebSite) throws {
        guard let index = sites.firstIndex(where: { $0.id == site.id }) else { return }
        sites[index] = site
        try save()
    }

    /// Asks for this user name and password on a website. Only the password's hash is kept.
    func setLogin(siteID: UUID, user: String, password: String) async throws {
        let user = user.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
            throw MacServError("A user name can use letters, numbers, dots, dashes and underscores.")
        }
        guard password.count >= 4 else { throw MacServError("Use a password of at least 4 characters.") }
        // The password goes over standard input, not the command line, where other programs could see it.
        let result = try await ProcessRunner.run(Self.caddyPath, ["hash-password"], environment: Self.environment, input: Data((password + "\n" + password + "\n").utf8), timeout: .seconds(20))
        let hash = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = SiteLogin(user: user, hash: hash)
        guard result.exitCode == 0, login.isValid else { throw MacServError("Couldn't make a password hash: \(result.stderr)") }
        logins[siteID] = login
        try save()
    }

    func removeLogin(siteID: UUID) throws {
        logins[siteID] = nil
        try save()
    }

    private func nextFreePort() -> Int {
        var port = 8080
        while sites.contains(where: { $0.port == port }) || ProxyPresets.isListening(port) { port += 1 }
        return port
    }

    private func save() throws {
        try SettingsFile.save(sites, name: Self.settingsName)
        try SettingsFile.save(bookmarks, name: Self.bookmarksName)
        try SettingsFile.save(logins, name: Self.loginsName)
        try SettingsFile.save(options, name: Self.optionsName)
    }

    /// True if the web server inside the app has PHP (FrankenPHP rather than plain Caddy).
    static var supportsPHP: Bool {
        let marker = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/engine.txt")
        return (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "frankenphp"
    }

    /// What a website's `phpVersion` is when it runs PHP: there's only the one built into the web server.
    static let builtInPHP = "built-in"

    // MARK: ServiceModule

    var formulae: [String] { [] }

    static var caddyPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/caddy").path }
    static var directory: URL { SettingsFile.directory }
    /// Where Caddy keeps its state, including the certificate authority that signs HTTPS websites.
    static var environment: [String: String] {
        ["XDG_DATA_HOME": directory.appendingPathComponent("data").path,
         "XDG_CONFIG_HOME": directory.appendingPathComponent("config").path]
    }
    /// Caddy's own certificate authority: made the first time an HTTPS website runs.
    static var rootCertificate: URL {
        directory.appendingPathComponent("data/caddy/pki/authorities/local/root.crt")
    }
    /// This Mac's Bonjour name, like "studio.local", for the HTTPS certificate of a shared website.
    static var localName: String {
        let name = ProcessInfo.processInfo.hostName
        return name.hasSuffix(".local") ? name : ""
    }
    static var caddyfile: String { directory.appendingPathComponent("Caddyfile").path }

    func daemons(in context: ServiceContext) throws -> [DaemonSpec] {
        [DaemonSpec(label: Self.label,
                    programArguments: [Self.caddyPath, "run", "--config", Self.caddyfile, "--adapter", "caddyfile"],
                    workingDirectory: Self.directory.path,
                    environment: Self.environment)]
    }

    var addresses: [URL] {
        sites.filter(\.isEnabled).compactMap { URL(string: "\($0.https ? "https" : "http")://localhost:\($0.port)/") }
    }

    /// Before Web starts, a port that another program already holds would stop it: say which website's it is.
    func conflicts(in context: ServiceContext, isRunning: Bool) async -> [ServiceConflict] {
        guard !isRunning else { return [] }
        return sites.filter(\.isEnabled).compactMap { site in
            guard ProxyPresets.isListening(site.port) else { return nil }
            return ServiceConflict(id: "port-\(site.port)",
                                   message: "Port \(site.port) (\(site.displayName)) is already in use by another program. Quit it, or give the website another port.")
        }
    }

    func logFiles(in context: ServiceContext) -> [String] {
        [UserServiceHost.logPath(for: Self.label)]
            + sites.filter { $0.isEnabled && (options[$0.id]?.accessLog ?? false) }.map(Self.accessLogPath)
    }

    @discardableResult
    func applyConfiguration(in context: ServiceContext) async throws -> Bool {
        guard CaddyfileRenderer.duplicatePort(in: sites) == nil else { throw MacServError("Two websites use the same port. Give each its own.") }
        for site in sites where site.isEnabled && !site.isProxy && !isInternal(site) { _ = try openFolder(of: site) }
        let text = CaddyfileRenderer.render(sites: sites, temporaryDirectory: NSTemporaryDirectory(), localName: Self.localName, logins: logins,
                                             options: options, accessLogPath: Self.accessLogPath)
        let existing = FileManager.default.contents(atPath: Self.caddyfile)
        guard existing != Data(text.utf8) else { return false }
        try await context.host.writeFile(Self.caddyfile, contents: Data(text.utf8), mode: 0o644)
        let check = try await ProcessRunner.run(Self.caddyPath, ["validate", "--config", Self.caddyfile, "--adapter", "caddyfile"], environment: Self.environment, timeout: .seconds(20))
        guard check.exitCode == 0 else {
            if let existing { try await context.host.writeFile(Self.caddyfile, contents: existing, mode: 0o644) }
            throw MacServError("Caddy rejected the configuration: \(check.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return true
    }

    func makeSettingsView(controller: ServiceController) -> AnyView {
        AnyView(MiniSitesView(module: self, controller: controller))
    }
}

/// Fills the address field from the framework menu.
@MainActor
final class PresetChooser: NSObject {
    let field: NSTextField
    init(field: NSTextField) { self.field = field }

    @objc func choose(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        guard ProxyPresets.all.indices.contains(index) else { return }
        field.stringValue = "\(ProxyPresets.all[index].port)"
    }
}

struct MiniSitesView: View {
    let module: CaddyModule
    let controller: ServiceController
    @State private var error: String?
    @State private var editingExtras: WebSite?

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onAppear {
                    // Arriving from the Websites page for one site: bring it into view.
                    if let site = ServiceNavigation.site {
                        ServiceNavigation.site = nil
                        DispatchQueue.main.async { withAnimation { proxy.scrollTo(site, anchor: .top) } }
                    }
                }
        }
    }

    private var form: some View {
        Form {
            Section {
                if module.sites.allSatisfy(module.isInternal) {
                    Text("No websites yet. Add a folder with an index.html in it.").foregroundStyle(.secondary)
                }
                ForEach(module.sites.filter { !module.isInternal($0) }) { site in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(site.isProxy ? "Forwards to \(site.proxyTarget)" : URL(fileURLWithPath: site.documentRoot).lastPathComponent).font(.headline)
                            Spacer()
                            if let url = URL(string: "\(site.https ? "https" : "http")://\(CaddyfileRenderer.isHostName(site.domainName) ? site.domainName : "localhost"):\(site.port)/"), controller.isRunning, site.isEnabled {
                                Link("Open", destination: url)
                            }
                            Button("Remove", role: .destructive) { change { try module.removeSite(site.id) } }
                        }
                        Text(site.isProxy ? "Another program on this Mac answers these requests." : site.documentRoot)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 20) {
                            Toggle("On", isOn: binding(site, \.isEnabled)).toggleStyle(.switch)
                            // Written out, so a port reads 8080 and not 8,080.
                            Stepper(value: binding(site, \.port), in: 1024...65535) { Text("Port \(String(site.port))").monospacedDigit() }
                            TextField("Host name", text: binding(site, \.domainName), prompt: Text("any, or myapp.localhost"))
                                .frame(maxWidth: 240)
                                .help("Answer only to this name. Names ending in .localhost work on this Mac with nothing else set up.")
                            Spacer(minLength: 0)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)], alignment: .leading, spacing: 8) {
                            if !site.isProxy {
                                Toggle("Show folder listing", isOn: binding(site, \.folderListing))
                                    .disabled(!site.phpVersion.isEmpty)
                                    .help(site.phpVersion.isEmpty ? "" : "A website that runs PHP can't show a folder listing")
                            }
                            if CaddyModule.supportsPHP && !site.isProxy {
                                Toggle("Run PHP", isOn: Binding(
                                    get: { !(module.sites.first { $0.id == site.id } ?? site).phpVersion.isEmpty },
                                    set: { on in
                                        var updated = module.sites.first { $0.id == site.id } ?? site
                                        updated.phpVersion = on ? CaddyModule.builtInPHP : ""
                                        change { try module.update(updated) }
                                    }))
                            }
                            Toggle("Share on the local network", isOn: Binding(
                                get: { (module.sites.first { $0.id == site.id } ?? site).address.isEmpty },
                                set: { shared in
                                    var updated = module.sites.first { $0.id == site.id } ?? site
                                    updated.address = shared ? "" : CaddyModule.thisMacOnly
                                    change { try module.update(updated) }
                                }))
                            Toggle("Use HTTPS", isOn: binding(site, \.https))
                                .help("Serves the website with a certificate from this app's own authority. Export it and trust it to remove the browser warning.")
                            Toggle("Ask for a password", isOn: Binding(
                                get: { module.logins[site.id] != nil },
                                set: { on in
                                    if on { askForPassword(site) } else { change { try module.removeLogin(siteID: site.id) } }
                                }))
                                .help("Visitors must sign in. Without HTTPS the password crosses your network unprotected.")
                        }
                        .toggleStyle(.checkbox)
                        HStack {
                            if let login = module.logins[site.id] {
                                Button("Password for \(login.user)…") { askForPassword(site) }
                            }
                            if !site.isProxy {
                                Button("Back Up…") { backUp(site) }
                                    .help("Saves a zip of the website's folder where you choose")
                            }
                            Button("Site Options…") { editingExtras = module.sites.first { $0.id == site.id } ?? site }
                                .help("A page for missing files, redirects, compression, CORS, caching and an access log")
                        }
                    }
                    .padding(.vertical, 6)
                    .id(site.id)
                }
                HStack {
                    Button("Add Website…") { add() }
                    Button("Forward to an App…") { addProxy() }
                        .help("A website that passes requests to another program, such as a development server")
                }
                if module.sites.contains(where: { $0.https && !module.isInternal($0) }) {
                    Button("Export HTTPS Certificate…") { exportCertificate() }
                        .help("The certificate to trust (double-click it, then set it to Always Trust in Keychain Access) so browsers accept HTTPS websites.")
                }
            } header: {
                Text("Websites")
            } footer: {
                Text("Each website is a folder, served on its own port on this Mac (and the local network).").foregroundStyle(.secondary)
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editingExtras) { site in
            SiteExtrasView(site: site, options: module.options[site.id] ?? SiteOptions()) { updated, options in
                change {
                    try module.update(updated)
                    try module.setOptions(options, for: updated.id)
                }
            }
        }
    }

    private func binding<Value>(_ site: WebSite, _ keyPath: WritableKeyPath<WebSite, Value>) -> Binding<Value> {
        Binding(get: { module.sites.first { $0.id == site.id }?[keyPath: keyPath] ?? site[keyPath: keyPath] },
                set: { value in
                    var updated = module.sites.first { $0.id == site.id } ?? site
                    updated[keyPath: keyPath] = value
                    change { try module.update(updated) }
                })
    }

    private func exportCertificate() {
        guard FileManager.default.fileExists(atPath: CaddyModule.rootCertificate.path) else {
            error = "The certificate is made when a website with HTTPS first runs. Turn Web on, then try again."
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacServ Mini Root Certificate.crt"
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: CaddyModule.rootCertificate, to: url)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func askForPassword(_ site: WebSite) {
        let alert = NSAlert()
        alert.messageText = "Password for This Website"
        alert.informativeText = "Visitors will be asked for this user name and password. The password itself isn't kept, only a scrambled form of it."
        let user = NSTextField(frame: NSRect(x: 0, y: 28, width: 260, height: 24))
        user.placeholderString = "User name"
        user.stringValue = module.logins[site.id]?.user ?? ""
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        password.placeholderString = "Password"
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        stack.addSubview(user); stack.addSubview(password)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Set Password")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { error = nil; return }
        Task {
            do {
                try await module.setLogin(siteID: site.id, user: user.stringValue, password: password.stringValue)
                error = nil
                if await !controller.applySettings() { error = controller.lastError }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func backUp(_ site: WebSite) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Backup Here"
        panel.message = "Choose where to save a zip of this website's folder."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                let made = try await module.backUp(site, into: destination)
                error = nil
                NSWorkspace.shared.activateFileViewerSelecting([made])
            } catch { self.error = error.localizedDescription }
        }
    }

    private func addProxy() {
        let alert = NSAlert()
        alert.messageText = "Forward to an App"
        alert.informativeText = "Requests to this website are passed to an app that is already running, such as a Node, Python or Ruby server. Enter its port (3000) or address (http://localhost:3000)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "3000"
        // Common development servers, marked when one is already running on its port.
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 32, width: 320, height: 26), pullsDown: false)
        menu.addItem(withTitle: "Choose a framework…")
        for preset in ProxyPresets.all { menu.addItem(withTitle: ProxyPresets.title(preset, running: ProxyPresets.isListening(preset.port))) }
        let chooser = PresetChooser(field: field)
        menu.target = chooser
        menu.action = #selector(PresetChooser.choose(_:))
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        stack.addSubview(menu); stack.addSubview(field)
        alert.accessoryView = stack
        withExtendedLifetime(chooser) {}
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let answer = alert.runModal()
        withExtendedLifetime(chooser) {}
        guard answer == .alertFirstButtonReturn else { return }
        change { try module.addProxy(target: field.stringValue) }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Serve This Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        change { try module.addSite(folder: url) }
    }

    private func change(_ edit: () throws -> Void) {
        do { try edit(); error = nil } catch { self.error = error.localizedDescription; return }
        Task { if await !controller.applySettings() { error = controller.lastError } }
    }
}
#endif
