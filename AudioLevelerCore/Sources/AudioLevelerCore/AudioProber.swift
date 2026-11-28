#if os(macOS)
import Foundation

public struct AudioFileInfo: Equatable, Sendable {
    public let url: URL
    public let codecName: String
    public let sampleRate: Int
    public let channels: Int
    public let bitRate: Int?
    public let duration: Double
}

public enum ProbeError: Error, Equatable {
    case notAudio
    case videoFile
    case ffprobeFailed(String)
}

public struct AudioProber: Sendable {
    let paths: FFmpegLocator.Paths

    public init(paths: FFmpegLocator.Paths) {
        self.paths = paths
    }

    public static func arguments(for url: URL) -> [String] {
        ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path]
    }

    public static func parse(_ json: Data, url: URL) throws -> AudioFileInfo {
        struct Probe: Decodable {
            struct Stream: Decodable {
                let codec_type: String?
                let codec_name: String?
                let sample_rate: String?
                let channels: Int?
                let bit_rate: String?
                let disposition: [String: Int]?
            }
            struct Format: Decodable {
                let duration: String?
                let bit_rate: String?
            }
            let streams: [Stream]?
            let format: Format?
        }
        let probe = try JSONDecoder().decode(Probe.self, from: json)
        let streams = probe.streams ?? []

        let hasRealVideo = streams.contains {
            $0.codec_type == "video" && ($0.disposition?["attached_pic"] ?? 0) != 1
        }
        guard let audio = streams.first(where: { $0.codec_type == "audio" }) else {
            throw ProbeError.notAudio
        }
        if hasRealVideo { throw ProbeError.videoFile }

        return AudioFileInfo(
            url: url,
            codecName: audio.codec_name ?? "unknown",
            sampleRate: audio.sample_rate.flatMap(Int.init) ?? 44100,
            channels: audio.channels ?? 2,
            bitRate: (audio.bit_rate ?? probe.format?.bit_rate).flatMap(Int.init),
            duration: probe.format?.duration.flatMap(Double.init) ?? 0)
    }

    public func probe(_ url: URL) async throws -> AudioFileInfo {
        let result = try await CommandRunner.run(paths.ffprobe, arguments: Self.arguments(for: url))
        try Task.checkCancellation()
        guard result.exitCode == 0 else {
            throw ProbeError.ffprobeFailed(String(result.stderr.suffix(500)))
        }
        return try Self.parse(result.stdout, url: url)
    }
}
#endif
