#if os(macOS)
import Foundation

public enum LoudnormParseError: Error {
    case jsonBlockNotFound
    case missingField(String)
}

public struct LoudnessMeasurement: Equatable, Sendable {
    public let inputI: Double
    public let inputTP: Double
    public let inputLRA: Double
    public let inputThresh: Double
    public let targetOffset: Double

    /// loudnorm prints its measurement JSON to stderr as the last `{...}` block.
    /// The values are JSON *strings* (e.g. "input_i" : "-27.61"), hence the
    /// String-to-Double conversion.
    public static func parse(fromStderr stderr: String) throws -> LoudnessMeasurement {
        guard let open = stderr.range(of: "{", options: .backwards),
              let close = stderr.range(of: "}", options: .backwards),
              open.lowerBound < close.lowerBound else {
            throw LoudnormParseError.jsonBlockNotFound
        }
        let jsonString = String(stderr[open.lowerBound..<close.upperBound])
        guard let object = try? JSONSerialization.jsonObject(with: Data(jsonString.utf8)) as? [String: Any] else {
            throw LoudnormParseError.jsonBlockNotFound
        }
        func field(_ name: String) throws -> Double {
            guard let value = (object[name] as? String).flatMap(Double.init) else {
                throw LoudnormParseError.missingField(name)
            }
            return value
        }
        return LoudnessMeasurement(
            inputI: try field("input_i"),
            inputTP: try field("input_tp"),
            inputLRA: try field("input_lra"),
            inputThresh: try field("input_thresh"),
            targetOffset: try field("target_offset"))
    }
}
#endif
