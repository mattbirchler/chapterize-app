#if os(macOS)
import Foundation

/// The RNNoise model bundled with the app, used by ffmpeg's arnndn filter
/// for speech noise reduction. "beguiling-drafter" from the rnnoise-models
/// collection, trained on voice recordings.
public enum RNNoiseModel {
    public static var bundledURL: URL? {
        Bundle.module.url(forResource: "bd", withExtension: "rnnn")
    }
}

/// Escapes a value for use inside an ffmpeg filtergraph option, e.g. the
/// arnndn model path. ffmpeg applies two levels of unescaping: one for the
/// option value, then one for the whole filtergraph, so special characters
/// need two rounds of backslash escaping (a literal ":" becomes "\\:").
public enum FilterEscaper {
    public static func escapeOptionValue(_ value: String) -> String {
        let optionSpecials: Set<Character> = ["\\", ":", "'"]
        let graphSpecials: Set<Character> = ["\\", "'", "[", "]", ",", ";"]
        let optionEscaped = escape(value, specials: optionSpecials)
        return escape(optionEscaped, specials: graphSpecials)
    }

    private static func escape(_ value: String, specials: Set<Character>) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count)
        for character in value {
            if specials.contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }
}
#endif
