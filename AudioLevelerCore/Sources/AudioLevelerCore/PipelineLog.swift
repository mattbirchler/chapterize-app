#if os(macOS)
import Foundation
import os

/// Shared loggers for the leveling pipeline. Visible in Xcode's console and
/// Console.app under the app's bundle identifier.
public enum PipelineLog {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "AudioLevelerCore"

    /// High-level pipeline steps: probe, analyze, level, waveforms, export.
    public static let pipeline = Logger(subsystem: subsystem, category: "pipeline")
    /// Every ffmpeg/ffprobe subprocess: full command line, duration, exit code.
    public static let subprocess = Logger(subsystem: subsystem, category: "subprocess")
}
#endif
