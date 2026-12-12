#if !SYSTEM_SERVICES
import Darwin
import Foundation

/// The ports that development servers and frameworks use by default, offered when adding a website that forwards to a program.
enum ProxyPresets {
    struct Preset: Identifiable, Equatable, Sendable {
        var name: String
        var port: Int
        var id: String { name }
    }

    static let all: [Preset] = [
        Preset(name: "Node, Express or Next.js", port: 3000),
        Preset(name: "Vite", port: 5173),
        Preset(name: "Nuxt or Angular", port: 4200),
        Preset(name: "Ruby on Rails", port: 3000),
        Preset(name: "Django or Laravel (artisan serve)", port: 8000),
        Preset(name: "Flask", port: 5000),
        Preset(name: "Jekyll", port: 4000),
        Preset(name: "Hugo", port: 1313),
        Preset(name: "Astro", port: 4321),
        Preset(name: "Streamlit", port: 8501),
    ]

    /// True if something is accepting connections on that port of this Mac (a quarter of a second's wait at most).
    nonisolated static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        // Loopback answers at once either way, so a plain connect needs no timeout.
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    /// The menu line: the name and port, marked when something is already running there.
    static func title(_ preset: Preset, running: Bool) -> String {
        "\(preset.name) — \(preset.port)" + (running ? "  ✓ running" : "")
    }
}
#endif
