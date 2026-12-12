#if SYSTEM_SERVICES
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Backups: this Mac's Time Machine, database backups, and MacServ's own folder backups
/// (copies with rsync, or dated .tar.gz archives) on a schedule.
struct BackupsView: View {
    @Binding var selection: SidebarItem?
    @Environment(AppModel.self) private var model
    @State private var editing: BackupJob?
    @State private var showingLog: ScheduledTask?
    @State private var deleting: BackupJob?

    private var store: BackupsStore { model.backups }

    var body: some View {
        Form {
            if !model.host.isReady {
                Section { HelperBanner(selection: .constant(nil)) }
            }
            if let error = store.lastError ?? model.tasks.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled) }
            }

            Section {
                if store.jobs.isEmpty {
                    Text("No backups yet. A backup copies folders to another disk or a network share on a schedule.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.jobs) { job in row(job) }
                Button("New Backup…") { editing = newJob() }
                    .disabled(!model.host.isReady)
            } header: {
                Text("Folder backups")
            } footer: {
                footer("A copy keeps an up-to-date copy of the folders with rsync, sending only what changed. An archive makes a dated, compressed .tar.gz file each time and keeps the newest few. Backups run as scheduled tasks, so they run with nobody logged in; if the destination disk isn't connected, the run fails and (if you choose) MacServ alerts you.")
            }

            #if SYSTEM_SERVICES
            Section {
                LabeledContent("This Mac's Time Machine") {
                    HStack {
                        if model.builtIn.backupRunning { ProgressView().controlSize(.small); Text("Backing up now") }
                        else { Text(model.builtIn.backupDestinations.isEmpty ? "Not set up" : "To " + model.builtIn.backupDestinations.joined(separator: ", ")) }
                    }
                }
                HStack {
                    Button("Time Machine Shares for Other Macs…") { selection = .builtIn }
                    Spacer()
                    Button("Open Time Machine Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } header: {
                Text("Time Machine")
            } footer: {
                footer("Time Machine backs up the whole Mac, with hourly history. Use it as well as folder backups: a second copy, kept somewhere else, is what saves you when a disk fails.")
            }
            #endif

            if model.controller(id: "mariadb") != nil {
                Section {
                    HStack {
                        Text("MariaDB has its own scheduled database backups (dumps that are safe to take while it's running).")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open MariaDB") { selection = .service("mariadb") }
                    }
                } header: {
                    Text("Databases")
                } footer: {
                    footer("Copying a database's files while it runs can give a broken copy, so back up databases with MariaDB › Settings › Backups, then include that backup folder here.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Backups")
        .task {
            await model.tasks.refresh()
            #if SYSTEM_SERVICES
            await model.builtIn.refresh()
            #endif
        }
        .sheet(item: $editing) { job in BackupEditor(job: job) }
        .sheet(item: $showingLog) { task in BackupLogSheet(task: task) }
        .confirmationDialog("Delete the backup \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { job in
            Button("Delete", role: .destructive) { Task { await store.delete(job) } }
        } message: { _ in
            Text("It won't run again. Copies and archives it already made are kept.")
        }
    }

    private func row(_ job: BackupJob) -> some View {
        let task = store.task(for: job)
        let busy = model.tasks.busy.contains(job.id)
        let lastRun = model.tasks.lastRuns[job.id]
        let running = model.tasks.statuses[job.id]?.state == .running
        let enabled = task?.isEnabled ?? false
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: lastRun.map { $0.exitCode == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill" } ?? "clock")
                .foregroundStyle(lastRun.map { $0.exitCode == 0 ? Color.green : Color.red } ?? .secondary)
                .accessibilityLabel(lastRun.map { $0.exitCode == 0 ? "Last backup succeeded" : "Last backup failed" } ?? "Not run yet")
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name).font(.headline)
                Text("\(job.kind == .copy ? "Copy" : "Archive") of \(job.sources.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) to \(job.destination)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                Text(task.map(\.scheduleDescription) ?? "Not installed: edit and save it")
                    .font(.callout).foregroundStyle(.secondary)
                Text(running ? "Backing up now…"
                     : lastRun.map { "Last run \($0.finished): " + ($0.exitCode == 0 ? "succeeded" : "failed (see the log)") } ?? "Hasn't run yet")
                    .font(.callout)
                    .foregroundStyle(lastRun.map { $0.exitCode == 0 ? Color.secondary : Color.red } ?? .secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Back Up Now") { Task { await store.runNow(job) } }
                .disabled(!enabled || busy || !model.host.isReady)
            Button("Log…") { showingLog = task }.disabled(task == nil)
            Button("Edit…") {
                var current = job
                if let task { current.isEnabled = task.isEnabled }
                editing = current
            }
            Toggle("On", isOn: Binding(get: { enabled }, set: { on in Task { await store.setEnabled(job, on) } }))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(busy || !model.host.isReady)
            Button(role: .destructive) { deleting = job } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete")
        }
        .padding(.vertical, 2)
    }

    private func newJob() -> BackupJob {
        var job = BackupJob()
        job.name = "Nightly backup"
        return job
    }

    private func footer(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Editor

private struct BackupEditor: View {
    @State var job: BackupJob
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var frequency = Frequency.daily
    @State private var hours = 6
    @State private var time = Calendar.current.date(bySettingHour: 2, minute: 30, second: 0, of: Date()) ?? Date()
    @State private var weekday = 0
    @State private var excludesText = ""
    @State private var choosing: Choosing?
    @State private var error: String?
    @State private var isSaving = false

    enum Frequency: String, CaseIterable, Identifiable {
        case hours = "Every few hours", daily = "Daily", weekly = "Weekly"
        var id: Self { self }
    }

    enum Choosing { case source, destination }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Backup").font(.headline)
            Form {
                TextField("Name", text: $job.name)
                Picker("Kind", selection: $job.kind) {
                    ForEach(BackupJob.Kind.allCases) { Text($0.title).tag($0) }
                }
                Section("Back up these folders") {
                    if job.sources.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                    ForEach(job.sources, id: \.self) { path in
                        HStack {
                            Text(path).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(role: .destructive) { job.sources.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(path)")
                        }
                    }
                    Button("Add Folder…") { choosing = .source }
                }
                Section {
                    HStack {
                        Text(job.destination.isEmpty ? "Not chosen" : job.destination)
                            .foregroundStyle(job.destination.isEmpty ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { choosing = .destination }
                    }
                    if job.kind == .copy {
                        Toggle("Delete files from the copy when they're deleted here", isOn: $job.mirrorDeletions)
                    } else {
                        Stepper("Keep the newest \(job.keep) archive\(job.keep == 1 ? "" : "s")", value: $job.keep, in: 1...1000)
                    }
                } header: {
                    Text("To")
                } footer: {
                    Text(job.kind == .copy
                         ? "Each folder is copied into the destination by name (for example Projects becomes \(job.destination.isEmpty ? "…" : job.destination)/Projects). Deleting from the copy too makes an exact mirror, but then a mistake here is copied over at the next run."
                         : "Each run makes one file named after the backup and the date, holding all the folders; older ones beyond the number kept are removed.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section("When") {
                    Picker("Runs", selection: $frequency) {
                        ForEach(Frequency.allCases) { Text($0.rawValue).tag($0) }
                    }
                    switch frequency {
                    case .hours:
                        Picker("Every", selection: $hours) {
                            ForEach([1, 2, 3, 4, 6, 8, 12], id: \.self) { Text("\($0) hour\($0 == 1 ? "" : "s")").tag($0) }
                        }
                    case .daily, .weekly:
                        if frequency == .weekly {
                            Picker("On", selection: $weekday) {
                                ForEach(0..<7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0]).tag($0) }
                            }
                        }
                        DatePicker("At", selection: $time, displayedComponents: .hourAndMinute)
                    }
                }
                Section {
                    TextField("Leave out", text: $excludesText, prompt: Text(".DS_Store, *.tmp, node_modules"))
                    Toggle("Run as root (can read everyone's files)", isOn: $job.runAsRoot)
                    Toggle("On", isOn: $job.isEnabled)
                    Toggle("Alert me if it fails", isOn: $job.alertOnFailure)
                } footer: {
                    Text("Leave out takes names or patterns, separated by commas. Running as root lets the backup read files that belong to other people; otherwise it runs as you, and skips files you can't read.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                if isSaving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving)
            }
        }
        .padding(20)
        .frame(width: 620, height: 760)
        .onAppear(perform: load)
        .fileImporter(isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
                      allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            let path = url.standardizedFileURL.path
            if choosing == .destination { job.destination = path }
            else if !job.sources.contains(path) { job.sources.append(path) }
            choosing = nil
        }
    }

    private func load() {
        let calendar = Calendar.current
        func at(_ hour: Int, _ minute: Int) -> Date { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }
        switch job.schedule {
        case .everyMinutes(let minutes): frequency = .hours; hours = max(1, minutes / 60)
        case .weekly(let day, let hour, let minute): frequency = .weekly; weekday = day; time = at(hour, minute)
        case .daily(let hour, let minute), .monthly(_, let hour, let minute): frequency = .daily; time = at(hour, minute)
        case .hourly: frequency = .hours; hours = 1
        case .atStartup: frequency = .daily
        }
        excludesText = job.excludes.joined(separator: ", ")
    }

    private func save() async {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        job.schedule = switch frequency {
        case .hours: .everyMinutes(hours * 60)
        case .daily: .daily(hour: hour, minute: minute)
        case .weekly: .weekly(weekday: weekday, hour: hour, minute: minute)
        }
        job.name = job.name.trimmingCharacters(in: .whitespaces)
        job.excludes = excludesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do { try job.validate() } catch { self.error = error.localizedDescription; return }
        isSaving = true
        defer { isSaving = false }
        if await model.backups.save(job) { dismiss() } else { error = model.backups.lastError }
    }
}

private struct BackupLogSheet: View {
    let task: ScheduledTask
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Log for \(task.name)").font(.headline)
            ScrollView {
                Text(text.isEmpty ? "No runs yet." : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            HStack {
                Text(task.logPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button("Refresh") { text = model.tasks.log(of: task) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 480)
        .onAppear { text = model.tasks.log(of: task) }
    }
}
#endif
