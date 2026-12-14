#if SYSTEM_SERVICES
import AppKit
import SwiftUI

/// Quick Set-up: the wizards, each a few questions and then the steps it'll take.
struct WizardsView: View {
    @Environment(AppModel.self) private var model
    @State private var open: Wizard?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Quick Set-up").font(.title2.bold())
                Text("Each sets up a common job in a few questions. You see every step before anything changes, and everything it makes can be changed afterwards in its own pane.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.isSetUp {
                    Label("Finish setting MacServ up first (Homebrew and the helper): Overview › Set Up.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                    ForEach(Wizard.allCases.filter(isAvailable)) { wizard in
                        Button { open = wizard } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: wizard.symbol).font(.title2).frame(width: 32)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(wizard.title).font(.headline)
                                    Text(wizard.summary).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.isSetUp)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Quick Set-up")
        .sheet(item: $open) { wizard in WizardSheet(wizard: wizard) }
    }

    /// This edition has the apps and parts it uses.
    private func isAvailable(_ wizard: Wizard) -> Bool {
        switch wizard {
        case .teamDocs: !WizardSheet.docsApps.isEmpty
        case .fileServer: true
        default: wizard.appIDs(Wizard.Answers()).allSatisfy { AppDefinition.named($0) != nil }
        }
    }
}

struct WizardSheet: View {
    let wizard: Wizard
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var answers = Wizard.Answers()
    @State private var plan: [Wizard.Step]?
    @State private var error: String?
    @State private var runner = WizardRunner()

    static var docsApps: [(id: String, name: String)] {
        [("docmost", "Docmost"), ("mediawiki", "MediaWiki")].filter { AppDefinition.named($0.id) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(wizard.title, systemImage: wizard.symbol).font(.title2.bold())
            Text(wizard.summary).foregroundStyle(.secondary)
            if let plan {
                review(plan)
            } else {
                Form { questions }.formStyle(.grouped)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if runner.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 460)
        .onAppear(perform: prefill)
        .interactiveDismissDisabled(runner.isWorking)
    }

    @ViewBuilder private var buttons: some View {
        if runner.finished {
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        } else if let plan {
            Button("Back") { self.plan = nil; error = nil }.disabled(runner.isWorking)
            Button(runner.lastError == nil ? "Set Up" : "Try Again") {
                error = nil
                Task { await runner.run(wizard, steps: plan, model: model) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(runner.isWorking)
        } else {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Next") {
                do { plan = try wizard.plan(answers); error = nil } catch { self.error = error.localizedDescription }
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Questions

    @ViewBuilder private var questions: some View {
        let asks = wizard.asks
        if asks.contains(.docsApp) {
            Picker("App", selection: $answers.docsApp) {
                ForEach(Self.docsApps, id: \.id) { Text($0.name).tag($0.id) }
            }
        }
        if asks.contains(.domain) {
            Section {
                TextField("Address", text: $answers.domain, prompt: Text("www.example.com"))
                if asks.contains(.https) {
                    Toggle("HTTPS, with a free certificate from Let's Encrypt", isOn: $answers.https)
                }
            } footer: {
                Text("Its name in DNS must point at this server, and for HTTPS, port 80 must reach this Mac (forward it on your router).")
            }
        }
        if asks.contains(.title) {
            TextField("Website title", text: $answers.title)
        }
        if asks.contains(.email) || asks.contains(.admin) {
            TextField("Your email address", text: $answers.email, prompt: Text("you@example.com"))
        }
        if asks.contains(.admin) {
            Section("Administrator") {
                if wizard == .website || wizard == .teamDocs && answers.docsApp == "mediawiki" {
                    TextField("User name", text: $answers.adminUser)
                }
                SecureField("Password (10 characters or more)", text: $answers.adminPassword)
            }
        }
        if asks.contains(.dashboard) {
            Section {
                Toggle("Also turn on the status dashboard", isOn: $answers.dashboard)
                if answers.dashboard {
                    TextField("Dashboard address", text: $answers.dashboardDomain)
                }
            } footer: {
                Text("The dashboard shows this server's health to the local network only.")
            }
        }
        if asks.contains(.share) {
            Section("Shared folder") {
                TextField("Name", text: $answers.shareName)
                folderRow("Folder", path: $answers.sharePath)
            }
        }
        if asks.contains(.people) {
            Section {
                ForEach($answers.people) { $person in
                    HStack {
                        TextField("Full name", text: $person.fullName)
                        TextField("Short name", text: $person.shortName).frame(width: 110)
                        SecureField("Password", text: $person.password).frame(width: 120)
                        Button(role: .destructive) { answers.people.removeAll { $0.id == person.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Person") { answers.people.append(Wizard.Person()) }
            } header: {
                Text("People")
            } footer: {
                Text("Each gets an account for file sharing only: they can't log in to this Mac.")
            }
        }
        if asks.contains(.timeMachine) {
            Section {
                Toggle("Time Machine backups for their Macs", isOn: $answers.timeMachine)
                if answers.timeMachine { folderRow("Backups folder", path: $answers.timeMachinePath) }
            } footer: {
                Text("Best on a separate disk. Each Mac chooses it in System Settings › General › Time Machine.")
            }
        }
        if asks.contains(.backup) {
            Section {
                ForEach(answers.backupSources, id: \.self) { source in
                    HStack {
                        Text(source).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(role: .destructive) { answers.backupSources.removeAll { $0 == source } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") { if let path = choose() { answers.backupSources.append(path) } }
            } header: {
                Text("What to back up")
            } footer: {
                Text("MariaDB's and PostgreSQL's own nightly backups are included when they're set up, so databases are copied too.")
            }
            Section {
                folderRow("To", path: $answers.backupDestination)
                Picker("Every night at", selection: $answers.backupHour) {
                    ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                }
            }
        }
    }

    private func folderRow(_ label: String, path: Binding<String>) -> some View {
        HStack {
            TextField(label, text: path)
            Button("Choose…") { if let chosen = choose() { path.wrappedValue = chosen } }
        }
    }

    private func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    // MARK: - Review and progress

    private func review(_ plan: [Wizard.Step]) -> some View {
        List {
            ForEach(Array(plan.enumerated()), id: \.offset) { index, step in
                let item = runner.items.first { $0.id == index }
                HStack(alignment: .firstTextBaseline) {
                    icon(item?.state ?? .waiting)
                    VStack(alignment: .leading) {
                        Text(step.title)
                        if let note = item?.note { Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
            }
        }
        .frame(minHeight: 220)
        .overlay(alignment: .bottom) {
            if runner.finished {
                Text("Done. Each part is in its own pane, and next steps for apps are in Apps.")
                    .font(.callout).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(8)
            }
        }
    }

    @ViewBuilder private func icon(_ state: WizardRunner.State) -> some View {
        switch state {
        case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
        case .working: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped: Image(systemName: "arrow.uturn.right.circle").foregroundStyle(.secondary)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func prefill() {
        #if DASHBOARD
        answers.dashboardDomain = DashboardStore.suggestedDomain()
        #endif
        answers.email = model.certificates.certificates.first(where: { !$0.email.isEmpty })?.email ?? ""
        answers.docsApp = Self.docsApps.first?.id ?? "docmost"
        if wizard == .backups { answers.backupSources = Wizard.suggestedBackupSources() }
    }
}
#endif
