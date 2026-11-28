#if os(macOS)
import Foundation
import os

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: String
}

public enum CommandRunner {
    /// Runs a subprocess, capturing stdout and stderr. Never throws on a
    /// non-zero exit; callers check `exitCode`. Throws only if the process
    /// cannot launch. Cancelling the surrounding Task sends SIGTERM.
    public static func run(
        _ executable: URL,
        arguments: [String],
        stdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try Task.checkCancellation()
        let commandLine = "\(executable.lastPathComponent) \(arguments.joined(separator: " "))"
        PipelineLog.subprocess.info("Launching: \(commandLine, privacy: .public)")
        let startTime = Date()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = OutputCollector(stdoutLine: stdoutLine)
        let readerGroup = DispatchGroup()

        // Start dedicated stdout reader
        readerGroup.enter()
        DispatchQueue.global().async {
            defer { readerGroup.leave() }
            while true {
                let data = outPipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                collector.appendStdout(data)
            }
        }

        // Start dedicated stderr reader
        readerGroup.enter()
        DispatchQueue.global().async {
            defer { readerGroup.leave() }
            while true {
                let data = errPipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                collector.appendStderr(data)
            }
        }

        let launchState = LaunchState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { finished in
                    // Wait for all readers to finish on a background queue,
                    // never blocking the caller's task.
                    DispatchQueue.global().async {
                        readerGroup.wait()
                        let result = collector.result(exitCode: finished.terminationStatus)
                        let elapsed = String(format: "%.2f", Date().timeIntervalSince(startTime))
                        if result.exitCode == 0 {
                            PipelineLog.subprocess.info(
                                "Finished in \(elapsed, privacy: .public)s: \(executable.lastPathComponent, privacy: .public)")
                        } else {
                            PipelineLog.subprocess.error(
                                "Exit \(result.exitCode) after \(elapsed, privacy: .public)s: \(commandLine, privacy: .public) | stderr tail: \(String(result.stderr.suffix(400)), privacy: .public)")
                        }
                        continuation.resume(returning: result)
                    }
                }
                do {
                    try process.run()
                    launchState.markLaunched()
                } catch {
                    // Close pipe write ends so readers see EOF and exit
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            // Only terminate a process that actually launched; calling
            // terminate() on an unlaunched Process raises NSInvalidArgumentException.
            if launchState.isLaunched {
                process.terminate()
            }
        }
    }
}

/// Thread-safe flag recording whether `process.run()` succeeded, so the
/// cancellation handler knows whether it's safe to call `terminate()`.
private final class LaunchState: @unchecked Sendable {
    private let lock = NSLock()
    private var launched = false

    func markLaunched() {
        lock.lock(); launched = true; lock.unlock()
    }

    var isLaunched: Bool {
        lock.lock(); defer { lock.unlock() }; return launched
    }
}

/// Accumulates pipe output from dedicated background readers.
/// Thread-safe: each append call acquires a lock, emits lines outside the lock.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var lineRemainder = Data()
    private let stdoutLine: (@Sendable (String) -> Void)?

    init(stdoutLine: (@Sendable (String) -> Void)?) {
        self.stdoutLine = stdoutLine
    }

    func appendStdout(_ data: Data) {
        var linesToEmit: [String] = []
        lock.lock()
        stdout.append(data)
        if stdoutLine != nil {
            lineRemainder.append(data)
            while let newline = lineRemainder.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = lineRemainder.subdata(in: lineRemainder.startIndex..<newline)
                lineRemainder.removeSubrange(lineRemainder.startIndex...newline)
                if let line = String(data: lineData, encoding: .utf8) {
                    linesToEmit.append(line)
                }
            }
        }
        lock.unlock()
        // Emit outside the lock so a slow callback cannot block the other pipe.
        for line in linesToEmit { stdoutLine?(line) }
    }

    func appendStderr(_ data: Data) {
        lock.lock(); stderr.append(data); lock.unlock()
    }

    func result(exitCode: Int32) -> ProcessResult {
        lock.lock(); defer { lock.unlock() }
        return ProcessResult(
            exitCode: exitCode,
            stdout: stdout,
            stderr: String(data: stderr, encoding: .utf8) ?? "")
    }
}
#endif
