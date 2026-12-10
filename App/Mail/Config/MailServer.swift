import Foundation

/// The mail server MacServ sends through (Settings › Email): alerts, and Sign-in's messages.
struct MailServer: Codable, Equatable, Sendable {
    enum Security: String, Codable, CaseIterable, Sendable, Identifiable {
        /// STARTTLS, required (port 587, "submission").
        case startTLS
        /// TLS from the start (port 465, "submissions").
        case tls
        /// Neither: only for a mail server on this Mac or a network you trust.
        case none
        var id: Self { self }
        var title: String {
            switch self {
            case .startTLS: "STARTTLS (usually port 587)"
            case .tls: "TLS (usually port 465)"
            case .none: "None (a server on this network only)"
            }
        }
        var defaultPort: Int {
            switch self {
            case .startTLS: 587
            case .tls: 465
            case .none: 25
            }
        }
    }

    var host = ""
    var port = 587
    var security = Security.startTLS
    /// Empty if the server doesn't want a login.
    var username = ""
    /// The address messages come from, such as server@example.com.
    var sender = ""
    var senderName = "MacServ"

    /// Authelia's form, such as submission://smtp.example.com:587.
    var address: String {
        let scheme = switch security {
        case .startTLS: "submission"
        case .tls: "submissions"
        case .none: "smtp"
        }
        return "\(scheme)://\(host):\(port)"
    }

    var needsPassword: Bool { !username.isEmpty }

    func validate() throws {
        guard host.range(of: #"^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$"#, options: .regularExpression) != nil,
              host.count <= 253 else {
            throw MacServError("Enter the mail server's name, such as smtp.example.com.")
        }
        guard (1...65535).contains(port) else { throw MacServError("The mail server's port is a number from 1 to 65535.") }
        guard username.count <= 256, !username.contains(where: { $0.isNewline || $0.isASCII && $0.asciiValue! < 32 }) else {
            throw MacServError("The mail server's user name can't have line breaks.")
        }
        guard sender.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$"#, options: .regularExpression) != nil else {
            throw MacServError("Enter the address messages come from, such as server@example.com.")
        }
        guard !senderName.isEmpty, senderName.count <= 64,
              !senderName.contains(where: { "<>\"\\,;:@".contains($0) || $0.isNewline }) else {
            throw MacServError("Use a sender name of up to 64 characters, without < > \" , ; : @.")
        }
    }

    /// Sends a test message.
    func sendTest(password: String, to recipient: String) async throws {
        try await send(subject: "Test from MacServ",
                       body: "This is a test from MacServ on \(Host.current().localizedName ?? "this Mac"). It can send email through \(host).",
                       to: recipient, password: password)
    }

    /// Sends a plain-text message with curl, with the password given on standard input, never
    /// as an argument.
    func send(subject: String, body: String, to recipient: String, password: String) async throws {
        try validate()
        guard Self.isAddress(recipient) else { throw MacServError("Enter the address to send to, such as you@example.com.") }
        if needsPassword { try MailServer.validate(password: password) }
        let message = Self.message(from: "\(senderName) <\(sender)>", to: recipient, subject: subject, body: body, domain: String(sender.split(separator: "@").last ?? "localhost"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-mail-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try Data(message.utf8).write(to: URL(fileURLWithPath: folder + "/message.txt"))

        let scheme = security == .tls ? "smtps" : "smtp"
        var arguments = ["--silent", "--show-error", "--max-time", "30", "--url", "\(scheme)://\(host):\(port)",
                         "--mail-from", sender, "--mail-rcpt", recipient, "--upload-file", folder + "/message.txt", "--config", "-"]
        if security == .startTLS { arguments.insert("--ssl-reqd", at: 0) }
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let config = needsPassword ? "user = \(quoted(username + ":" + password))\n" : ""
        let result = try await ProcessRunner.run("/usr/bin/curl", arguments, input: Data(config.utf8), timeout: .seconds(45))
        guard result.exitCode == 0 else {
            throw MacServError("The mail server didn't take the message: \(result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// The message itself: headers (the subject on one line, encoded if it isn't plain ASCII)
    /// and the body, with CRLF line endings.
    static func message(from: String, to recipient: String, subject: String, body: String, domain: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let oneLine = subject.components(separatedBy: .newlines).joined(separator: " ")
        let encodedSubject = oneLine.allSatisfy(\.isASCII) ? oneLine : "=?utf-8?B?\(Data(oneLine.utf8).base64EncodedString())?="
        // curl escapes lines that start with a dot itself.
        let lines = body.components(separatedBy: .newlines)
        return ([
            "From: \(from)", "To: <\(recipient)>", "Subject: \(encodedSubject)",
            "Date: \(formatter.string(from: date))", "Message-ID: <\(UUID().uuidString)@\(domain)>",
            "MIME-Version: 1.0", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: 8bit", "",
        ] + lines + [""]).joined(separator: "\r\n")
    }

    static func isAddress(_ text: String) -> Bool {
        text.count <= 254 && text.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil
    }

    static func validate(password: String) throws {
        guard !password.isEmpty, password.count <= 1024, !password.contains(where: \.isNewline) else {
            throw MacServError("Enter the mail server's password (without line breaks).")
        }
    }
}
