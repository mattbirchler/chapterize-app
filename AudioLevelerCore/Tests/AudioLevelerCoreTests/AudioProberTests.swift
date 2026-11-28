#if os(macOS)
import XCTest
@testable import AudioLevelerCore

final class AudioProberTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/tmp/example.mp3")

    private func json(_ s: String) -> Data { Data(s.utf8) }

    func testArguments() {
        XCTAssertEqual(
            AudioProber.arguments(for: url),
            ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", "/tmp/example.mp3"])
    }

    func testParsesMP3WithCoverArt() throws {
        // MP3s with embedded art have a "video" stream flagged attached_pic; it must not
        // cause rejection, and must not be picked as the audio stream.
        let data = json("""
        {"streams": [
            {"codec_type": "audio", "codec_name": "mp3", "sample_rate": "44100",
             "channels": 2, "bit_rate": "128000"},
            {"codec_type": "video", "codec_name": "mjpeg", "disposition": {"attached_pic": 1}}
        ],
        "format": {"format_name": "mp3", "duration": "1800.5", "bit_rate": "129000"}}
        """)
        let info = try AudioProber.parse(data, url: url)
        XCTAssertEqual(info.codecName, "mp3")
        XCTAssertEqual(info.sampleRate, 44100)
        XCTAssertEqual(info.channels, 2)
        XCTAssertEqual(info.bitRate, 128000)
        XCTAssertEqual(info.duration, 1800.5, accuracy: 0.01)
    }

    func testFallsBackToFormatBitRate() throws {
        let data = json("""
        {"streams": [{"codec_type": "audio", "codec_name": "pcm_s16le",
                      "sample_rate": "48000", "channels": 1}],
         "format": {"format_name": "wav", "duration": "10.0", "bit_rate": "768000"}}
        """)
        let info = try AudioProber.parse(data, url: url)
        XCTAssertEqual(info.bitRate, 768000)
    }

    func testRejectsRealVideoFile() {
        let data = json("""
        {"streams": [
            {"codec_type": "video", "codec_name": "h264"},
            {"codec_type": "audio", "codec_name": "aac", "sample_rate": "48000", "channels": 2}
        ],
         "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2", "duration": "60.0"}}
        """)
        XCTAssertThrowsError(try AudioProber.parse(data, url: url)) { error in
            XCTAssertEqual(error as? ProbeError, .videoFile)
        }
    }

    func testRejectsFileWithNoAudioStream() {
        let data = json("""
        {"streams": [], "format": {"format_name": "png_pipe"}}
        """)
        XCTAssertThrowsError(try AudioProber.parse(data, url: url)) { error in
            XCTAssertEqual(error as? ProbeError, .notAudio)
        }
    }
}
#endif
