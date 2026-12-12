#if !SYSTEM_SERVICES
import Darwin
import Foundation

/// A very small client for Valkey's protocol (RESP): enough to sign in, PING and read INFO.
enum ValkeyClient {
    static func run(_ arguments: [String], port: Int, password: String) throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MacServError("Couldn't open a connection.") }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw MacServError("Valkey isn't answering on port \(port).") }
        let request = encode(["AUTH", password]) + encode(arguments)
        _ = request.withUnsafeBytes { send(fd, $0.baseAddress, request.count, 0) }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            received.append(contentsOf: buffer[0..<count])
            if (try? parse(received)) != nil { break }
        }
        return try parse(received) ?? { throw MacServError("Valkey's answer wasn't complete.") }()
    }

    static func encode(_ arguments: [String]) -> Data {
        var data = Data("*\(arguments.count)\r\n".utf8)
        for argument in arguments { data.append(Data("$\(argument.utf8.count)\r\n\(argument)\r\n".utf8)) }
        return data
    }

    /// The reply to the second command, once the whole of it has arrived (nil until then). Throws for an error reply.
    static func parse(_ data: Data) throws -> String? {
        let text = [UInt8](data)
        func line(from start: Int) -> (String, Int)? {
            guard let end = (start..<max(start, text.count - 1)).first(where: { text[$0] == 13 && text[$0 + 1] == 10 }) else { return nil }
            return (String(decoding: text[start..<end], as: UTF8.self), end + 2)
        }
        guard let (first, next) = line(from: 0) else { return nil }
        if first.hasPrefix("-") { throw MacServError("Valkey refused the password.") }
        guard let (reply, after) = line(from: next) else { return nil }
        switch reply.first {
        case "+", ":": return String(reply.dropFirst())
        case "-": throw MacServError(String(reply.dropFirst()))
        case "$":
            guard let length = Int(reply.dropFirst()) else { return nil }
            guard length >= 0 else { return "" }
            guard text.count >= after + length + 2 else { return nil }
            return String(decoding: text[after..<(after + length)], as: UTF8.self)
        default: return nil
        }
    }
}
#endif
