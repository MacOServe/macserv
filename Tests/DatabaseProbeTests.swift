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

    @Test func nothingListeningFindsNothing() {
        #expect(DatabaseProbe.scan().allSatisfy { [5432, 3306, 6379].contains($0.port) })
    }
}
#endif
