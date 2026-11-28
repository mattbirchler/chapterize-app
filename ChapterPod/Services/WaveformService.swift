//
//  WaveformService.swift
//  ChapterPod
//

import Foundation

/// Pure helpers for the Now Playing card's waveform scrubber
enum WaveformService {
    /// Number of bars the scrubber renders
    static let barCount = 300

    /// Downsamples raw RMS levels into `barCount` buckets by taking each
    /// bucket's maximum, re-normalized so the tallest bar is 1.0
    static func downsample(_ levels: [Float], to barCount: Int = WaveformService.barCount) -> [Float] {
        guard !levels.isEmpty, barCount > 0 else { return [] }
        guard levels.count > barCount else { return normalize(levels) }

        var bars: [Float] = []
        bars.reserveCapacity(barCount)
        for i in 0..<barCount {
            let start = i * levels.count / barCount
            let end = max(start + 1, (i + 1) * levels.count / barCount)
            bars.append(levels[start..<min(end, levels.count)].max() ?? 0)
        }
        return normalize(bars)
    }

    /// Returns the start time of the chapter within `threshold` seconds of
    /// `time`, or `time` unchanged when none is close enough
    static func snappedTime(_ time: TimeInterval, chapters: [Chapter], threshold: TimeInterval) -> TimeInterval {
        guard threshold > 0,
              let nearest = chapters.min(by: { abs($0.startTime - time) < abs($1.startTime - time) }),
              abs(nearest.startTime - time) <= threshold else {
            return time
        }
        return nearest.startTime
    }

    private static func normalize(_ levels: [Float]) -> [Float] {
        guard let peak = levels.max(), peak > 0 else { return levels }
        return levels.map { $0 / peak }
    }
}
