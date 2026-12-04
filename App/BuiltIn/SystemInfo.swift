import Darwin
import Foundation

/// Facts about this Mac for the System Information page, read straight from macOS (sysctl,
/// Mach host statistics and statfs), so nothing needs special rights.
struct SystemInfo: Sendable {
    struct Volume: Identifiable, Sendable {
        let mountPoint: String
        let device: String
        let fileSystem: String
        let total: Int64
        let free: Int64
        var used: Int64 { total - free }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
        var id: String { mountPoint }
    }

    var model = ""
    var cpu = ""
    var physicalCores = 0
    var logicalCores = 0
    var performanceCores = 0
    var efficiencyCores = 0
    var osVersion = ""
    var kernel = ""
    var bootTime: Date?
    var load: (one: Double, five: Double, fifteen: Double) = (0, 0, 0)
    var memoryTotal: Int64 = 0
    var memoryFree: Int64 = 0
    var memoryWired: Int64 = 0
    var memoryCompressed: Int64 = 0
    var memoryApp: Int64 = 0
    var swapTotal: Int64 = 0
    var swapUsed: Int64 = 0
    var processes = 0
    var volumes: [Volume] = []

    var memoryUsed: Int64 { memoryTotal - memoryFree }

    // MARK: - Reading

    static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func sysctlInt(_ name: String) -> Int64 {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return 0 }
        return size == 4 ? Int64(Int32(truncatingIfNeeded: value)) : value
    }

    static func current() -> SystemInfo {
        var info = SystemInfo()
        info.model = sysctlString("hw.model")
        info.cpu = sysctlString("machdep.cpu.brand_string")
        info.physicalCores = Int(sysctlInt("hw.physicalcpu"))
        info.logicalCores = Int(sysctlInt("hw.logicalcpu"))
        info.performanceCores = Int(sysctlInt("hw.perflevel0.physicalcpu"))
        info.efficiencyCores = Int(sysctlInt("hw.perflevel1.physicalcpu"))
        info.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        info.kernel = sysctlString("kern.osrelease")

        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 {
            info.bootTime = Date(timeIntervalSince1970: Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000)
        }

        var averages = [Double](repeating: 0, count: 3)
        if getloadavg(&averages, 3) == 3 { info.load = (averages[0], averages[1], averages[2]) }

        info.memoryTotal = sysctlInt("hw.memsize")
        let pageSize = max(sysctlInt("hw.pagesize"), 4096)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if result == KERN_SUCCESS {
            info.memoryFree = Int64(stats.free_count + stats.speculative_count) * pageSize
            info.memoryWired = Int64(stats.wire_count) * pageSize
            info.memoryCompressed = Int64(stats.compressor_page_count) * pageSize
            info.memoryApp = Int64(stats.internal_page_count - stats.purgeable_count) * pageSize
        }

        var swap = xsw_usage()
        size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            info.swapTotal = Int64(swap.xsu_total)
            info.swapUsed = Int64(swap.xsu_used)
        }

        info.processes = processCount()
        info.volumes = mountedVolumes()
        return info
    }

    private static func processCount() -> Int {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return 0 }
        return size / MemoryLayout<kinfo_proc>.stride
    }

    /// Real disks and network volumes, not macOS's internal system volumes.
    static func mountedVolumes() -> [Volume] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { return [] }
        var volumes: [Volume] = []
        for index in 0..<Int(count) {
            var entry = mounts[index]
            let mountPoint = withUnsafeBytes(of: &entry.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let device = withUnsafeBytes(of: &entry.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let type = withUnsafeBytes(of: &entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard isInteresting(mountPoint: mountPoint, type: type) else { continue }
            let blockSize = Int64(entry.f_bsize)
            volumes.append(Volume(mountPoint: mountPoint, device: device, fileSystem: type,
                                  total: Int64(entry.f_blocks) * blockSize, free: Int64(entry.f_bavail) * blockSize))
        }
        return volumes.sorted { ($0.mountPoint == "/" ? "" : $0.mountPoint) < ($1.mountPoint == "/" ? "" : $1.mountPoint) }
    }

    /// The startup disk, other disks and network shares; not devfs, autofs or macOS's own
    /// system, VM, preboot and update volumes.
    static func isInteresting(mountPoint: String, type: String) -> Bool {
        guard !["devfs", "autofs", "nullfs", "lifs"].contains(type) else { return false }
        if mountPoint == "/" { return true }
        return !mountPoint.hasPrefix("/System/Volumes/") && !mountPoint.hasPrefix("/private/var/")
            && !mountPoint.hasPrefix("/Library/Developer/") && !mountPoint.hasPrefix("/dev")
    }

    static func uptime(since boot: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(boot))
        let days = seconds / 86_400, hours = (seconds % 86_400) / 3600, minutes = (seconds % 3600) / 60
        var parts: [String] = []
        if days > 0 { parts.append("\(days) day\(days == 1 ? "" : "s")") }
        if hours > 0 || days > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")")
        return parts.joined(separator: ", ")
    }
}

/// CPU use between two readings of the host's tick counters.
struct CPUSampler {
    private var previous: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?

    /// (user %, system %) since the last call; nil the first time.
    mutating func sample() -> (user: Double, system: Double)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let now = (info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3)   // user, system, idle, nice
        defer { previous = now }
        guard let previous else { return nil }
        let user = Double(now.0 &- previous.user) + Double(now.3 &- previous.nice)
        let system = Double(now.1 &- previous.system)
        let idle = Double(now.2 &- previous.idle)
        let total = user + system + idle
        guard total > 0 else { return nil }
        return (user / total * 100, system / total * 100)
    }
}
