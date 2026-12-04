import Foundation
import Testing

struct PowerTests {
    @Test func settingsArgumentsAndParsing() throws {
        var settings = PowerSettings()
        settings.sleepMinutes = 0
        settings.displaySleepMinutes = 15
        settings.restartAfterPowerFailure = true
        try settings.validate()
        #expect(settings.pmsetArguments(supportsAutoRestart: false) == ["-a", "sleep", "0", "displaysleep", "15", "womp", "1", "powernap", "0"])
        #expect(settings.pmsetArguments(supportsAutoRestart: true).suffix(2) == ["autorestart", "1"])
        settings.sleepMinutes = 999
        #expect(throws: MacServError.self) { try settings.validate() }

        let parsed = PowerSettings.parse(pmset: """
            System-wide power settings:
            Currently in use:
             sleep                1 (sleep prevented by bluetoothd, caffeinate)
             displaysleep         10 (display sleep prevented by caffeinate)
             womp                 1
             powernap             1
            """)
        #expect(parsed.sleepMinutes == 1 && parsed.displaySleepMinutes == 10 && parsed.wakeOnNetwork && parsed.powerNap)

        // This Mac's real output parses.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try PowerSettings.parse(pmset: text).validate()
    }

    @Test func schedules() throws {
        var schedule = PowerSchedule()
        #expect(schedule.pmsetArguments() == ["repeat", "cancel"])
        schedule.onEnabled = true
        schedule.onDays = [0, 1, 2, 3, 4]
        schedule.onHour = 7
        schedule.offEnabled = true
        schedule.offAction = .shutdown
        schedule.offDays = [4, 5, 6]
        schedule.offHour = 23
        schedule.offMinute = 30
        try schedule.validate()
        #expect(schedule.pmsetArguments() == ["repeat", "wakeorpoweron", "MTWRF", "07:00:00", "shutdown", "FSU", "23:30:00"])
        schedule.offDays = []
        #expect(throws: MacServError.self) { try schedule.validate() }
    }

    @Test func oneOffRestarts() throws {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 3; components.hour = 3
        let date = try #require(Calendar.current.date(from: components))
        #expect(PowerEvents.scheduleDate(date) == "12/03/26 03:00:00")
        #expect(throws: MacServError.self) { try PowerEvents.validate(scheduleDate: "tomorrow; reboot") }
        let listing = """
            Scheduled power events:
             [0]  wake at 12/01/2026 15:11:04 by 'com.apple.alarm.user-invisible-com.apple.acmd.alarm'
             [1]  restart at 12/03/2026 03:00:00 by 'pmset'
            """
        #expect(PowerEvents.scheduledRestarts(listing) == ["12/03/2026 03:00:00"])
        #expect(PowerEvents.scheduleDate(fromListing: "12/03/2026 03:00:00") == "12/03/26 03:00:00")
    }
}
