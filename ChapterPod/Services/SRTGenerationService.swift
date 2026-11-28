//
//  SRTGenerationService.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/3/26.
//

import Foundation
import Speech
import AVFoundation

/// Service for generating SRT subtitles using iOS 26's SpeechAnalyzer
@available(iOS 26.0, macOS 26.0, *)
enum SRTGenerationService {
    enum GenerationError: LocalizedError {
        case noAudioFile
        case transcriptionFailed(Error)
        case noTranscriptionResults
        case unsupportedDevice

        var errorDescription: String? {
            switch self {
            case .noAudioFile:
                return "No audio file available for transcription"
            case .transcriptionFailed(let error):
                return "Transcription failed: \(error.localizedDescription)"
            case .noTranscriptionResults:
                return "No transcription results were generated"
            case .unsupportedDevice:
                return "Speech transcription is not supported on this device"
            }
        }
    }

    /// Progress update during transcription
    struct TranscriptionProgress {
        let currentTime: TimeInterval
        let totalDuration: TimeInterval

        var fractionCompleted: Double {
            guard totalDuration > 0 else { return 0 }
            return min(currentTime / totalDuration, 1.0)
        }
    }

    /// Generates subtitles from an audio file using on-device speech recognition
    /// - Parameters:
    ///   - audioURL: URL to the audio file
    ///   - locale: Locale for transcription (defaults to system locale)
    ///   - progressHandler: Optional callback for progress updates
    /// - Returns: Array of Subtitle objects with timestamps
    static func generateSubtitles(
        from audioURL: URL,
        locale: Locale = .current,
        progressHandler: ((TranscriptionProgress) -> Void)? = nil
    ) async throws -> [Subtitle] {
        // Create transcriber with offline preset and audio time range attribute
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        // Create analyzer with the transcriber module
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // Collect transcription results
        var subtitles: [Subtitle] = []
        var lastEndTime: TimeInterval = 0

        // Start consuming results in a separate task
        let resultsTask = Task {
            var collectedSubtitles: [Subtitle] = []

            for try await result in transcriber.results {
                // Only process final results (they have accurate time ranges)
                guard result.isFinal else { continue }

                let text = String(result.text.characters)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

                // Extract time range from attributed string if available
                if let timeRange = extractTimeRange(from: result.text) {
                    let subtitle = Subtitle(
                        startTime: timeRange.lowerBound,
                        endTime: timeRange.upperBound,
                        text: text.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    collectedSubtitles.append(subtitle)
                    lastEndTime = timeRange.upperBound

                    // Report progress
                    progressHandler?(TranscriptionProgress(
                        currentTime: timeRange.upperBound,
                        totalDuration: 0 // Will be updated when we know total duration
                    ))
                }
            }

            return collectedSubtitles
        }

        // Process the audio file
        do {
            let audioFile = try AVAudioFile(forReading: audioURL)
            if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            }
        } catch {
            resultsTask.cancel()
            throw GenerationError.transcriptionFailed(error)
        }

        // Wait for results collection to complete
        subtitles = try await resultsTask.value

        guard !subtitles.isEmpty else {
            throw GenerationError.noTranscriptionResults
        }

        return subtitles.sorted { $0.startTime < $1.startTime }
    }

    /// Extracts audio time range from AttributedString
    private static func extractTimeRange(from text: AttributedString) -> ClosedRange<TimeInterval>? {
        // The audioTimeRange attribute contains the time range for the transcribed segment
        for run in text.runs {
            if let range = run.audioTimeRange {
                return range.start.seconds...range.end.seconds
            }
        }
        return nil
    }

    /// Saves subtitles to an SRT file
    /// - Parameters:
    ///   - subtitles: Array of subtitles to save
    ///   - url: Destination URL for the SRT file
    static func saveSRT(_ subtitles: [Subtitle], to url: URL) throws {
        let srtContent = subtitles.toSRTString()
        try srtContent.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Fallback for older OS versions

enum SRTGenerationServiceUnavailable {
    static var isAvailable: Bool {
        if #available(iOS 26.0, macOS 26.0, *) {
            return true
        }
        return false
    }

    static var unavailableMessage: String {
        "SRT generation requires iOS 26 or macOS 26 or later"
    }
}
