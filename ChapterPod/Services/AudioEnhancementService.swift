#if os(macOS)
import Foundation
import AudioLevelerCore

enum AudioEnhancementStep: Equatable {
    case measuring
    case leveling
    case encoding

    var label: String {
        switch self {
        case .measuring: return "Measuring loudness"
        case .leveling: return "Reducing noise and leveling"
        case .encoding: return "Encoding MP3"
        }
    }
}

enum AudioEnhancementError: LocalizedError {
    case ffmpegMissing

    var errorDescription: String? {
        "Audio enhancement needs ffmpeg. Install it with Homebrew: brew install ffmpeg"
    }
}

/// Runs the Audio Leveler pipeline (RNNoise denoise, speechnorm speech
/// leveling, two-pass loudnorm to -16 LUFS / -1.5 dBTP) on an MP3 and
/// returns a new enhanced MP3 in the given directory. The caller owns
/// swapping the result into place; on any error nothing is replaced.
enum AudioEnhancementService {
    static var isAvailable: Bool { FFmpegLocator.locate() != nil }

    static func enhance(
        mp3 url: URL,
        workingDirectory: URL,
        quality: MP3Quality,
        progress: @escaping @Sendable (AudioEnhancementStep, Double) -> Void
    ) async throws -> URL {
        guard let paths = FFmpegLocator.locate() else {
            throw AudioEnhancementError.ffmpegMissing
        }
        let engine = LevelingEngine(paths: paths)
        let prober = AudioProber(paths: paths)
        let tempWAV = workingDirectory.appendingPathComponent("enhance-temp.wav")
        let tempMP3 = workingDirectory.appendingPathComponent("enhance-temp.mp3")
        defer { try? FileManager.default.removeItem(at: tempWAV) }
        try? FileManager.default.removeItem(at: tempMP3)

        progress(.measuring, 0)
        let info = try await prober.probe(url)
        let measured = try await engine.measureLeveled(of: url, denoise: true)

        progress(.leveling, 0)
        try await engine.process(url, info: info, measured: measured, denoise: true, to: tempWAV) { fraction in
            progress(.leveling, fraction)
        }

        progress(.encoding, 0)
        try await AudioConversionService.encodeToMP3(
            from: tempWAV, to: tempMP3, quality: quality
        ) { fraction in
            progress(.encoding, fraction)
        }
        return tempMP3
    }
}
#endif
