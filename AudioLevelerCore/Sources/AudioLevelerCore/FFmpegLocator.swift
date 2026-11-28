#if os(macOS)
import Foundation

public enum FFmpegLocator {
    public struct Paths: Sendable, Equatable {
        public let ffmpeg: URL
        public let ffprobe: URL
    }

    public static var defaultSearchDirectories: [URL] {
        var dirs: [URL] = []
        // A bundled ffmpeg (added when the app is distributed) wins over Homebrew.
        if let aux = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg") {
            dirs.append(aux.deletingLastPathComponent())
        }
        dirs.append(URL(fileURLWithPath: "/opt/homebrew/bin"))
        dirs.append(URL(fileURLWithPath: "/usr/local/bin"))
        return dirs
    }

    public static func locate(searchDirectories: [URL]) -> Paths? {
        let fm = FileManager.default
        for dir in searchDirectories {
            let ffmpeg = dir.appendingPathComponent("ffmpeg")
            let ffprobe = dir.appendingPathComponent("ffprobe")
            if fm.isExecutableFile(atPath: ffmpeg.path), fm.isExecutableFile(atPath: ffprobe.path) {
                return Paths(ffmpeg: ffmpeg, ffprobe: ffprobe)
            }
        }
        return nil
    }

    public static func locate() -> Paths? {
        locate(searchDirectories: defaultSearchDirectories)
    }
}
#endif
