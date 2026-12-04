import SwiftUI

/// Webmin-style System Information: the machine, CPU, memory, disks and network at a glance.
struct SystemInfoView: View {
    @State private var info = SystemInfo()
    @State private var cpu: (user: Double, system: Double)?
    @State private var sampler = CPUSampler()
    @State private var addresses: [(interface: String, address: String)] = []

    var body: some View {
        Form {
            Section("System") {
                row("Computer name", NetworkInfo.computerName)
                row("Host name", NetworkInfo.hostName)
                row("macOS", info.osVersion)
                row("Kernel", "Darwin \(info.kernel)")
                row("Model", info.model)
                if let boot = info.bootTime {
                    row("Up for", SystemInfo.uptime(since: boot))
                    row("Started", boot.formatted(date: .abbreviated, time: .shortened))
                }
            }

            Section("Processor") {
                row("Chip", info.cpu)
                row("Cores", info.performanceCores > 0
                    ? "\(info.physicalCores) (\(info.performanceCores) performance, \(info.efficiencyCores) efficiency)"
                    : "\(info.physicalCores) physical, \(info.logicalCores) logical")
                row("Processes", "\(info.processes)")
                row("Load average", String(format: "%.2f (1 min) · %.2f (5 min) · %.2f (15 min)", info.load.one, info.load.five, info.load.fifteen))
                if let cpu {
                    LabeledContent("CPU in use") {
                        UsageBar(fraction: (cpu.user + cpu.system) / 100,
                                 label: String(format: "%.0f%% (%.0f%% apps, %.0f%% system)", cpu.user + cpu.system, cpu.user, cpu.system))
                    }
                }
            }

            Section("Memory") {
                LabeledContent("Physical memory") {
                    UsageBar(fraction: info.memoryTotal > 0 ? Double(info.memoryUsed) / Double(info.memoryTotal) : 0,
                             label: "\(bytes(info.memoryUsed)) used of \(bytes(info.memoryTotal))")
                }
                row("App memory", bytes(info.memoryApp))
                row("Wired", bytes(info.memoryWired))
                row("Compressed", bytes(info.memoryCompressed))
                row("Free", bytes(info.memoryFree))
                LabeledContent("Virtual memory (swap)") {
                    UsageBar(fraction: info.swapTotal > 0 ? Double(info.swapUsed) / Double(info.swapTotal) : 0,
                             label: info.swapTotal > 0 ? "\(bytes(info.swapUsed)) used of \(bytes(info.swapTotal))" : "Not in use")
                }
            }

            Section("Disks and mounts") {
                ForEach(info.volumes) { volume in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(volume.mountPoint == "/" ? "Startup disk (/)" : volume.mountPoint).font(.headline)
                            Spacer()
                            Text("\(volume.fileSystem) · \(volume.device)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        UsageBar(fraction: volume.fraction,
                                 label: "\(bytes(volume.used)) used of \(bytes(volume.total)) · \(bytes(volume.free)) free")
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Network") {
                if addresses.isEmpty { Text("No network addresses.").foregroundStyle(.secondary) }
                ForEach(addresses, id: \.address) { entry in
                    row(entry.interface, entry.address)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("System Information")
        .task {
            while !Task.isCancelled {
                info = SystemInfo.current()
                if let reading = sampler.sample() { cpu = reading }
                addresses = NetworkInfo.ipv4Addresses()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled) }
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .memory) }
}

/// A bar with its value in words; orange from 80%, red from 95%, so the colour is never the only cue.
private struct UsageBar: View {
    let fraction: Double
    let label: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(fraction >= 0.95 ? .red : fraction >= 0.8 ? .orange : .accentColor)
                .frame(width: 220)
            Text(label).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
