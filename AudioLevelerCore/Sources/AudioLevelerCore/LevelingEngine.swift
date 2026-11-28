#if os(macOS)
import Foundation
import os

public struct LevelingSettings: Sendable {
    public var targetI: Double = -16
    public var targetTP: Double = -1.5
    public var targetLRA: Double = 11
    /// Levelator-style dynamic speech leveling. Tunable by ear; see spec.
    public var speechnormFilter: String = "speechnorm=e=6.25:r=0.0001:l=1"
    /// RNNoise model for the arnndn denoise stage; nil disables denoising
    /// entirely regardless of the per-call flag.
    public var denoiseModelURL: URL? = RNNoiseModel.bundledURL
    public init() {}

    var loudnormTargets: String {
        String(format: "loudnorm=I=%.1f:TP=%.1f:LRA=%.1f", locale: Locale(identifier: "en_US_POSIX"), targetI, targetTP, targetLRA)
    }

    /// The denoise + speech-leveling part of the chain. Denoising runs first
    /// so the room noise is removed before speechnorm boosts quiet passages.
    func levelingChain(denoise: Bool) -> String {
        guard denoise, let denoiseModelURL else { return speechnormFilter }
        let model = FilterEscaper.escapeOptionValue(denoiseModelURL.path)
        return "arnndn=m=" + model + "," + speechnormFilter
    }
}

public enum EngineError: Error {
    case ffmpegFailed(String)
}

public enum ProgressParser {
    /// Parses lines from `ffmpeg -progress pipe:1`, e.g. "out_time_us=744000000".
    public static func seconds(fromProgressLine line: String) -> Double? {
        guard line.hasPrefix("out_time_us=") else { return nil }
        guard let micros = Double(line.dropFirst("out_time_us=".count)) else { return nil }
        return micros / 1_000_000
    }
}

public struct LevelingEngine: Sendable {
    let paths: FFmpegLocator.Paths
    let settings: LevelingSettings

    public init(paths: FFmpegLocator.Paths, settings: LevelingSettings = .init()) {
        self.paths = paths
        self.settings = settings
    }

    public static func measureArguments(input: URL, filter: String) -> [String] {
        ["-hide_banner", "-nostdin", "-i", input.path, "-af", filter, "-f", "null", "-"]
    }

    public static func processArguments(
        input: URL, info: AudioFileInfo, measured: LoudnessMeasurement,
        settings: LevelingSettings, denoise: Bool, output: URL
    ) -> [String] {
        let loudnorm = settings.loudnormTargets + String(
            format: ":measured_I=%.2f:measured_TP=%.2f:measured_LRA=%.2f:measured_thresh=%.2f:offset=%.2f:linear=true",
            locale: Locale(identifier: "en_US_POSIX"),
            measured.inputI, measured.inputTP, measured.inputLRA,
            measured.inputThresh, measured.targetOffset)
        return [
            "-hide_banner", "-nostdin", "-y", "-i", input.path,
            "-af", settings.levelingChain(denoise: denoise) + "," + loudnorm,
            // loudnorm internally upsamples to 192 kHz; bring it back to the source rate.
            "-ar", "\(info.sampleRate)", "-c:a", "pcm_s24le",
            "-progress", "pipe:1", "-nostats",
            output.path,
        ]
    }

    /// Loudness of the file as-is (for the before/after readout).
    public func measureOriginal(of url: URL) async throws -> LoudnessMeasurement {
        try await measure(url: url, filter: settings.loudnormTargets + ":print_format=json")
    }

    /// Loudness after denoising and speech leveling; this is what the process
    /// pass needs as its measured_* input, because loudnorm sees the signal
    /// after the rest of the chain. The chain here must exactly match the one
    /// used in process().
    public func measureLeveled(of url: URL, denoise: Bool) async throws -> LoudnessMeasurement {
        try await measure(
            url: url,
            filter: settings.levelingChain(denoise: denoise) + "," + settings.loudnormTargets + ":print_format=json")
    }

    private func measure(url: URL, filter: String) async throws -> LoudnessMeasurement {
        let result = try await CommandRunner.run(
            paths.ffmpeg, arguments: Self.measureArguments(input: url, filter: filter))
        try Task.checkCancellation()
        guard result.exitCode == 0 else {
            throw EngineError.ffmpegFailed(String(result.stderr.suffix(800)))
        }
        let measurement = try LoudnessMeasurement.parse(fromStderr: result.stderr)
        PipelineLog.pipeline.info(
            "Measured \(url.lastPathComponent, privacy: .public): \(measurement.inputI, format: .fixed(precision: 1)) LUFS, peak \(measurement.inputTP, format: .fixed(precision: 1)) dBTP, LRA \(measurement.inputLRA, format: .fixed(precision: 1))")
        return measurement
    }

    public func process(
        _ url: URL, info: AudioFileInfo, measured: LoudnessMeasurement, denoise: Bool,
        to output: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let duration = max(info.duration, 0.001)
        let result = try await CommandRunner.run(
            paths.ffmpeg,
            arguments: Self.processArguments(
                input: url, info: info, measured: measured, settings: settings,
                denoise: denoise, output: output),
            stdoutLine: { line in
                if let seconds = ProgressParser.seconds(fromProgressLine: line) {
                    progress(max(min(seconds / duration, 1.0), 0.0))
                }
            })
        try Task.checkCancellation()
        guard result.exitCode == 0 else {
            throw EngineError.ffmpegFailed(String(result.stderr.suffix(800)))
        }
    }
}
#endif
