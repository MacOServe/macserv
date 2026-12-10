import Foundation

/// Energy settings and power schedules, through pmset. Only the settings in PowerSettings and
/// PowerSchedule, and restarts MacServ schedules.
extension HelperService {
    func applyPowerSettings(settingsJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let settings = try JSONDecoder().decode(PowerSettings.self, from: settingsJSON)
            try settings.validate()
            let supportsAutoRestart = Tool.run("/usr/bin/pmset", ["-g", "cap"]).output.contains("autorestart")
            try Tool.check("/usr/bin/pmset", settings.pmsetArguments(supportsAutoRestart: supportsAutoRestart))
        })
    }

    func setPowerSchedule(scheduleJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let schedule = try JSONDecoder().decode(PowerSchedule.self, from: scheduleJSON)
            try schedule.validate()
            try Tool.check("/usr/bin/pmset", schedule.pmsetArguments())
        })
    }

    func restorePowerDefaults(reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try Tool.check("/usr/bin/pmset", ["restoredefaults"])
            try Tool.check("/usr/bin/pmset", ["repeat", "cancel"])
        })
    }

    func scheduleRestart(date: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PowerEvents.validate(scheduleDate: date)
            try Tool.check("/usr/bin/pmset", ["schedule", "restart", date])
        })
    }

    func cancelScheduledRestart(date: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PowerEvents.validate(scheduleDate: date)
            try Tool.check("/usr/bin/pmset", ["schedule", "cancel", "restart", date, "pmset"])
        })
    }
}
