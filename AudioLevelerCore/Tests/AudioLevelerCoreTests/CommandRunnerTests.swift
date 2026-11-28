#if os(macOS)
import XCTest
@testable import AudioLevelerCore

final class CommandRunnerTests: XCTestCase {
    func testCapturesStdoutAndExitCode() async throws {
        let result = try await CommandRunner.run(
            URL(fileURLWithPath: "/bin/echo"), arguments: ["hello"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(String(data: result.stdout, encoding: .utf8), "hello\n")
    }

    func testCapturesStderrAndNonZeroExit() async throws {
        let result = try await CommandRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo oops 1>&2; exit 3"])
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertTrue(result.stderr.contains("oops"))
    }

    func testStreamsStdoutLines() async throws {
        let collected = LineCollector()
        _ = try await CommandRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo one; echo two"],
            stdoutLine: { line in collected.append(line) })
        XCTAssertEqual(collected.lines, ["one", "two"])
    }

    func testCancellationTerminatesProcess() async throws {
        let task = Task {
            try await CommandRunner.run(
                URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        let result = try? await task.value
        // Either the run threw CancellationError or the process died from SIGTERM.
        if let result { XCTAssertNotEqual(result.exitCode, 0) }
    }

    func testChunkOrderingIntegrity() async throws {
        // Stress test: generate 200000 lines and verify ordering is preserved.
        // This test would fail if chunks were reordered by concurrent readers.
        let collected = LineCollector()
        let result = try await CommandRunner.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "seq 1 200000"],
            stdoutLine: { line in collected.append(line) })

        XCTAssertEqual(result.exitCode, 0)
        let lines = collected.lines
        XCTAssertEqual(lines.count, 200000)

        // Verify first and last lines are correct
        if lines.count > 0 {
            XCTAssertEqual(lines[0], "1")
            XCTAssertEqual(lines[lines.count - 1], "200000")
        }

        // Spot-check that lines are in sequential order
        // (a few random spots to catch out-of-order chunks)
        if lines.count >= 100000 {
            XCTAssertEqual(lines[50000], "50001")
            XCTAssertEqual(lines[100000], "100001")
            XCTAssertEqual(lines[150000], "150001")
        }
    }

    func testAlreadyCancelledTaskThrowsCancellationErrorWithoutCrashing() async throws {
        // If the surrounding Task is already cancelled when run() is entered,
        // withTaskCancellationHandler's onCancel handler fires immediately.
        // Before the fix, onCancel unconditionally called process.terminate()
        // on a Process that had never been launched, raising
        // NSInvalidArgumentException and crashing. run() must instead bail
        // out via Task.checkCancellation() before touching the process, and
        // must never call terminate() on an unlaunched process.
        //
        // A gate ensures the task's body only calls CommandRunner.run() after
        // task.cancel() has definitely taken effect, so this is deterministic
        // rather than racing cancellation against process launch.
        let gate = CancellationGate()
        let task = Task {
            await gate.wait()
            return try await CommandRunner.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        }
        task.cancel()
        await gate.open()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected: run() bailed out via Task.checkCancellation() before
            // launching the process, so onCancel had nothing to terminate.
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testLaunchFailureThrowsAndCleansUp() async throws {
        // Test that a nonexistent executable throws promptly without hanging.
        // This verifies that pipes are closed on launch failure,
        // preventing reader threads from blocking indefinitely.
        let nonexistentPath = "/nonexistent/binary-\(UUID().uuidString)"

        do {
            _ = try await CommandRunner.run(
                URL(fileURLWithPath: nonexistentPath), arguments: [])
            XCTFail("Expected CommandRunner to throw for nonexistent executable")
        } catch {
            // Expected: process.run() threw as expected
            // (we don't need to check error type; the throw itself is the verification)
        }
    }
}

/// Thread-safe accumulator for streamed lines.
final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ line: String) { lock.lock(); storage.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Lets a test hold a task's body paused until it has verified some prior
/// synchronous step (like `task.cancel()`) has already taken effect.
actor CancellationGate {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
#endif
