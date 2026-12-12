#if !SYSTEM_SERVICES
import Foundation
import Testing

struct ValkeyClientTests {
    @Test func commandsAreEncodedAsRESPArrays() {
        #expect(String(decoding: ValkeyClient.encode(["AUTH", "pw"]), as: UTF8.self) == "*2\r\n$4\r\nAUTH\r\n$2\r\npw\r\n")
    }

    @Test func theSecondRepliesAnswerIsRead() throws {
        #expect(try ValkeyClient.parse(Data("+OK\r\n+PONG\r\n".utf8)) == "PONG")
        #expect(try ValkeyClient.parse(Data("+OK\r\n$5\r\nhello\r\n".utf8)) == "hello")
    }

    @Test func anIncompleteAnswerIsWaitedFor() throws {
        #expect(try ValkeyClient.parse(Data("+OK\r\n$10\r\nhello".utf8)) == nil)
        #expect(try ValkeyClient.parse(Data("+OK\r\n".utf8)) == nil)
    }

    @Test func aRefusedPasswordThrows() {
        #expect(throws: Error.self) { try ValkeyClient.parse(Data("-WRONGPASS invalid\r\n-NOAUTH\r\n".utf8)) }
    }
}
#endif
