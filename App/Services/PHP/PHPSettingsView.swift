#if SYSTEM_SERVICES
import SwiftUI

/// Settings for the PHP service: which PHP versions run, their php.ini settings, and extensions.
struct PHPSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case versions = "Versions"
        case settings = "Settings"
        case extensions = "Extensions"
        var id: Self { self }
    }

    let module: PHPModule
    let controller: ServiceController

    @State private var draft = PHPSettings()
    @State private var pane: Pane = .versions
    @State private var selectedVersion = "php"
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
            case .versions:
                PHPVersionsPane(draft: $draft, module: module, controller: controller, error: $error)
            case .settings:
                versionPicker
                if let index = draft.versions.firstIndex(where: { $0.formula == selectedVersion }) {
                    PHPIniPane(version: $draft.versions[index])
                }
            case .extensions:
                versionPicker
                if let index = draft.versions.firstIndex(where: { $0.formula == selectedVersion }) {
                    PHPExtensionsPane(version: $draft.versions[index], module: module, context: controller.context, error: $error)
                }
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
            selectedVersion = draft.versions.first?.formula ?? "php"
        }
        .onChange(of: draft) {
            savedMessage = nil
            if !draft.versions.contains(where: { $0.formula == selectedVersion }) {
                selectedVersion = draft.versions.first?.formula ?? "php"
            }
        }
    }

    @ViewBuilder private var versionPicker: some View {
        if draft.versions.count > 1 {
            Picker("Version", selection: $selectedVersion) {
                ForEach(draft.versions) { Text(module.title(for: $0.formula, in: controller.context)).tag($0.formula) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.bottom, 6)
        }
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
            savedMessage = wasRunning ? "Saved. PHP has reloaded its configuration." : "Saved. Start PHP to use it."
        } else {
            try? module.update(previous)
            error = controller.lastError ?? "The settings couldn't be applied."
        }
    }
}

// MARK: - Versions

private struct PHPVersionsPane: View {
    @Binding var draft: PHPSettings
    let module: PHPModule
    let controller: ServiceController
    @Binding var error: String?
    @State private var installing: String?

    private var context: ServiceContext { controller.context }
    private var homebrew: Homebrew { context.homebrew }

    private var addable: [String] {
        module.availableFormulae(in: context).filter { formula in !draft.versions.contains { $0.formula == formula } }
    }

    var body: some View {
        Form {
            Section {
                ForEach(draft.versions) { version in
                    row(version)
                }
            } header: {
                Text("PHP versions")
            } footer: {
                Text("Each version runs as its own PHP-FPM service. Websites choose a version in Web › Settings › Sites › General. Versions you add start when you click Save (if PHP is running).")
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Menu("Add Version") {
                        ForEach(addable, id: \.self) { formula in
                            Button(menuTitle(formula)) { Task { await add(formula) } }
                        }
                    }
                    .fixedSize()
                    .disabled(addable.isEmpty || installing != nil || homebrew.isBusy)
                    if let installing {
                        ProgressView().controlSize(.small)
                        Text("Installing \(module.title(for: installing, in: context))… (progress is in Activity)")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("These are the versions Homebrew offers. Homebrew drops each version a while after PHP stops supporting it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            // Fills in installed versions and the list of versions Homebrew offers.
            await homebrew.refresh(["php"])
            await homebrew.refresh(module.availableFormulae(in: context))
        }
    }

    private func row(_ version: PHPVersionSettings) -> some View {
        let info = homebrew.formulae[version.formula]
        let state = controller.daemonStatuses[PHPModule.label(for: version.formula)]?.state
        let sites = module.websitesUsing(version.formula)
        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(state == .running ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 9, height: 9)
                .padding(.top, 5)
                .help(state == .running ? "Running" : "Not running")
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(module.title(for: version.formula, in: context)).font(.headline)
                    if let installed = info?.installedVersion {
                        Text(installed).foregroundStyle(.secondary)
                    } else {
                        Text("Not installed").foregroundStyle(.orange)
                    }
                }
                Text(sites.isEmpty ? "Not used by any website" : "Used by " + sites.joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let warning = supportWarning(info) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Button("Remove", role: .destructive) {
                draft.versions.removeAll { $0.formula == version.formula }
            }
            .disabled(draft.versions.count == 1)
            .help(draft.versions.count == 1
                  ? "Keep at least one PHP version"
                  : (sites.isEmpty ? "Stop and remove this version's PHP-FPM service" : "Websites using it will need another version"))
        }
    }

    private func menuTitle(_ formula: String) -> String {
        let info = homebrew.formulae[formula]
        var title = module.title(for: formula, in: context)
        if info?.isInstalled == true { title += " — installed" }
        if info?.isDeprecated == true { title += " — no longer supported" }
        return title
    }

    private func supportWarning(_ info: HomebrewFormula?) -> String? {
        guard let info, info.isDeprecated else { return nil }
        let when = info.disableDate.map { " Homebrew stops offering it on \($0)." } ?? ""
        return "This version no longer gets security fixes.\(when) Move its websites to a newer version."
    }

    private func add(_ formula: String) async {
        error = nil
        if homebrew.formulae[formula]?.isInstalled != true {
            installing = formula
            defer { installing = nil }
            do {
                try await homebrew.install([formula])
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        draft.versions.append(PHPVersionSettings(formula: formula))
    }
}

// MARK: - php.ini settings

private struct PHPIniPane: View {
    @Binding var version: PHPVersionSettings

    var body: some View {
        Form {
            Section {
                number("Memory limit", value: $version.memoryLimitMB, unit: "MB")
                number("Largest upload", value: $version.uploadMaxMB, unit: "MB")
                number("Time limit per request", value: $version.maxExecutionSeconds, unit: "seconds")
            } header: {
                Text("Limits")
            } footer: {
                Text("Scripts can raise the memory and time limits themselves. A time limit of 0 means no limit.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show errors in web pages", isOn: $version.displayErrors)
                Picker("Time zone", selection: $version.timezone) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
                }
                Toggle("OPcache (keeps compiled scripts in memory)", isOn: $version.opcache)
            } footer: {
                Text("Errors are always written to this version's log (in the Logs tab). Showing them in pages helps while developing, but can reveal details to visitors.")
                    .foregroundStyle(.secondary)
            }

            Section {
                number("Simultaneous requests", value: $version.maxWorkers, unit: "")
            } header: {
                Text("PHP-FPM")
            } footer: {
                Text("How many PHP requests can run at once. Workers start when needed and stop after 30 seconds without work.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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

// MARK: - Extensions

private struct PHPExtensionsPane: View {
    @Binding var version: PHPVersionSettings
    let module: PHPModule
    let context: ServiceContext
    @Binding var error: String?
    @State private var installed: Set<String> = []

    var body: some View {
        Form {
            Section {
                ForEach(PECLExtension.all) { ext in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ext.name).font(.system(.body, design: .monospaced))
                            Text(ext.summary).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if installed.contains(ext.name) {
                            Toggle("Load", isOn: binding(for: ext.name)).labelsHidden()
                        } else if module.buildingExtension == ext.name {
                            ProgressView().controlSize(.small)
                            Text("Building…").foregroundStyle(.secondary)
                        } else {
                            Button("Build…") { Task { await build(ext.name) } }
                                .disabled(module.buildingExtension != nil)
                                .help("Download and compile \(ext.name) with PECL. Progress is shown in Activity.")
                        }
                    }
                }
            } header: {
                Text("Extra extensions")
            } footer: {
                Text("PECL builds these from source, which needs Xcode's command line tools and can take a few minutes. Switch an extension on, then click Save to load it.")
                    .foregroundStyle(.secondary)
            }

            Section("Built in") {
                if let names = module.builtInExtensions[version.formula] {
                    Text(names.joined(separator: "  ·  "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: version.formula) {
            await module.loadBuiltInExtensions(for: version.formula, in: context)
            await refreshInstalled()
        }
    }

    private func binding(for name: String) -> Binding<Bool> {
        Binding(
            get: { version.extensions.contains(name) },
            set: { isOn in
                if isOn { if !version.extensions.contains(name) { version.extensions.append(name) } }
                else { version.extensions.removeAll { $0 == name } }
            }
        )
    }

    private func refreshInstalled() async {
        var found = Set<String>()
        for ext in PECLExtension.all where await module.isExtensionInstalled(ext.name, for: version.formula, in: context) {
            found.insert(ext.name)
        }
        installed = found
    }

    private func build(_ name: String) async {
        error = nil
        do {
            try await module.installExtension(name, for: version.formula, in: context)
            await refreshInstalled()
            if !version.extensions.contains(name) { version.extensions.append(name) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif
