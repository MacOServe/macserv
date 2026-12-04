import Foundation

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Runs a command-line program asynchronously, optionally streaming its output line by line.
enum ProcessRunner {
    /// With a `timeout`, a program still running after that long is terminated and this throws,
    /// so a stuck program (such as a client waiting on a service that never answers) can't hang
    /// MacServ.
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]? = nil,
        input: Data? = nil,
        timeout: Duration? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        guard let timeout else {
            return try await runToCompletion(executable, arguments, environment: environment, input: input, onLine: onLine)
        }
        return try await withThrowingTaskGroup(of: ProcessResult?.self) { group in
            group.addTask {
                try await runToCompletion(executable, arguments, environment: environment, input: input, onLine: onLine)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            guard let first else {
                let name = (executable as NSString).lastPathComponent
                let command = ([name] + arguments.prefix(2)).joined(separator: " ")
                throw MacServError("“\(command)” didn't finish within \(timeout.components.seconds) seconds, so MacServ stopped waiting.")
            }
            return first
        }
    }

    /// Stops a process started directly with `Process`: sends `signal`, waits up to `grace`, then
    /// SIGKILL. Waits by polling rather than `waitUntilExit()`, which can block a concurrency
    /// thread indefinitely.
    static func stop(_ process: Process, signal: Int32 = SIGTERM, grace: Duration = .seconds(10)) async {
        guard process.processIdentifier > 0 else { return }
        if process.isRunning { kill(process.processIdentifier, signal) }
        let deadline = ContinuousClock.now + grace
        while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        while process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// The same for places that can't wait asynchronously (such as `defer`); polls briefly.
    static func stopBlocking(_ process: Process, signal: Int32 = SIGTERM, grace: TimeInterval = 10) {
        guard process.processIdentifier > 0 else { return }
        if process.isRunning { kill(process.processIdentifier, signal) }
        let deadline = Date().addingTimeInterval(grace)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        while process.isRunning { usleep(20_000) }
    }

    private static func runToCompletion(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]?,
        input: Data?,
        onLine: (@Sendable (String) -> Void)?
    ) async throws -> ProcessResult {
        let box = ProcessBox()
        let process = box.process
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // Secrets (such as passwords) go in through standard input, never the argument list,
        // which other processes on the Mac can see.
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice

        let stdoutCollector = OutputCollector(onLine: onLine)
        let stderrCollector = OutputCollector(onLine: onLine)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                stdoutCollector.attach(stdoutPipe.fileHandleForReading)
                stderrCollector.attach(stderrPipe.fileHandleForReading)
                box.process.terminationHandler = { finished in
                    let result = ProcessResult(
                        exitCode: finished.terminationStatus,
                        stdout: stdoutCollector.finish(),
                        stderr: stderrCollector.finish()
                    )
                    continuation.resume(returning: result)
                }
                do {
                    try box.process.run()
                    if let inputPipe, let input {
                        try inputPipe.fileHandleForWriting.write(contentsOf: input)
                        try inputPipe.fileHandleForWriting.close()
                    }
                } catch {
                    box.terminate()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            box.terminate()
        }
    }
}

/// Lets a `Process` cross into the cancellation handler.
private final class ProcessBox: @unchecked Sendable {
    let process = Process()

    /// SIGTERM, then SIGKILL if it's still running 5 seconds later (some programs ignore
    /// SIGTERM, and the caller's timeout must still end it).
    func terminate() {
        // Terminating a process that never launched raises an Objective-C exception.
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [process] in
            if process.isRunning, process.processIdentifier == pid { kill(pid, SIGKILL) }
        }
    }
}

/// Accumulates a pipe's output and hands complete lines to a callback as they arrive.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var text = Data()
    private var partialLine = Data()
    private let onLine: (@Sendable (String) -> Void)?
    private let reachedEnd = DispatchSemaphore(value: 0)

    init(onLine: (@Sendable (String) -> Void)?) {
        self.onLine = onLine
    }

    func attach(_ handle: FileHandle) {
        handle.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                reachedEnd.signal()
            } else {
                append(data)
            }
        }
    }

    private func append(_ data: Data) {
        var lines: [String] = []
        lock.lock()
        text.append(data)
        partialLine.append(data)
        while let newline = partialLine.firstIndex(of: 0x0A) {
            lines.append(String(decoding: partialLine[partialLine.startIndex..<newline], as: UTF8.self))
            partialLine.removeSubrange(partialLine.startIndex...newline)
        }
        lock.unlock()
        if let onLine { lines.forEach(onLine) }
    }

    /// Waits (briefly) for end-of-file, flushes any unterminated last line and returns everything read.
    func finish() -> String {
        // A grandchild process can keep the pipe open after the main process exits; don't wait forever.
        _ = reachedEnd.wait(timeout: .now() + 5)
        lock.lock()
        let remainder = partialLine
        partialLine = Data()
        let output = String(decoding: text, as: UTF8.self)
        lock.unlock()
        if !remainder.isEmpty { onLine?(String(decoding: remainder, as: UTF8.self)) }
        return output
    }
}
