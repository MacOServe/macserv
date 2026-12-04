import Darwin
import Foundation

/// Checks that run as the user (no helper needed).
enum SystemChecks {
    /// True if launchd has the job loaded, e.g. "system/org.apache.httpd" or "gui/501/homebrew.mxcl.httpd".
    static func isLaunchdJobLoaded(_ target: String) async -> Bool {
        (try? await ProcessRunner.run("/bin/launchctl", ["print", target]))?.exitCode == 0
    }

    /// True if another program is already listening on the TCP port (on any address).
    /// macOS lets ordinary users bind low ports, so this works for port 80 without root.
    static func isPortInUse(_ port: Int) -> Bool {
        guard let port = UInt16(exactly: port) else { return false }
        return !canBind(family: AF_INET, port: port) || !canBind(family: AF_INET6, port: port)
    }

    private static func canBind(family: Int32, port: UInt16) -> Bool {
        let socketFD = socket(family, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return true }
        defer { close(socketFD) }

        let result: Int32
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr = in_addr(s_addr: INADDR_ANY)
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            var on: Int32 = 1
            setsockopt(socketFD, IPPROTO_IPV6, IPV6_V6ONLY, &on, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_any
            result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        // Anything other than "address in use" (no IPv6, permissions…) isn't evidence of a clash.
        return result == 0 || errno != EADDRINUSE
    }
}
