import Foundation
import Testing

struct TaskTests {
    private func task(_ schedule: ScheduledTask.Schedule, runAs: ScheduledTask.RunAs = .me) -> ScheduledTask {
        var task = ScheduledTask()
        task.name = "Nightly copy"
        task.script = "echo hello"
        task.schedule = schedule
        task.runAs = runAs
        return task
    }

    @Test func schedulesBecomeLaunchdJobs() throws {
        var spec = task(.daily(hour: 3, minute: 15)).daemonSpec(userName: "alex")
        try spec.validate()
        #expect(spec.calendarInterval == ["Hour": 3, "Minute": 15])
        #expect(spec.userName == "alex" && !spec.runAtLoad && !spec.keepAlive)
        #expect(spec.programArguments.first == "/bin/zsh")

        spec = task(.everyMinutes(15), runAs: .root).daemonSpec(userName: "alex")
        #expect(spec.startInterval == 900 && spec.userName == nil)
        #expect((spec.propertyList()["StartInterval"] as? Int) == 900)
        #expect(task(.weekly(weekday: 1, hour: 9, minute: 0)).daemonSpec(userName: "a").calendarInterval == ["Weekday": 1, "Hour": 9, "Minute": 0])
        #expect(task(.atStartup).daemonSpec(userName: "a").runAtLoad)

        #expect(task(.everyMinutes(90)).scheduleDescription == "Every 90 minutes")
        #expect(task(.everyMinutes(120)).scheduleDescription == "Every 2 hours")
        #expect(task(.monthly(day: 1, hour: 2, minute: 5)).scheduleDescription == "Monthly on day 1 at 02:05")
    }

    @Test func validation() {
        var t = task(.monthly(day: 31, hour: 1, minute: 0))
        #expect(throws: MacServError.self) { try t.validate() }   // not every month has a 31st
        t = task(.daily(hour: 24, minute: 0))
        #expect(throws: MacServError.self) { try t.validate() }
        t = task(.daily(hour: 1, minute: 0)); t.script = "   \n"
        #expect(throws: MacServError.self) { try t.validate() }
        var spec = DaemonSpec(label: "com.macserv.service.task-x", programArguments: ["/bin/zsh"])
        spec.startInterval = 5
        #expect(throws: MacServError.self) { try spec.validate() }
    }

    /// Runs the generated wrapper with the real zsh and reads its result back from the log.
    @Test func wrapperRecordsResults() throws {
        func runWrapped(_ script: String) throws -> (String, Int32) {
            var t = task(.daily(hour: 1, minute: 0))
            t.script = script
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-task-\(UUID().uuidString).sh")
            try Data(t.wrappedScript.utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [file.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return (output, process.terminationStatus)
        }
        let (good, goodStatus) = try runWrapped("echo working\nexit 0")
        #expect(goodStatus == 0 && good.contains("working"))
        #expect(ScheduledTask.lastRun(fromLog: good)?.exitCode == 0)

        // A failing script (even one that calls exit) is still logged with its code.
        let (bad, badStatus) = try runWrapped("echo about to fail\nfalse\nexit 3")
        #expect(badStatus == 3)
        #expect(ScheduledTask.lastRun(fromLog: good + bad)?.exitCode == 3)
        #expect(ScheduledTask.lastRun(fromLog: "no runs") == nil)
    }

    @Test func otherJobs() {
        let job = OtherScheduledJob.from(plist: ["Label": "com.example.backup", "ProgramArguments": ["/usr/local/bin/backup", "--all"],
                                                 "StartCalendarInterval": ["Hour": 2, "Minute": 0]], source: "Launch daemons")
        #expect(job?.program == "/usr/local/bin/backup --all")
        #expect(job?.schedule == "Hour 2 Minute 0")
        let cron = OtherScheduledJob.cronJobs("# comment\nMAILTO=me\n*/5 * * * * /usr/bin/true\n@reboot /bin/echo hi\n")
        #expect(cron.map(\.schedule) == ["*/5 * * * *", "@reboot"])
        #expect(cron.first?.program == "/usr/bin/true")
    }

    @Test func failedTasksRaiseAlerts() {
        var snapshot = MonitorSnapshot()
        snapshot.failedTasks = ["Nightly copy": 3]
        let alert = AlertRules.evaluate(snapshot).first
        #expect(alert?.title == "Scheduled task failed" && alert?.message.contains("exit code 3") == true)
    }
}
