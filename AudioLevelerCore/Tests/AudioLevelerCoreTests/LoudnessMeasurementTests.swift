#if os(macOS)
import XCTest
@testable import AudioLevelerCore

final class LoudnessMeasurementTests: XCTestCase {
    func testParsesLoudnormJSONFromStderrTail() throws {
        // Real ffmpeg stderr: banner noise, then the loudnorm JSON block at the end.
        let stderr = """
        size=N/A time=00:30:00.00 bitrate=N/A speed= 142x
        [Parsed_loudnorm_1 @ 0x600002f0]
        {
        \t"input_i" : "-27.61",
        \t"input_tp" : "-9.22",
        \t"input_lra" : "6.80",
        \t"input_thresh" : "-38.13",
        \t"output_i" : "-16.05",
        \t"output_tp" : "-1.50",
        \t"output_lra" : "5.90",
        \t"output_thresh" : "-26.53",
        \t"normalization_type" : "dynamic",
        \t"target_offset" : "0.05"
        }
        """
        let m = try LoudnessMeasurement.parse(fromStderr: stderr)
        XCTAssertEqual(m.inputI, -27.61, accuracy: 0.001)
        XCTAssertEqual(m.inputTP, -9.22, accuracy: 0.001)
        XCTAssertEqual(m.inputLRA, 6.80, accuracy: 0.001)
        XCTAssertEqual(m.inputThresh, -38.13, accuracy: 0.001)
        XCTAssertEqual(m.targetOffset, 0.05, accuracy: 0.001)
    }

    func testThrowsWhenNoJSONBlock() {
        XCTAssertThrowsError(try LoudnessMeasurement.parse(fromStderr: "no json here"))
    }
}
#endif
