import Foundation
import Testing

struct BackupTests {
    /// A fresh folder with a source tree (including a space and a quote in names) and a destination.
    private func fixture() throws -> (root: URL, source: URL, destination: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-backup-\(UUID().uuidString)")
        let source = root.appendingPathComponent("My Project's files")
        let destination = root.appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: source.appendingPathComponent("sub/a.txt"))
        try Data("skip".utf8).write(to: source.appendingPathComponent("debug.log"))
        return (root.resolvingSymlinksInPath(), source.resolvingSymlinksInPath(), destination.resolvingSymlinksInPath())
    }

    /// Runs the task's wrapped script as launchd would.
    private func run(_ job: BackupJob, in root: URL) throws -> (code: Int32, output: String) {
        let script = root.appendingPathComponent("task.sh")
        try Data(job.task.wrappedScript.utf8).write(to: script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func copiesFoldersWithRsync() throws {
        let (root, source, destination) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var job = BackupJob()
        job.name = "Test copy"
        job.sources = [source.path]
        job.destination = destination.path
        job.excludes = ["*.log"]
        try job.validate()
        let result = try run(job, in: root)
        #expect(result.code == 0, "\(result.output)")
        let copied = destination.appendingPathComponent("My Project's files")
        #expect(FileManager.default.fileExists(atPath: copied.appendingPathComponent("sub/a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: copied.appendingPathComponent("debug.log").path))
        #expect(ScheduledTask.lastRun(fromLog: result.output)?.exitCode == 0)

        // Without mirroring, a file deleted from the original stays in the copy; with it, it goes.
        try FileManager.default.removeItem(at: source.appendingPathComponent("sub/a.txt"))
        _ = try run(job, in: root)
        #expect(FileManager.default.fileExists(atPath: copied.appendingPathComponent("sub/a.txt").path))
        job.mirrorDeletions = true
        #expect(try run(job, in: root).code == 0)
        #expect(!FileManager.default.fileExists(atPath: copied.appendingPathComponent("sub/a.txt").path))
    }

    @Test func archivesAndKeepsTheNewest() throws {
        let (root, source, destination) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var job = BackupJob()
        job.name = "Nightly Photos!"
        job.kind = .archive
        job.sources = [source.path]
        job.destination = destination.path
        job.keep = 2
        job.excludes = ["*.log"]
        #expect(job.fileStem == "nightly-photos")
        // Older archives from earlier runs.
        for (index, day) in ["2020-01-01", "2020-01-02", "2020-01-03"].enumerated() {
            let old = destination.appendingPathComponent("nightly-photos-\(day)-000000.tar.gz")
            try Data().write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1_577_836_800 + index * 86_400))], ofItemAtPath: old.path)
        }
        try Data().write(to: destination.appendingPathComponent("unrelated.tar.gz"))

        let result = try run(job, in: root)
        #expect(result.code == 0, "\(result.output)")
        let files = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
        // The new archive and the newest old one are kept; others with this name are removed.
        #expect(files.count == 3, "\(files)")
        #expect(files.contains("nightly-photos-2020-01-03-000000.tar.gz"))
        #expect(files.contains("unrelated.tar.gz"))
        let made = try #require(files.first { $0.hasPrefix("nightly-photos-") && !$0.contains("2020") })

        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        list.arguments = ["-tzf", destination.appendingPathComponent(made).path]
        let pipe = Pipe()
        list.standardOutput = pipe
        try list.run()
        let contents = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        list.waitUntilExit()
        #expect(contents.contains("My Project's files/sub/a.txt"))
        #expect(!contents.contains("debug.log"))
    }

    @Test func failsClearlyWhenTheDestinationIsMissing() throws {
        let (root, source, destination) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var job = BackupJob()
        job.name = "Missing disk"
        job.sources = [source.path]
        job.destination = destination.path + "/Not there"
        let result = try run(job, in: root)
        #expect(result.code == 1)
        #expect(result.output.contains("isn't available"))
        #expect(!FileManager.default.fileExists(atPath: job.destination))
    }

    @Test func validation() throws {
        var job = BackupJob()
        job.name = "Check"
        job.sources = ["/Users/Shared/Projects"]
        job.destination = "/Volumes/Backup"
        try job.validate()
        #expect(job.task.managedBy == "backups" && job.task.id == job.id && job.task.runAs == .root)

        var inside = job
        inside.destination = "/Users/Shared/Projects/Backup"
        #expect(throws: (any Error).self) { try inside.validate() }
        var around = job
        around.destination = "/Users/Shared"
        #expect(throws: (any Error).self) { try around.validate() }
        var relative = job
        relative.sources = ["Projects"]
        #expect(throws: (any Error).self) { try relative.validate() }
        var wholeDisk = job
        wholeDisk.sources = ["/"]
        #expect(throws: (any Error).self) { try wholeDisk.validate() }
        var none = job
        none.sources = []
        #expect(throws: (any Error).self) { try none.validate() }

        // Similar names aren't "inside".
        var sibling = job
        sibling.destination = "/Users/Shared/Projects-backup"
        try sibling.validate()

        // Old settings without newer fields still load.
        let decoded = try JSONDecoder().decode(BackupJob.self, from: Data(#"{"name":"Old","sources":["/a"],"destination":"/b"}"#.utf8))
        #expect(decoded.keep == 7 && decoded.kind == .copy && decoded.excludes == [".DS_Store"])
        let task = try JSONDecoder().decode(ScheduledTask.self, from: Data(#"{"name":"Old task","script":"true"}"#.utf8))
        #expect(task.managedBy == "")
    }
}
