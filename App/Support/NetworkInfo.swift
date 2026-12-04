import Foundation

/// This Mac's names and addresses, for the Overview.
enum NetworkInfo {
    /// e.g. "Studio-Mac.local".
    static var hostName: String { ProcessInfo.processInfo.hostName }

    /// The name shown in Sharing settings, e.g. "Studio Mac".
    static var computerName: String { Host.current().localizedName ?? hostName }

    /// IPv4 addresses of interfaces that are up (not loopback or link-local), Ethernet/Wi-Fi first.
    static func ipv4Addresses() -> [(interface: String, address: String)] {
        var results: [(String, String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (entry.ifa_flags & UInt32(IFF_UP)) != 0, (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !text.hasPrefix("169.254.") else { continue }
            results.append((String(cString: entry.ifa_name, encoding: .utf8) ?? "?", text))
        }
        // en0/en1 (Ethernet, Wi-Fi) before bridges and VPNs.
        return results.sorted { a, b in
            let rank = { (name: String) in name.hasPrefix("en") ? 0 : (name.hasPrefix("bridge") ? 2 : 1) }
            return (rank(a.0), a.0) < (rank(b.0), b.0)
        }
    }
}
