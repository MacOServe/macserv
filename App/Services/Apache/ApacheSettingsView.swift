#if SYSTEM_SERVICES
import SwiftUI

/// Server Admin-style settings for the web service: General and Modules panes, with Save and Revert.
struct ApacheSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case sites = "Sites"
        case users = "Users"
        case caching = "Caching"
        case modules = "Modules"
        var id: Self { self }
    }

    let module: ApacheModule
    let controller: ServiceController
    @Environment(AppModel.self) private var model

    @State private var draft = ApacheSettings()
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
            .frame(maxWidth: 480)
            .padding(.vertical, 10)

            switch pane {
            case .general: ApacheGeneralPane(draft: $draft)
            case .sites: ApacheSitesPane(draft: $draft, phpChoices: module.phpChoices(in: controller.context),
                                         requestedEdit: Bindable(module).requestedSiteEdit)
            case .users:
                ApacheUsersPane(draft: $draft) { password, user in
                    try await module.hashPassword(password, for: user, in: controller.context)
                }
            case .caching: ApacheCachingPane(draft: $draft, module: module, controller: controller)
            case .modules: ApacheModulesPane(draft: $draft, available: module.availableModules(in: controller.context))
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
                Button("Revert") {
                    draft = module.settings
                    error = nil
                }
                .disabled(!hasChanges || isSaving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasChanges || isSaving)
            }
            .padding(12)
        }
        .onAppear {
            draft = module.settings
            if module.requestedSiteEdit != nil { pane = .sites }
        }
        .onChange(of: module.requestedSiteEdit) { if module.requestedSiteEdit != nil { pane = .sites } }
        .onChange(of: draft) { savedMessage = nil }
    }

    private func save() async {
        error = nil
        savedMessage = nil
        do {
            try draft.validate()
        } catch {
            self.error = error.localizedDescription
            return
        }
        isSaving = true
        defer { isSaving = false }

        let previous = module.settings
        let wasRunning = controller.isRunning
        do {
            try module.update(draft)
        } catch {
            self.error = "Couldn't save settings: \(error.localizedDescription)"
            return
        }
        if await controller.applySettings() {
            // Websites' own PHP pools live in PHP's configuration. Apache's step has just made their
            // accounts, which php-fpm's check needs to exist.
            if previous.sitePools != draft.sitePools, let php = model.controller(id: "php"), php.isPackageInstalled {
                if await !php.applySettings() {
                    error = "Saved, but PHP couldn't update: \(php.lastError ?? "see Activity")"
                    return
                }
            }
            draft = module.settings   // picks up anything Save recorded (such as prepared folders)
            savedMessage = wasRunning ? "Saved. Apache has reloaded its configuration." : "Saved."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }
}

// MARK: - General

private struct ApacheGeneralPane: View {
    @Binding var draft: ApacheSettings

    var body: some View {
        Form {
            Section {
                ForEach($draft.listen) { $entry in
                    HStack {
                        TextField("Address", text: $entry.address, prompt: Text("All addresses"))
                        TextField("Port", value: $entry.port, format: .number.grouping(.never))
                            .frame(width: 90)
                        Button {
                            draft.listen.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(draft.listen.count == 1)
                        .help("Remove")
                    }
                }
                Button("Add Port") {
                    let next = (draft.listen.map(\.port).max() ?? 79) == 80 ? 8080 : (draft.listen.map(\.port).max() ?? 80) + 1
                    draft.listen.append(.init(port: next))
                }
            } header: {
                Text("Listen")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Leave the address empty to accept connections on every network address of this Mac. Port 80 is the standard web port.")
                        .foregroundStyle(.secondary)
                    let rootListens = ApacheConfigRenderer.rootListens(draft)
                    if !rootListens.isEmpty {
                        Label("Apache will run as root: macOS only lets root listen on one address on a port below 1024 (\(rootListens.joined(separator: ", "))). Listen on every address to run it as the _www account.",
                              systemImage: "exclamationmark.shield")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                TextField("Administrator email", text: $draft.serverAdmin, prompt: Text("webmaster@example.com"))
            } header: {
                Text("Server")
            } footer: {
                Text("The server's name, and the default website's folder and options, are in Sites › Default.")
                    .foregroundStyle(.secondary)
            }

            Section("Connections") {
                numberField("Maximum simultaneous connections", value: $draft.maxSimultaneousConnections, unit: "")
                numberField("Connection timeout", value: $draft.connectionTimeout, unit: "seconds")
                Toggle("Allow persistent connections", isOn: $draft.persistentConnections)
                numberField("Maximum requests per persistent connection", value: $draft.maxPersistentRequests, unit: "")
                    .disabled(!draft.persistentConnections)
                numberField("Persistent connection timeout", value: $draft.persistentConnectionTimeout, unit: "seconds")
                    .disabled(!draft.persistentConnections)
            }

            Section {
                Picker("Processing model", selection: $draft.processingModel) {
                    ForEach(ApacheSettings.ProcessingModel.allCases) { Text($0.title).tag($0) }
                }
                Text(draft.processingModel.summary).foregroundStyle(.secondary)
                Picker("Log detail", selection: $draft.logLevel) {
                    ForEach(ApacheSettings.LogLevel.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Hide Apache version from visitors", isOn: $draft.hideServerVersion)
            } header: {
                Text("Advanced")
            }
        }
        .formStyle(.grouped)
    }

    private func numberField(_ title: String, value: Binding<Int>, unit: String) -> some View {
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

// MARK: - Modules

private struct ApacheModulesPane: View {
    @Binding var draft: ApacheSettings
    let available: [String]
    @State private var search = ""
    @State private var showOnlyEnabled = false

    private var shown: [String] {
        available.filter { name in
            (!showOnlyEnabled || draft.enabledModules.contains(name))
                && (search.isEmpty
                    || name.localizedCaseInsensitiveContains(search)
                    || ApacheModuleCatalog.summary(for: name).localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search modules", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Toggle("Enabled only", isOn: $showOnlyEnabled)
                Spacer()
                Text("\(draft.effectiveModules.count) enabled").foregroundStyle(.secondary)
                Button("Restore Defaults") { draft.enabledModules = ApacheSettings.defaultModules }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if available.isEmpty {
                ContentUnavailableView("Apache isn't installed", systemImage: "shippingbox",
                                       description: Text("Install Apache to choose its modules."))
            } else {
                let neededBySites = draft.modulesNeededBySites
                List(shown, id: \.self) { name in
                    let required = ApacheSettings.requiredModules.contains(name)
                    let monitoring = !required && ApacheSettings.monitoringModules.contains(name)
                    let caching = !required && !monitoring && draft.caching.requiredModules.contains(name)
                    let needed = !required && !monitoring && !caching && neededBySites.contains(name)
                    Toggle(isOn: needed || monitoring || caching ? .constant(true) : binding(for: name)) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(name).font(.system(.body, design: .monospaced))
                                if required { Text("Required").font(.caption).foregroundStyle(.secondary) }
                                if needed { Text("Used by a website").font(.caption).foregroundStyle(.secondary) }
                                if monitoring { Text("Used by monitoring").font(.caption).foregroundStyle(.secondary) }
                                if caching { Text("Used by caching").font(.caption).foregroundStyle(.secondary) }
                            }
                            let summary = ApacheModuleCatalog.summary(for: name)
                            if !summary.isEmpty {
                                Text(summary).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(required || needed || monitoring || caching)
                }
            }
        }
    }

    private func binding(for name: String) -> Binding<Bool> {
        Binding(
            get: { draft.enabledModules.contains(name) },
            set: { isOn in
                if isOn { draft.enabledModules.insert(name) } else { draft.enabledModules.remove(name) }
            }
        )
    }
}

// MARK: - Caching

private struct ApacheCachingPane: View {
    @Binding var draft: ApacheSettings
    let module: ApacheModule
    let controller: ServiceController
    @State private var clearing = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Compress pages and text files", isOn: $draft.caching.compression)
            } header: {
                Text("Compression")
            } footer: {
                Text("Pages, CSS, JavaScript, JSON and SVG are sent compressed (Brotli where the browser supports it, otherwise gzip), usually a quarter of their size. Images and video are already compressed.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Let browsers keep files", isOn: $draft.caching.browserCaching)
                if draft.caching.browserCaching {
                    Picker("For", selection: $draft.caching.browserLifetime) {
                        ForEach(CachingSettings.Lifetime.allCases) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text("Browser caching")
            } footer: {
                Text("Images, fonts, CSS and JavaScript are kept by visitors' browsers, so pages load faster on the next visit. Web pages themselves aren't, so changes show straight away. If you change a file in place, visitors may see the old one until this time passes; renaming the file (style-2.css) avoids that.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Keep copies of pages on the server", isOn: $draft.caching.serverCache)
                if draft.caching.serverCache {
                    Picker("Keep pages for", selection: $draft.caching.pageLifetime) {
                        ForEach(CachingSettings.PageLifetime.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Size limit") {
                        HStack(spacing: 6) {
                            TextField("Size limit", value: $draft.caching.serverCacheLimitMB, format: .number.grouping(.never))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 80)
                            Text("MB").foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Button("Clear Cache") {
                        Task {
                            clearing = true
                            defer { clearing = false }
                            do {
                                try await module.clearCache(in: controller.context)
                                message = "Cleared."
                            } catch {
                                message = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!module.settings.caching.serverCache || clearing)
                    if clearing { ProgressView().controlSize(.small) }
                    if let message { Text(message).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Server cache")
            } footer: {
                Text("""
                    Apache serves a stored copy instead of running PHP again, which helps busy PHP websites (and, \
                    later, apps behind a proxy). Pages change for visitors only when their copy expires, or when you \
                    clear the cache. To keep it safe: password-protected areas are always checked first, and \
                    visitors with cookies (anyone who might be logged in) always get a fresh page. The limit is \
                    enforced every hour. Turn it off for a single website in its Options pane. Responses show \
                    “X-Cache: HIT” when they came from the cache.
                    """)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
#endif
