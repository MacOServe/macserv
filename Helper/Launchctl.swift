import Foundation

/// Thin wrapper around /bin/launchctl for jobs in the system domain.
enum Launchctl {
    struct Result {
        let status: Int32
        let output: String
    }

    static func run(_ arguments: [String]) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return Result(status: -1, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    private static func target(_ label: String) -> String { "system/\(label)" }

    private static func check(_ arguments: [String]) throws {
        let result = run(arguments)
        guard result.status == 0 else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MacServError("launchctl \(arguments.joined(separator: " ")) failed (\(result.status)): \(detail)")
        }
    }

    static func printService(_ label: String) -> Result { run(["print", target(label)]) }
    static func isLoaded(_ label: String) -> Bool { printService(label).status == 0 }

    static func bootstrap(plistPath: String) throws { try check(["bootstrap", "system", plistPath]) }
    static func bootout(_ label: String) throws { try check(["bootout", target(label)]) }
    static func enable(_ label: String) throws { try check(["enable", target(label)]) }
    static func disable(_ label: String) throws { try check(["disable", target(label)]) }
    static func kickstart(_ label: String) throws { try check(["kickstart", target(label)]) }
    static func kill(_ signal: Int32, _ label: String) throws { try check(["kill", String(signal), target(label)]) }

    /// `bootout` can return while launchd is still taking the job down (a program such as
    /// MariaDB takes a moment to stop), and bootstrapping it again before then fails with
    /// error 5. So wait until it has really gone.
    static func bootoutAndWait(_ label: String, timeout: TimeInterval = 30) throws {
        let result = run(["bootout", target(label)])
        let deadline = Date().addingTimeInterval(timeout)
        while isLoaded(label) {
            guard Date() < deadline else {
                let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                throw MacServError("\(label) didn't stop within \(Int(timeout)) seconds. \(detail)")
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Bootstraps, retrying while launchd finishes with a previous instance. If the job turns
    /// out to be loaded already, that's success.
    static func bootstrapReliably(plistPath: String, label: String, attempts: Int = 8) throws {
        var last = Result(status: 0, output: "")
        for attempt in 0..<attempts {
            last = run(["bootstrap", "system", plistPath])
            if last.status == 0 || isLoaded(label) { return }
            if attempt < attempts - 1 { Thread.sleep(forTimeInterval: 1) }
        }
        throw MacServError("launchctl bootstrap system \(plistPath) failed (\(last.status)): \(last.output.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}
