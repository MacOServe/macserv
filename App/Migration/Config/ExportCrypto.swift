import CommonCrypto
import CryptoKit
import Foundation

/// Encrypts an export with a passphrase, streaming, so exports of any size fit in little memory.
///
/// The key is PBKDF2-HMAC-SHA256 of the passphrase with a random salt; the data is AES-256-GCM in
/// chunks. Each chunk's nonce is a random prefix plus its number, and it authenticates the header,
/// its number and whether it's the last, so chunks can't be reordered, dropped, or cut off at the
/// end without decryption failing. A wrong passphrase fails on the first chunk.
///
///     "MSEXPORT" · version (1) · iterations (UInt32) · chunk size (UInt32) · salt (16) · nonce prefix (8)
///     then chunks: last? (1 byte) · length (UInt32) · ciphertext with its 16-byte tag
enum ExportCrypto {
    static let magic = Data("MSEXPORT".utf8)
    static let version: UInt8 = 1
    static let defaultIterations: UInt32 = 600_000
    static let chunkSize = 1 << 20
    static let minimumPassphrase = 12

    static func validate(passphrase: String) throws {
        guard passphrase.count >= minimumPassphrase else {
            throw MacServError("Use a passphrase of at least \(minimumPassphrase) characters. Anyone with the file and the passphrase can read your passwords.")
        }
    }

    static func key(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let password = Array(passphrase.utf8)
        let status = salt.withUnsafeBytes { saltBytes in
            password.withUnsafeBufferPointer { passwordBytes in
                passwordBytes.baseAddress!.withMemoryRebound(to: Int8.self, capacity: password.count) { passwordPointer in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordPointer, password.count,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &derived, derived.count)
                }
            }
        }
        guard status == kCCSuccess else { throw MacServError("Couldn't make a key from the passphrase.") }
        defer { derived.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return SymmetricKey(data: derived)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "No random numbers")
        return Data(bytes)
    }

    // MARK: - Streams

    /// Encrypts `input` to `output` (made new, readable only by you).
    static func encrypt(_ input: URL, to output: URL, passphrase: String, iterations: UInt32 = defaultIterations,
                        chunkSize: Int = chunkSize, progress: (Double) -> Void = { _ in }) throws {
        try validate(passphrase: passphrase)
        let salt = randomBytes(16), prefix = randomBytes(8)
        let key = try key(passphrase: passphrase, salt: salt, iterations: iterations)
        var header = magic
        header.append(version)
        header.append(bigEndian: iterations)
        header.append(bigEndian: UInt32(chunkSize))
        header.append(salt)
        header.append(prefix)

        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw MacServError("Couldn't create \(output.path).")
        }
        let reader = try FileHandle(forReadingFrom: input)
        let writer = try FileHandle(forWritingTo: output)
        defer { try? reader.close(); try? writer.close() }
        let total = Double((try? FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int64) ?? 0)
        try writer.write(contentsOf: header)

        var counter: UInt32 = 0
        var done: Int64 = 0
        var chunk = try reader.read(upToCount: chunkSize) ?? Data()
        while true {
            let next = chunk.count == chunkSize ? (try reader.read(upToCount: chunkSize) ?? Data()) : Data()
            let isLast = next.isEmpty
            let sealed = try AES.GCM.seal(chunk, using: key, nonce: nonce(prefix, counter),
                                          authenticating: associatedData(header, counter, isLast))
            var record = Data([isLast ? 1 : 0])
            record.append(bigEndian: UInt32(sealed.ciphertext.count + sealed.tag.count))
            record.append(sealed.ciphertext)
            record.append(sealed.tag)
            try writer.write(contentsOf: record)
            done += Int64(chunk.count)
            if total > 0 { progress(Double(done) / total) }
            if isLast { break }
            guard counter < UInt32.max else { throw MacServError("The export is too big.") }
            counter += 1
            chunk = next
        }
    }

    /// Decrypts `input` to `output` (made new, readable only by you). Throws if the passphrase is
    /// wrong or the file was changed or cut short; `output` is then removed.
    static func decrypt(_ input: URL, to output: URL, passphrase: String, progress: (Double) -> Void = { _ in }) throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw MacServError("Couldn't create \(output.path).")
        }
        do {
            try decryptToCreated(input, output, passphrase: passphrase, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func decryptToCreated(_ input: URL, _ output: URL, passphrase: String, progress: (Double) -> Void) throws {
        let reader = try FileHandle(forReadingFrom: input)
        let writer = try FileHandle(forWritingTo: output)
        defer { try? reader.close(); try? writer.close() }
        let total = Double((try? FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int64) ?? 0)
        let notExport = MacServError("This isn't a MacServ export, or it's damaged.")

        let headerLength = magic.count + 1 + 4 + 4 + 16 + 8
        guard let header = try reader.read(upToCount: headerLength), header.count == headerLength,
              header.prefix(magic.count) == magic else { throw notExport }
        var position = magic.count
        guard header[header.startIndex + position] == version else {
            throw MacServError("This export was made by a newer MacServ. Update MacServ, then import it.")
        }
        position += 1
        let iterations = header.readUInt32(at: position); position += 4
        let chunkSize = Int(header.readUInt32(at: position)); position += 4
        let salt = header.subdata(in: header.startIndex + position ..< header.startIndex + position + 16); position += 16
        let prefix = header.subdata(in: header.startIndex + position ..< header.startIndex + position + 8)
        // Capped, so a made-up file can't keep the Mac busy for hours. (A low count only weakens
        // that file's own protection.)
        guard (1...10_000_000).contains(iterations), (1...(16 << 20)).contains(chunkSize) else { throw notExport }
        let key = try key(passphrase: passphrase, salt: salt, iterations: iterations)

        var counter: UInt32 = 0
        var read = Int64(headerLength)
        while true {
            guard let meta = try reader.read(upToCount: 5), meta.count == 5 else {
                throw MacServError("The export is incomplete: it was cut short.")
            }
            let isLast = meta[meta.startIndex] == 1
            let length = Int(meta.readUInt32(at: 1))
            guard length >= 16, length <= chunkSize + 16, let body = try reader.read(upToCount: length), body.count == length else {
                throw MacServError("The export is incomplete: it was cut short.")
            }
            let box: AES.GCM.SealedBox
            let plain: Data
            do {
                box = try AES.GCM.SealedBox(nonce: nonce(prefix, counter), ciphertext: body.prefix(length - 16), tag: body.suffix(16))
                plain = try AES.GCM.open(box, using: key, authenticating: associatedData(header, counter, isLast))
            } catch {
                throw counter == 0 ? MacServError("The passphrase is wrong (or the file was changed).")
                                   : MacServError("The export was changed or damaged after it was made.")
            }
            try writer.write(contentsOf: plain)
            read += Int64(5 + length)
            if total > 0 { progress(Double(read) / total) }
            if isLast { break }
            guard counter < UInt32.max else { throw notExport }
            counter += 1
        }
        if let extra = try reader.read(upToCount: 1), !extra.isEmpty { throw MacServError("The export has extra data after its end, so it isn't used.") }
    }

    private static func nonce(_ prefix: Data, _ counter: UInt32) throws -> AES.GCM.Nonce {
        var bytes = prefix
        bytes.append(bigEndian: counter)
        return try AES.GCM.Nonce(data: bytes)
    }

    private static func associatedData(_ header: Data, _ counter: UInt32, _ isLast: Bool) -> Data {
        var data = header
        data.append(bigEndian: counter)
        data.append(isLast ? 1 : 0)
        return data
    }
}

private extension Data {
    mutating func append(bigEndian value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func readUInt32(at offset: Int) -> UInt32 {
        let start = startIndex + offset
        return self[start ..< start + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
