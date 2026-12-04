import Foundation

/// Energy settings MacServ changes with `pmset` (applied to all power sources).
struct PowerSettings: Codable, Equatable, Sendable {
    /// Minutes of inactivity before the Mac sleeps; 0 = never.
    var sleepMinutes = 0
    /// 0 = never.
    var displaySleepMinutes = 10
    /// Wake when someone connects over the network (womp).
    var wakeOnNetwork = true
    var powerNap = false
    /// Start up again after a power cut (autorestart). Only on Macs that support it.
    var restartAfterPowerFailure = false

    func validate() throws {
        guard (0...180).contains(sleepMinutes), (0...180).contains(displaySleepMinutes) else {
            throw MacServError("Sleep times must be 0 (never) to 180 minutes.")
        }
    }

    /// `pmset -a …`. autorestart is only included where the Mac supports it.
    func pmsetArguments(supportsAutoRestart: Bool) -> [String] {
        var arguments = ["-a", "sleep", String(sleepMinutes), "displaysleep", String(displaySleepMinutes),
                         "womp", wakeOnNetwork ? "1" : "0", "powernap", powerNap ? "1" : "0"]
        if supportsAutoRestart { arguments += ["autorestart", restartAfterPowerFailure ? "1" : "0"] }
        return arguments
    }

    /// Reads the "Currently in use" values from `pmset -g`.
    static func parse(pmset text: String) -> PowerSettings {
        var values: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let value = Int(parts[1]) else { continue }
            values[String(parts[0])] = value
        }
        var settings = PowerSettings()
        settings.sleepMinutes = values["sleep"] ?? settings.sleepMinutes
        settings.displaySleepMinutes = values["displaysleep"] ?? settings.displaySleepMinutes
        settings.wakeOnNetwork = (values["womp"] ?? 1) == 1
        settings.powerNap = (values["powernap"] ?? 0) == 1
        settings.restartAfterPowerFailure = (values["autorestart"] ?? 0) == 1
        return settings
    }
}

/// A repeating schedule: start up or wake at one time, and sleep, shut down or restart at
/// another (`pmset repeat`, which allows one of each).
struct PowerSchedule: Codable, Equatable, Sendable {
    enum OnAction: String, Codable, CaseIterable, Sendable, Identifiable {
        case wakeorpoweron, wake, poweron
        var id: Self { self }
        var title: String {
            switch self {
            case .wakeorpoweron: "Start up or wake"
            case .wake: "Wake"
            case .poweron: "Start up"
            }
        }
    }

    enum OffAction: String, Codable, CaseIterable, Sendable, Identifiable {
        case sleep, shutdown, restart
        var id: Self { self }
        var title: String {
            switch self {
            case .sleep: "Sleep"
            case .shutdown: "Shut down"
            case .restart: "Restart"
            }
        }
    }

    /// pmset's day letters, Monday first.
    static let dayLetters = ["M", "T", "W", "R", "F", "S", "U"]

    var onEnabled = false
    var onAction = OnAction.wakeorpoweron
    var onDays: Set<Int> = Set(0..<5)
    var onHour = 7
    var onMinute = 0

    var offEnabled = false
    var offAction = OffAction.sleep
    var offDays: Set<Int> = Set(0..<7)
    var offHour = 23
    var offMinute = 0

    func validate() throws {
        for (enabled, days, hour, minute) in [(onEnabled, onDays, onHour, onMinute), (offEnabled, offDays, offHour, offMinute)] where enabled {
            guard !days.isEmpty, days.allSatisfy({ (0..<7).contains($0) }) else { throw MacServError("Choose at least one day.") }
            guard (0...23).contains(hour), (0...59).contains(minute) else { throw MacServError("Choose a valid time.") }
        }
    }

    static func days(_ set: Set<Int>) -> String {
        set.sorted().map { dayLetters[$0] }.joined()
    }

    /// `pmset repeat …`, or `pmset repeat cancel` when neither half is on.
    func pmsetArguments() -> [String] {
        var arguments = ["repeat"]
        if onEnabled { arguments += [onAction.rawValue, Self.days(onDays), String(format: "%02d:%02d:00", onHour, onMinute)] }
        if offEnabled { arguments += [offAction.rawValue, Self.days(offDays), String(format: "%02d:%02d:00", offHour, offMinute)] }
        return arguments.count == 1 ? ["repeat", "cancel"] : arguments
    }
}

enum PowerEvents {
    /// `pmset schedule` uses "MM/dd/yy HH:mm:ss".
    static func scheduleDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM/dd/yy HH:mm:ss"
        return formatter.string(from: date)
    }

    static func validate(scheduleDate text: String) throws {
        guard text.range(of: #"^[0-9]{2}/[0-9]{2}/[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil else {
            throw MacServError("That isn't a date pmset understands.")
        }
    }

    /// Restarts MacServ scheduled (`pmset -g sched` lines "[n]  restart at 12/03/2026 03:00:00 by 'pmset'").
    static func scheduledRestarts(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            guard line.contains(" restart at "), line.contains("'pmset'") else { return nil }
            let after = line.components(separatedBy: " restart at ").last ?? ""
            return after.components(separatedBy: " by ").first?.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Converts "12/03/2026 03:00:00" (pmset's listing) to the "12/03/26 03:00:00" it accepts.
    static func scheduleDate(fromListing text: String) -> String? {
        let parts = text.split(separator: " ")
        guard parts.count == 2 else { return nil }
        let date = parts[0].split(separator: "/")
        guard date.count == 3, date[2].count == 4 else { return nil }
        return "\(date[0])/\(date[1])/\(date[2].suffix(2)) \(parts[1])"
    }
}
