#if !SYSTEM_SERVICES
import Foundation
import Testing

struct DatabaseProbeTests {
    private func greeting(_ version: String) -> Data {
        Data([0x4a, 0, 0, 0, 10] + Array(version.utf8) + [0, 1, 2, 3])
    }

    @Test func aMariaDBGreetingIsRecognised() {
        let db = DatabaseProbe.parseGreeting(greeting("5.5.5-11.4.2-MariaDB"))
        #expect(db?.kind == .mariadb)
        #expect(db?.version == "11.4.2-MariaDB")
    }

    @Test func aMySQLGreetingIsRecognised() {
        let db = DatabaseProbe.parseGreeting(greeting("8.4.0"))
        #expect(db?.kind == .mysql)
        #expect(db?.version == "8.4.0")
    }

    @Test func otherThingsAreNotDatabases() {
        #expect(DatabaseProbe.parseGreeting(Data("HTTP/1.1 400 Bad Request\r\n".utf8)) == nil)
        #expect(DatabaseProbe.parseGreeting(Data()) == nil)
        #expect(DatabaseProbe.parseGreeting(Data([0, 0, 0, 0, 10, 0, 0])) == nil)
    }

    @Test func valkeyAnswersAreRecognised() {
        #expect(DatabaseProbe.isValkeyReply("+PONG\r\n"))
        #expect(DatabaseProbe.isValkeyReply("-NOAUTH Authentication required.\r\n"))
        #expect(!DatabaseProbe.isValkeyReply("HTTP/1.1 400"))
    }

    @Test func connectionAddressesFitEachKind() {
        #expect(DetectedDatabase(kind: .postgresql, port: 5432, version: "").connectionURL.hasPrefix("postgresql://"))
        #expect(DetectedDatabase(kind: .valkey, port: 6379, version: "").connectionURL == "redis://:PASSWORD@127.0.0.1:6379")
    }

    /// A reply that arrives in two pieces is still read whole.
    @Test func aSplitValkeyReplyIsStillRecognised() async throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(server) }
        var one: Int32 = 1
        setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(server, 1)
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &length) } }
        let port = Int(UInt16(bigEndian: bound.sin_port))
        let serving = Task.detached {
            let client = accept(server, nil, nil)
            defer { close(client) }
            var buffer = [UInt8](repeating: 0, count: 64)
            _ = recv(client, &buffer, buffer.count, 0)
            _ = send(client, "-NOAU", 5, 0)
            try? await Task.sleep(for: .milliseconds(200))
            _ = send(client, "TH needs a password\r\n", 22, 0)
        }
        let found = DatabaseProbe.scan(extraValkeyPorts: [port])
        await serving.value
        #expect(found.contains { $0.port == port && $0.kind == .valkey })
    }

    @Test func nothingListeningFindsNothing() {
        #expect(DatabaseProbe.scan().allSatisfy { [5432, 3306, 6379].contains($0.port) })
    }
}

struct PostgresConfigQuotingTests {
    @Test func aQuoteOrBackslashInAPathCantBreakTheConfig() {
        #expect(PostgresConfigQuote.quoted("/Users/o'neil/Support") == "'/Users/o''neil/Support'")
        #expect(PostgresConfigQuote.quoted("/a\\b") == "'/a\\\\b'")
    }
}
#endif
