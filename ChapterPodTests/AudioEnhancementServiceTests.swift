#if os(macOS)
import XCTest
import AVFoundation
@testable import Chapterize

final class AudioEnhancementServiceTests: XCTestCase {
    /// Runs the real ffmpeg pipeline end to end on a generated quiet MP3.
    func testEnhanceProducesReplacementMP3() async throws {
        guard AudioEnhancementService.isAvailable else { throw XCTSkip("ffmpeg not installed") }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("enhance-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Generate a 4 second quiet tone MP3 with ffmpeg itself.
        let input = dir.appendingPathComponent("quiet.mp3")
        let ffmpeg = Process()
        ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        if !FileManager.default.fileExists(atPath: "/opt/homebrew/bin/ffmpeg") {
            ffmpeg.executableURL = URL(fileURLWithPath: "/usr/local/bin/ffmpeg")
        }
        ffmpeg.arguments = ["-hide_banner", "-nostdin", "-y",
                            "-f", "lavfi", "-i", "sine=frequency=220:duration=4",
                            "-af", "volume=0.05", "-ar", "44100",
                            "-c:a", "libmp3lame", "-b:a", "128k", input.path]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        XCTAssertEqual(ffmpeg.terminationStatus, 0)

        let output = try await AudioEnhancementService.enhance(
            mp3: input, workingDirectory: dir, quality: .standard, progress: { _, _ in })

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertNotEqual(output, input)
        let inSize = try FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int ?? 0
        let outSize = try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(outSize, inSize / 4, "output should be a real MP3, not a stub")
        let duration = AVURLAsset(url: output).duration.seconds
        XCTAssertEqual(duration, 4.0, accuracy: 0.5)
    }
}
#endif
