#if os(macOS)
import XCTest
@testable import AudioLevelerCore

final class FFmpegLocatorTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeExecutable(_ name: String, in dir: URL) throws {
        let url = dir.appendingPathComponent(name)
        try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testFindsBothBinariesInFirstMatchingDirectory() throws {
        try makeExecutable("ffmpeg", in: tempDir)
        try makeExecutable("ffprobe", in: tempDir)
        let paths = FFmpegLocator.locate(searchDirectories: [tempDir])
        XCTAssertEqual(paths?.ffmpeg.lastPathComponent, "ffmpeg")
        XCTAssertEqual(paths?.ffprobe.lastPathComponent, "ffprobe")
    }

    func testSkipsDirectoryMissingFfprobe() throws {
        let second = tempDir.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try makeExecutable("ffmpeg", in: tempDir) // no ffprobe here
        try makeExecutable("ffmpeg", in: second)
        try makeExecutable("ffprobe", in: second)
        let paths = FFmpegLocator.locate(searchDirectories: [tempDir, second])
        XCTAssertEqual(paths?.ffmpeg.deletingLastPathComponent().lastPathComponent, "second")
    }

    func testReturnsNilWhenNothingFound() {
        XCTAssertNil(FFmpegLocator.locate(searchDirectories: [tempDir]))
    }
}
#endif
