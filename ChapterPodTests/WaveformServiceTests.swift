//
//  WaveformServiceTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct WaveformServiceTests {

    // MARK: - Downsampling

    @Test func downsampleEmptyInput() {
        #expect(WaveformService.downsample([], to: 300).isEmpty)
    }

    @Test func downsampleProducesRequestedBarCount() {
        let levels = (0..<7200).map { Float($0 % 100) / 100 }
        #expect(WaveformService.downsample(levels, to: 300).count == 300)
    }

    @Test func downsampleTakesBucketMaxima() {
        // 4 buckets of 2: maxima are 0.5, 1.0, 0.25, 0.75; normalized by peak 1.0
        let levels: [Float] = [0.5, 0.1, 1.0, 0.2, 0.25, 0.1, 0.75, 0.3]
        let bars = WaveformService.downsample(levels, to: 4)
        #expect(bars == [0.5, 1.0, 0.25, 0.75])
    }

    @Test func downsampleNormalizesToPeak() {
        let bars = WaveformService.downsample([0.2, 0.4], to: 2)
        #expect(bars == [0.5, 1.0])
    }

    @Test func downsampleShorterThanBarCountKeepsAllLevels() {
        let bars = WaveformService.downsample([0.1, 0.2], to: 300)
        #expect(bars.count == 2)
    }

    // MARK: - Snap to chapter

    @Test func snapsToNearbyChapterStart() {
        let chapters = [Chapter(startTime: 120, title: "A"), Chapter(startTime: 300, title: "B")]
        #expect(WaveformService.snappedTime(118, chapters: chapters, threshold: 5) == 120)
    }

    @Test func doesNotSnapBeyondThreshold() {
        let chapters = [Chapter(startTime: 120, title: "A")]
        #expect(WaveformService.snappedTime(110, chapters: chapters, threshold: 5) == 110)
    }

    @Test func snapsToNearestOfSeveralChapters() {
        let chapters = [Chapter(startTime: 100, title: "A"), Chapter(startTime: 108, title: "B")]
        #expect(WaveformService.snappedTime(105, chapters: chapters, threshold: 10) == 108)
    }

    @Test func noChaptersReturnsTimeUnchanged() {
        #expect(WaveformService.snappedTime(42, chapters: [], threshold: 5) == 42)
    }
}
