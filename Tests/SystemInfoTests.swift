import Foundation
import Testing

struct SystemInfoTests {
    @Test func readsThisMac() throws {
        let info = SystemInfo.current()
        #expect(info.memoryTotal > 1_000_000_000)
        #expect(info.memoryFree > 0 && info.memoryFree < info.memoryTotal)
        #expect(!info.cpu.isEmpty && info.physicalCores > 0 && info.logicalCores >= info.physicalCores)
        #expect(!info.kernel.isEmpty && !info.model.isEmpty)
        #expect(info.processes > 10)
        #expect(info.bootTime.map { $0 < Date() } == true)
        let root = try #require(info.volumes.first { $0.mountPoint == "/" })
        #expect(root.total > 0 && root.free <= root.total)
        #expect(!info.volumes.contains { $0.mountPoint.hasPrefix("/System/Volumes/") })
    }

    @Test func uptimeWording() {
        let now = Date()
        #expect(SystemInfo.uptime(since: now.addingTimeInterval(-(2 * 86_400 + 3 * 3600 + 5 * 60)), now: now) == "2 days, 3 hours, 5 minutes")
        #expect(SystemInfo.uptime(since: now.addingTimeInterval(-60), now: now) == "1 minute")
        #expect(SystemInfo.isInteresting(mountPoint: "/Volumes/Backup", type: "apfs"))
        #expect(!SystemInfo.isInteresting(mountPoint: "/System/Volumes/Data", type: "apfs"))
        #expect(!SystemInfo.isInteresting(mountPoint: "/dev", type: "devfs"))
    }

    @Test func cpuSampler() async throws {
        var sampler = CPUSampler()
        #expect(sampler.sample() == nil)       // the first reading has nothing to compare with
        try await Task.sleep(for: .milliseconds(300))
        let sample = sampler.sample()
        let reading = try #require(sample)
        #expect(reading.user >= 0 && reading.system >= 0 && reading.user + reading.system <= 100.001)
    }
}
