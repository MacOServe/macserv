#if !SYSTEM_SERVICES
import Darwin
import Foundation

/// Finds database servers already running on this Mac (the full MacServ, Homebrew, Docker…) by asking the usual ports who's there.
/// It only looks: a sandboxed app can't start or manage them.
struct DetectedDatabase: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case postgresql = "PostgreSQL", mariadb = "MariaDB", mysql = "MySQL", valkey = "Valkey or Redis" }
    var kind: Kind
    var port: Int
    var version: String
    var id: Int { port }

    /// A starting point for the address an app uses to connect (the password isn't known here).
    var connectionURL: String {
        switch kind {
        case .postgresql: "postgresql://USER:PASSWORD@127.0.0.1:\(port)/DATABASE"
        case .mariadb, .mysql: "mysql://USER:PASSWORD@127.0.0.1:\(port)/DATABASE"
        case .valkey: "redis://:PASSWORD@127.0.0.1:\(port)"
        }
    }
}

enum DatabaseProbe {
    /// What to look for, and where.
    static let ports: [(port: Int, kind: DetectedDatabase.Kind)] = [(5432, .postgresql), (3306, .mariadb), (6379, .valkey)]

    /// MariaDB and MySQL both greet first: a protocol byte (10), then the version text up to a zero byte.
    static func parseGreeting(_ data: Data) -> DetectedDatabase? {
        let bytes = [UInt8](data)
        guard bytes.count > 6, bytes[4] == 10, let end = bytes[5...].firstIndex(of: 0) else { return nil }
        let version = String(decoding: bytes[5..<end], as: UTF8.self)
        guard version.first?.isNumber == true else { return nil }
        // MariaDB's greeting names itself; older ones carry a "5.5.5-" prefix.
        let isMaria = version.localizedCaseInsensitiveContains("mariadb")
        let clean = version.hasPrefix("5.5.5-") ? String(version.dropFirst(6)) : version
        return DetectedDatabase(kind: isMaria ? .mariadb : .mysql, port: 3306, version: clean)
    }

    /// Valkey and Redis answer PING with PONG, or with an error that asks for a password.
    static func isValkeyReply(_ text: String) -> Bool { text.hasPrefix("+PONG") || text.hasPrefix("-NOAUTH") || text.hasPrefix("-ERR") || text.hasPrefix("-DENIED") }

    /// Looks at each port (each given a second). Safe to call off the main thread.
    nonisolated static func scan(extraValkeyPorts: [Int] = []) -> [DetectedDatabase] {
        var found: [DetectedDatabase] = []
        for (port, kind) in ports + extraValkeyPorts.map({ ($0, DetectedDatabase.Kind.valkey) }) where !found.contains(where: { $0.port == port }) {
            switch kind {
            case .postgresql: if answersPostgres(port) { found.append(DetectedDatabase(kind: .postgresql, port: port, version: "")) }
            case .mariadb, .mysql:
                if let data = exchange(port, send: nil, complete: { parseGreeting($0) != nil }), var db = parseGreeting(data) { db.port = port; found.append(db) }
            case .valkey:
                if let data = exchange(port, send: Data("PING\r\n".utf8), complete: { $0.contains(UInt8(ascii: "\n")) }), isValkeyReply(String(decoding: data, as: UTF8.self)) {
                    found.append(DetectedDatabase(kind: .valkey, port: port, version: ""))
                }
            }
        }
        return found.sorted { $0.port < $1.port }
    }

    nonisolated private static func answersPostgres(_ port: Int) -> Bool {
        guard let reply = exchange(port, send: Data([0, 0, 0, 8, 0x04, 0xD2, 0x16, 0x2F])) else { return false }
        return reply.first == UInt8(ascii: "N") || reply.first == UInt8(ascii: "S")
    }

    /// Connects to 127.0.0.1, optionally sends something, and returns what comes back (nil if nothing answers).
    /// TCP may deliver a reply in pieces, so it keeps reading until `complete` says there's enough, the other end
    /// stops, or the second runs out.
    nonisolated private static func exchange(_ port: Int, send message: Data?, complete: (Data) -> Bool = { !$0.isEmpty }) -> Data? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return nil }
        if let message { guard message.withUnsafeBytes({ send(fd, $0.baseAddress, message.count, 0) }) == message.count else { return nil } }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while received.count < 4096, !complete(received) {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 { break }
            received.append(contentsOf: buffer[0..<count])
        }
        return received.isEmpty ? nil : received
    }
}
#endif
