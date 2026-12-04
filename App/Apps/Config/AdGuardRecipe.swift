#if DNS_SERVER
import Darwin
import Foundation

/// AdGuard Home: a DNS server that blocks ads and trackers for the whole network.
///
/// It runs natively as root (macOS only lets root use port 53 on a particular address, and
/// AdGuard can't give up root on macOS before it opens its DNS ports), from MacServ's root-owned
/// folder. Its Mac download isn't signed by Apple, so it's checked against AdGuard's OpenPGP
/// signature, made with the release key AdGuard publishes (fingerprint pinned here).
///
/// Its DNS answers on one network address of this Mac, not all of them: macOS's own DNS
/// forwarder for containers already has port 53 on every address.
enum AdGuardRecipe {
    static let releaseKeyFingerprint = "28645AC9776EC4C00BCE2AFC0FE641E7235E2EC6"
    static let keyURL = "https://keys.openpgp.org/vks/v1/by-fingerprint/\(releaseKeyFingerprint)"
    static let latestReleaseAPI = "https://api.github.com/repos/AdguardTeam/AdGuardHome/releases/latest"

    static var folder: String { MSConstants.appsRootDirectory + "/adguard" }
    static var binary: String { folder + "/AdGuardHome" }
    static var config: String { folder + "/AdGuardHome.yaml" }
    static let label = MSConstants.managedLabelPrefix + "app-adguard"

    static var archiveName: String {
        #if arch(arm64)
        "AdGuardHome_darwin_arm64.zip"
        #else
        "AdGuardHome_darwin_amd64.zip"
        #endif
    }

    static func downloadURL(tag: String) -> String {
        "https://github.com/AdguardTeam/AdGuardHome/releases/download/\(tag)/\(archiveName)"
    }

    /// "v1.0.1".
    static func isTag(_ tag: String) -> Bool { tag.range(of: #"^v[0-9]{1,3}\.[0-9]{1,4}\.[0-9]{1,4}$"#, options: .regularExpression) != nil }

    /// The version from `AdGuardHome --version` ("AdGuard Home, version v1.0.1").
    static func version(fromOutput output: String) -> String? {
        guard let range = output.range(of: #"v[0-9]+\.[0-9]+\.[0-9]+"#, options: .regularExpression) else { return nil }
        return String(output[range])
    }

    static func programArguments() -> [String] {
        [binary, "-c", config, "-w", folder, "--no-check-update"]
    }

    /// AdGuard's own suggestions in its setup wizard: Quad9, encrypted, found through Quad9's
    /// plain addresses. Changeable in AdGuard's DNS settings.
    static let upstreams = ["https://dns10.quad9.net/dns-query"]
    static let bootstrap = ["9.9.9.10", "149.112.112.10", "2620:fe::10", "2620:fe::fe:10"]

    /// Its first settings. AdGuard fills in the rest with its defaults when it starts (and keeps
    /// the file up to date itself), including its default block list. The web pages are on this
    /// Mac only, behind its website.
    static func config(webPort: Int, dnsAddress: String, user: String, passwordHash: String, dnsPort: Int = 53) -> String {
        func q(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }
        return """
            # Written by MacServ for the first start; AdGuard Home keeps this file up to date itself.
            http:
              address: \(q("127.0.0.1:\(webPort)"))
            users:
              - name: \(q(user))
                password: \(q(passwordHash))
            dns:
              bind_hosts:
                - \(q(dnsAddress))
              port: \(dnsPort)
              upstream_dns:
            \(upstreams.map { "    - " + q($0) }.joined(separator: "\n"))
              bootstrap_dns:
            \(bootstrap.map { "    - " + q($0) }.joined(separator: "\n"))
            dhcp:
              enabled: false
            log:
              enabled: true
              file: ''
              verbose: false
            schema_version: 35

            """
    }

    // MARK: - Addresses

    static func isIPv4(_ text: String) -> Bool {
        var address = in_addr()
        return text.range(of: #"^[0-9]{1,3}(\.[0-9]{1,3}){3}$"#, options: .regularExpression) != nil && inet_pton(AF_INET, text, &address) == 1
    }

    /// This Mac's IPv4 addresses on its network connections (not loopback, not the container network).
    static func networkAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard !name.hasPrefix("bridge"), !name.hasPrefix("utun"), !name.hasPrefix("vmnet") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if !text.hasPrefix("169.254."), !found.contains(text) { found.append(text) }
        }
        return found
    }
}
#endif
