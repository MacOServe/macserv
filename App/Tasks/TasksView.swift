#if SYSTEM_SERVICES
import ServiceManagement
import SwiftUI

/// Scheduled scripts, run by launchd as you or as root, and the Mac's other scheduled jobs.
struct TasksView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ScheduledTask?
    @State private var showingLog: ScheduledTask?
    @State private var deleting: ScheduledTask?
    @State private var showOthers = false

    private var store: TaskStore { model.tasks }

    var body: some View {
        Form {
            if !model.host.isReady {
                Section { HelperBanner(selection: .constant(nil)) }
            }
            if let error = store.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled) }
            }
            Section {
                if store.tasks.isEmpty {
                    Text("No scheduled tasks yet. A task runs commands on a schedule, for example a nightly backup copy or clearing old files.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.tasks) { task in row(task) }
                Button("New Task…") { editing = newTask() }
                    .disabled(!model.host.isReady)
            } header: {
                Text("Scheduled tasks")
            } footer: {
                Text("Tasks run as launchd jobs, so they run whether or not anyone is logged in, even after a restart. Each run's output and exit code go to its log.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                DisclosureGroup("Other scheduled jobs on this Mac (\(store.otherJobs.count))", isExpanded: $showOthers) {
                    ForEach(store.otherJobs) { job in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(job.label).font(.callout.monospaced())
                                Spacer()
                                Text(job.source).font(.caption).foregroundStyle(.secondary)
                            }
                            Text("\(job.schedule) · \(job.program)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Button("Edit Your Crontab in Terminal…") { store.editCrontab() }
                }
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            } footer: {
                Text("Jobs other software installed, and your crontab, for reference. MacServ doesn't change these. System Settings › General › Login Items & Extensions lists apps that open at login and what's allowed to run in the background, where you can switch them off.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Scheduled Tasks")
        .task {
            await store.refresh()
            await store.loadOtherJobs()
        }
        .sheet(item: $editing) { task in TaskEditor(task: task) }
        .sheet(item: $showingLog) { task in TaskLogSheet(task: task) }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { task in
            Button("Delete", role: .destructive) { Task { await store.delete(task) } }
        } message: { _ in
            Text("It won't run again. Its log stays in /Library/Logs/MacServ.")
        }
    }

    private func row(_ task: ScheduledTask) -> some View {
        let busy = store.busy.contains(task.id)
        let lastRun = store.lastRuns[task.id]
        let running = store.statuses[task.id]?.state == .running
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: lastRun.map { $0.exitCode == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill" } ?? "clock")
                .foregroundStyle(lastRun.map { $0.exitCode == 0 ? Color.green : Color.red } ?? .secondary)
                .accessibilityLabel(lastRun.map { $0.exitCode == 0 ? "Last run succeeded" : "Last run failed" } ?? "Not run yet")
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.name).font(.headline)
                Text("\(task.scheduleDescription) · runs as \(task.runAs == .root ? "root" : NSUserName())")
                    .font(.callout).foregroundStyle(.secondary)
                Text(running ? "Running now…"
                     : lastRun.map { "Last run \($0.finished): " + ($0.exitCode == 0 ? "succeeded" : "failed (exit code \($0.exitCode))") } ?? "Hasn't run yet")
                    .font(.callout)
                    .foregroundStyle(lastRun.map { $0.exitCode == 0 ? Color.secondary : Color.red } ?? .secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Run Now") { Task { await store.runNow(task) } }
                .disabled(!task.isEnabled || busy || !model.host.isReady)
            Button("Log…") { showingLog = task }
            if task.managedBy == "backups" {
                Text("Backup").font(.caption).foregroundStyle(.secondary).help("Edit it in This Mac › Backups")
            } else {
                Button("Edit…") { editing = task }
            }
            Toggle("On", isOn: Binding(get: { task.isEnabled }, set: { on in Task { await store.setEnabled(task, on) } }))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(busy || !model.host.isReady)
            Button(role: .destructive) { deleting = task } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(task.managedBy == "backups")
                .help(task.managedBy == "backups" ? "Delete it in This Mac › Backups" : "Delete")
        }
        .padding(.vertical, 2)
    }

    private func newTask() -> ScheduledTask {
        var task = ScheduledTask()
        task.name = "New task"
        task.script = "# Commands to run, for example:\necho \"Hello from MacServ\"\n"
        return task
    }
}

// MARK: - Editor

private struct TaskEditor: View {
    @State var task: ScheduledTask
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Kind.daily
    @State private var minutes = 15
    @State private var time = Calendar.current.date(bySettingHour: 3, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var weekday = 1
    @State private var day = 1
    @State private var error: String?
    @State private var isSaving = false

    enum Kind: String, CaseIterable, Identifiable {
        case every = "Every few minutes", hourly = "Hourly", daily = "Daily", weekly = "Weekly", monthly = "Monthly", startup = "At startup"
        var id: Self { self }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scheduled Task").font(.headline)
            Form {
                TextField("Name", text: $task.name)
                Section("Commands") {
                    TextEditor(text: $task.script)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 160)
                }
                Section("When") {
                    Picker("Runs", selection: $kind) {
                        ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    switch kind {
                    case .every:
                        Picker("Every", selection: $minutes) {
                            ForEach([1, 5, 10, 15, 30, 60, 120, 360, 720], id: \.self) { value in
                                Text(value < 60 ? "\(value) minute\(value == 1 ? "" : "s")" : "\(value / 60) hour\(value == 60 ? "" : "s")").tag(value)
                            }
                        }
                    case .hourly:
                        Stepper("At minute \(Calendar.current.component(.minute, from: time))",
                                onIncrement: { time = time.addingTimeInterval(60) }, onDecrement: { time = time.addingTimeInterval(-60) })
                    case .daily, .weekly, .monthly:
                        if kind == .weekly {
                            Picker("On", selection: $weekday) {
                                ForEach(0..<7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0]).tag($0) }
                            }
                        }
                        if kind == .monthly {
                            Picker("On day", selection: $day) { ForEach(1...28, id: \.self) { Text("\($0)").tag($0) } }
                        }
                        DatePicker("At", selection: $time, displayedComponents: .hourAndMinute)
                    case .startup:
                        Text("Runs each time the Mac starts up, before anyone logs in.").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Run as", selection: $task.runAs) {
                        Text("Me (\(NSUserName()))").tag(ScheduledTask.RunAs.me)
                        Text("root (administrator)").tag(ScheduledTask.RunAs.root)
                    }
                    Toggle("On", isOn: $task.isEnabled)
                    Toggle("Alert me if it fails", isOn: $task.alertOnFailure)
                } footer: {
                    Text("Run as root only when the commands need it: root can change anything on this Mac. A task fails when its last command does (a non-zero exit code).")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
        .frame(width: 600, height: 700)
        .onAppear(perform: load)
    }

    private func load() {
        let calendar = Calendar.current
        func at(_ hour: Int, _ minute: Int) -> Date { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }
        switch task.schedule {
        case .everyMinutes(let value): kind = .every; minutes = value
        case .hourly(let minute): kind = .hourly; time = at(0, minute)
        case .daily(let hour, let minute): kind = .daily; time = at(hour, minute)
        case .weekly(let value, let hour, let minute): kind = .weekly; weekday = value; time = at(hour, minute)
        case .monthly(let value, let hour, let minute): kind = .monthly; day = value; time = at(hour, minute)
        case .atStartup: kind = .startup
        }
    }

    private func save() async {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        task.schedule = switch kind {
        case .every: .everyMinutes(minutes)
        case .hourly: .hourly(minute: minute)
        case .daily: .daily(hour: hour, minute: minute)
        case .weekly: .weekly(weekday: weekday, hour: hour, minute: minute)
        case .monthly: .monthly(day: day, hour: hour, minute: minute)
        case .startup: .atStartup
        }
        task.name = task.name.trimmingCharacters(in: .whitespaces)
        do { try task.validate() } catch { self.error = error.localizedDescription; return }
        isSaving = true
        defer { isSaving = false }
        if await model.tasks.save(task) { dismiss() } else { error = model.tasks.lastError }
    }
}

private struct TaskLogSheet: View {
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
