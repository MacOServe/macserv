#if SYSTEM_SERVICES
import SwiftUI

/// Power settings and schedules (pmset): reading needs no special rights; changes go through
/// the helper.
@MainActor @Observable
final class PowerStore {
    private(set) var settings = PowerSettings()
    private(set) var supportsAutoRestart = false
    private(set) var source = ""
    private(set) var scheduledRestarts: [String] = []
    private(set) var otherEvents: [String] = []
    /// The schedule as MacServ last set it (pmset's own listing is hard to read back).
    private(set) var schedule: PowerSchedule
    private(set) var isWorking = false
    private(set) var lastError: String?

    private let helper: HelperClient
    private let activity: ActivityLog

    init(helper: HelperClient, activity: ActivityLog) {
        self.helper = helper
        self.activity = activity
        schedule = SettingsFile.load(PowerSchedule.self, name: "power-schedule") ?? PowerSchedule()
    }

    func refresh() async {
        if let result = try? await ProcessRunner.run("/usr/bin/pmset", ["-g"], timeout: .seconds(5)) {
            settings = PowerSettings.parse(pmset: result.stdout)
        }
        if let result = try? await ProcessRunner.run("/usr/bin/pmset", ["-g", "cap"], timeout: .seconds(5)) {
            supportsAutoRestart = result.stdout.contains("autorestart")
        }
        if let result = try? await ProcessRunner.run("/usr/bin/pmset", ["-g", "ps"], timeout: .seconds(5)) {
            source = result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .map { $0.replacingOccurrences(of: "Now drawing from ", with: "") }
                .map { $0.replacingOccurrences(of: #"\s*\(id=\d+\)"#, with: "", options: .regularExpression) }
                .joined(separator: " · ")
        }
        if let result = try? await ProcessRunner.run("/usr/bin/pmset", ["-g", "sched"], timeout: .seconds(5)) {
            scheduledRestarts = PowerEvents.scheduledRestarts(result.stdout)
            otherEvents = result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasSuffix(":") && !($0.contains(" restart at ") && $0.contains("'pmset'")) }
        }
    }

    func apply(_ newSettings: PowerSettings) async {
        await perform("Saving the energy settings") {
            try newSettings.validate()
            try await self.helper.applyPowerSettings(newSettings)
        }
    }

    func save(_ newSchedule: PowerSchedule) async {
        await perform("Saving the power schedule") {
            try newSchedule.validate()
            try await self.helper.setPowerSchedule(newSchedule)
            self.schedule = newSchedule
            try SettingsFile.save(newSchedule, name: "power-schedule")
        }
    }

    func scheduleRestart(at date: Date) async {
        await perform("Scheduling a restart") {
            guard date > Date().addingTimeInterval(60) else { throw MacServError("Choose a time at least a minute from now.") }
            try await self.helper.scheduleRestart(PowerEvents.scheduleDate(date))
        }
    }

    func cancelRestart(_ listing: String) async {
        await perform("Cancelling the restart at \(listing)") {
            guard let date = PowerEvents.scheduleDate(fromListing: listing) else { throw MacServError("Couldn't read that restart's date.") }
            try await self.helper.cancelScheduledRestart(date)
        }
    }

    private func perform(_ title: String, _ body: @escaping () async throws -> Void) async {
        isWorking = true
        lastError = nil
        activity.add("Power", "\(title)…")
        do {
            try await body()
            activity.add("Power", "\(title) — done.")
        } catch {
            lastError = "\(title): \(error.localizedDescription)"
            activity.add("Power", lastError!, isError: true)
        }
        isWorking = false
        await refresh()
    }
}

struct PowerView: View {
    @Environment(AppModel.self) private var model
    @State private var settingsDraft = PowerSettings()
    @State private var scheduleDraft = PowerSchedule()
    @State private var onTime = Date()
    @State private var offTime = Date()
    @State private var restartAt = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 3, minute: 0), matchingPolicy: .nextTime) ?? Date()
    @State private var showOtherEvents = false

    private var store: PowerStore { model.power }
    private var ready: Bool { model.helper.isReady && !store.isWorking }

    var body: some View {
        Form {
            if !model.helper.isReady {
                Section { HelperBanner(selection: .constant(nil)) }
            }
            if let error = store.lastError ?? model.keepAwake.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled) }
            }

            Section {
                HStack {
                    Toggle("Prevent sleep", isOn: Binding(get: { model.keepAwake.isOn }, set: { on in Task { await model.keepAwake.set(on) } }))
                        .disabled(!model.helper.isReady || model.keepAwake.isWorking)
                    if model.keepAwake.isWorking { ProgressView().controlSize(.small) }
                }
                if !store.source.isEmpty { LabeledContent("Power", value: store.source) }
            } header: {
                Text("Always on")
            } footer: {
                footer("Keeps this Mac and its display awake (caffeinate -dims), even when MacServ is closed and after a restart, until you turn it off. System sleep is only prevented on mains power.")
            }

            Section {
                Picker("Computer sleeps after", selection: $settingsDraft.sleepMinutes) { minutesOptions }
                Picker("Display sleeps after", selection: $settingsDraft.displaySleepMinutes) { minutesOptions }
                Toggle("Wake for network access", isOn: $settingsDraft.wakeOnNetwork)
                Toggle("Power Nap (updates while asleep)", isOn: $settingsDraft.powerNap)
                if store.supportsAutoRestart {
                    Toggle("Start up automatically after a power failure", isOn: $settingsDraft.restartAfterPowerFailure)
                }
                HStack {
                    Spacer()
                    Button("Revert") { settingsDraft = store.settings }.disabled(settingsDraft == store.settings)
                    Button("Save") { Task { await store.apply(settingsDraft) } }.disabled(settingsDraft == store.settings || !ready)
                }
            } header: {
                Text("Energy")
            } footer: {
                footer(store.supportsAutoRestart
                       ? "For a server: computer sleep Never, wake for network access on, and start up after a power failure on."
                       : "For a server: computer sleep Never and wake for network access on. This Mac can't start up by itself after a power failure (laptops can't).")
            }

            Section {
                Toggle(isOn: $scheduleDraft.onEnabled) {
                    Picker("", selection: $scheduleDraft.onAction) {
                        ForEach(PowerSchedule.OnAction.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if scheduleDraft.onEnabled {
                    DaysPicker(days: $scheduleDraft.onDays)
                    DatePicker("At", selection: $onTime, displayedComponents: .hourAndMinute)
                }
                Toggle(isOn: $scheduleDraft.offEnabled) {
                    Picker("", selection: $scheduleDraft.offAction) {
                        ForEach(PowerSchedule.OffAction.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if scheduleDraft.offEnabled {
                    DaysPicker(days: $scheduleDraft.offDays)
                    DatePicker("At", selection: $offTime, displayedComponents: .hourAndMinute)
                }
                HStack {
                    Spacer()
                    Button("Save Schedule") {
                        var schedule = scheduleDraft
                        let on = Calendar.current.dateComponents([.hour, .minute], from: onTime)
                        let off = Calendar.current.dateComponents([.hour, .minute], from: offTime)
                        schedule.onHour = on.hour ?? 7; schedule.onMinute = on.minute ?? 0
                        schedule.offHour = off.hour ?? 23; schedule.offMinute = off.minute ?? 0
                        Task { await store.save(schedule) }
                    }
                    .disabled(!ready)
                }
            } header: {
                Text("Schedule")
            } footer: {
                footer("Turning off on a schedule saves power overnight. Starting up by itself needs the Mac to be plugged in; a Mac that's shut down can't wake for network access, so services are unavailable until it starts up.")
            }

            Section {
                HStack {
                    DatePicker("Restart at", selection: $restartAt, in: Date()...)
                    Button("Schedule Restart") { Task { await store.scheduleRestart(at: restartAt) } }.disabled(!ready)
                }
                ForEach(store.scheduledRestarts, id: \.self) { listing in
                    HStack {
                        Label("Restart at \(listing)", systemImage: "arrow.clockwise")
                        Spacer()
                        Button("Cancel") { Task { await store.cancelRestart(listing) } }.disabled(!ready)
                    }
                }
                DisclosureGroup("Other power events (\(store.otherEvents.count))", isExpanded: $showOtherEvents) {
                    ForEach(store.otherEvents, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(.secondary) }
                }
            } header: {
                Text("One-off restart")
            } footer: {
                footer("For example tonight at 3:00, after installing updates. Other events include macOS's own wake-ups.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Power")
        .task {
            await store.refresh()
            await model.keepAwake.refresh()
            settingsDraft = store.settings
            scheduleDraft = store.schedule
            onTime = Calendar.current.date(bySettingHour: store.schedule.onHour, minute: store.schedule.onMinute, second: 0, of: Date()) ?? Date()
            offTime = Calendar.current.date(bySettingHour: store.schedule.offHour, minute: store.schedule.offMinute, second: 0, of: Date()) ?? Date()
        }
    }

    @ViewBuilder private var minutesOptions: some View {
        Text("Never").tag(0)
        ForEach([1, 5, 10, 15, 30, 60, 120, 180], id: \.self) { Text($0 < 60 ? "\($0) min" : "\($0 / 60) h").tag($0) }
    }

    private func footer(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Monday-first day toggles, as pmset's days.
private struct DaysPicker: View {
    @Binding var days: Set<Int>

    var body: some View {
        let symbols = Calendar.current.shortWeekdaySymbols   // Sunday first
        HStack(spacing: 4) {
            Text("On").foregroundStyle(.secondary)
            Spacer()
            ForEach(0..<7, id: \.self) { index in
                let name = symbols[(index + 1) % 7]
                Toggle(name, isOn: Binding(get: { days.contains(index) }, set: { if $0 { days.insert(index) } else { days.remove(index) } }))
                    .toggleStyle(.button)
            }
        }
    }
}
#endif
