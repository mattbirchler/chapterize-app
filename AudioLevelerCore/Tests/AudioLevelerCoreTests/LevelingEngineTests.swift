#if os(macOS)
import XCTest
@testable import AudioLevelerCore

final class LevelingEngineTests: XCTestCase {
    private let input = URL(fileURLWithPath: "/tmp/in.mp3")
    private let output = URL(fileURLWithPath: "/tmp/out.wav")
    private let settings = LevelingSettings()

    func testMeasureArgumentsUseNullOutput() {
        let args = LevelingEngine.measureArguments(
            input: input, filter: "loudnorm=I=-16.0:TP=-1.5:LRA=11.0:print_format=json")
        XCTAssertEqual(args, [
            "-hide_banner", "-nostdin", "-i", "/tmp/in.mp3",
            "-af", "loudnorm=I=-16.0:TP=-1.5:LRA=11.0:print_format=json",
            "-f", "null", "-",
        ])
    }

    func testProcessArgumentsIncludeMeasuredValuesAndLinearMode() {
        let info = AudioFileInfo(url: input, codecName: "mp3", sampleRate: 44100,
                                 channels: 2, bitRate: 128000, duration: 60)
        let measured = LoudnessMeasurement(
            inputI: -27.61, inputTP: -9.22, inputLRA: 6.8,
            inputThresh: -38.13, targetOffset: 0.05)
        let args = LevelingEngine.processArguments(
            input: input, info: info, measured: measured, settings: settings,
            denoise: false, output: output)
        let filter = "speechnorm=e=6.25:r=0.0001:l=1,"
            + "loudnorm=I=-16.0:TP=-1.5:LRA=11.0:"
            + "measured_I=-27.61:measured_TP=-9.22:measured_LRA=6.80:"
            + "measured_thresh=-38.13:offset=0.05:linear=true"
        XCTAssertEqual(args, [
            "-hide_banner", "-nostdin", "-y", "-i", "/tmp/in.mp3",
            "-af", filter,
            "-ar", "44100", "-c:a", "pcm_s24le",
            "-progress", "pipe:1", "-nostats",
            "/tmp/out.wav",
        ])
    }

    func testLevelingChainPrependsDenoiseWhenEnabled() {
        var custom = settings
        custom.denoiseModelURL = URL(fileURLWithPath: "/models/bd.rnnn")
        XCTAssertEqual(
            custom.levelingChain(denoise: true),
            "arnndn=m=/models/bd.rnnn,speechnorm=e=6.25:r=0.0001:l=1")
        XCTAssertEqual(custom.levelingChain(denoise: false), "speechnorm=e=6.25:r=0.0001:l=1")
    }

    func testLevelingChainSkipsDenoiseWithoutModel() {
        var custom = settings
        custom.denoiseModelURL = nil
        XCTAssertEqual(custom.levelingChain(denoise: true), "speechnorm=e=6.25:r=0.0001:l=1")
    }

    func testBundledRNNoiseModelExists() throws {
        let url = try XCTUnwrap(RNNoiseModel.bundledURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testFilterEscaperDoubleEscapesFiltergraphSpecials() {
        // Plain paths pass through untouched.
        XCTAssertEqual(FilterEscaper.escapeOptionValue("/tmp/bd.rnnn"), "/tmp/bd.rnnn")
        XCTAssertEqual(FilterEscaper.escapeOptionValue("/tmp/My Models/bd.rnnn"), "/tmp/My Models/bd.rnnn")
        // A colon is special at the option level, then its escape backslash is
        // itself escaped at the graph level: ":" -> "\:" -> "\\:".
        XCTAssertEqual(FilterEscaper.escapeOptionValue("a:b"), "a\\\\:b")
        // A comma is only special at the graph level.
        XCTAssertEqual(FilterEscaper.escapeOptionValue("a,b"), "a\\,b")
        // A quote is special at both levels: "'" -> "\'" -> "\\\'".
        XCTAssertEqual(FilterEscaper.escapeOptionValue("a'b"), "a\\\\\\'b")
    }

    func testProgressParserReadsOutTimeMicroseconds() {
        XCTAssertEqual(ProgressParser.seconds(fromProgressLine: "out_time_us=744000000"), 744.0)
        XCTAssertNil(ProgressParser.seconds(fromProgressLine: "speed=142x"))
        XCTAssertNil(ProgressParser.seconds(fromProgressLine: "out_time_us=N/A"))
    }
}
#endif
