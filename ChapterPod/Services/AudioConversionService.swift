//
//  AudioConversionService.swift
//  ChapterPod
//
//  Created by Claude on 1/9/26.
//

import Foundation
import AVFoundation
import FlameEncoder

enum AudioConversionError: LocalizedError {
    case unsupportedFormat(String)
    case conversionFailed(String)
    case fileNotFound
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Unsupported audio format: .\(ext)"
        case .conversionFailed(let reason):
            return "Audio conversion failed: \(reason)"
        case .fileNotFound:
            return "Audio file not found"
        case .exportFailed(let reason):
            return "Failed to export audio: \(reason)"
        }
    }
}

enum AudioFormat {
    case mp3
    case m4a
    case aiff
    case wav
    case unknown(String)

    init(from url: URL) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp3":
            self = .mp3
        case "m4a", "mp4", "m4b", "m4p":
            self = .m4a
        case "aif", "aiff":
            self = .aiff
        case "wav", "wave":
            self = .wav
        default:
            self = .unknown(ext)
        }
    }

    var needsConversion: Bool {
        switch self {
        case .mp3:
            return false
        case .m4a, .aiff, .wav:
            return true
        case .unknown:
            return true
        }
    }

    /// Whether this format can be handed straight to the MP3 encoder (WAV/AIFF only)
    var isLAMECompatible: Bool {
        switch self {
        case .wav, .aiff:
            return true
        default:
            return false
        }
    }
}

class AudioConversionService {

    /// Supported file extensions for import
    static let supportedExtensions: Set<String> = ["mp3", "m4a", "mp4", "m4b", "aif", "aiff", "wav", "wave"]

    /// Check if a file extension is supported
    static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Read basic metadata from any supported audio file
    /// This is fast and doesn't require conversion
    static func readMetadata(from url: URL) async throws -> (duration: TimeInterval, title: String, chapters: [Chapter]) {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds

        // Try to get title from metadata
        var title = url.deletingPathExtension().lastPathComponent

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                if item.commonKey == .commonKeyTitle,
                   let titleValue = try? await item.load(.stringValue) {
                    title = titleValue
                    break
                }
            }
        }

        // Try to read chapters from the audio file
        var chapters: [Chapter] = []

        // For AIFF/WAV files, try to read markers from the file first (e.g., Logic Pro exports)
        let format = AudioFormat(from: url)
        switch format {
        case .aiff:
            chapters = AIFFMarkerService.readMarkers(from: url)
        case .wav:
            chapters = WAVMarkerService.readMarkers(from: url)
        default:
            break
        }

        // If no AIFF markers found, try AVFoundation chapter metadata (works for M4A, MP4, etc.)
        if chapters.isEmpty {
            let languages = Locale.preferredLanguages
            if let chapterGroups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages) {
                for group in chapterGroups {
                    let startTime = group.timeRange.start.seconds
                    var chapterTitle = "Chapter"

                    // Extract title from chapter metadata
                    for item in group.items {
                        if item.commonKey == .commonKeyTitle,
                           let titleValue = try? await item.load(.stringValue) {
                            chapterTitle = titleValue
                            break
                        }
                    }

                    chapters.append(Chapter(
                        startTime: startTime,
                        title: chapterTitle
                    ))
                }
            }

            // Sort chapters by start time
            chapters.sortByStartTime()
        }

        return (duration, title, chapters)
    }

    /// Convert an audio file to MP3 format
    /// - Parameters:
    ///   - sourceURL: The source audio file URL
    ///   - destinationURL: The destination MP3 file URL
    ///   - quality: The MP3 encoding quality (bitrate)
    ///   - progress: Optional progress handler (0.0 to 1.0)
    /// - Returns: URL to the converted MP3 file
    static func convertToMP3(
        from sourceURL: URL,
        to destinationURL: URL,
        quality: MP3Quality = .standard,
        progress: ((Double) -> Void)? = nil
    ) async throws {
        let format = AudioFormat(from: sourceURL)

        // An MP3 source is decoded and encoded again like any other
        // compressed format. Callers that only want an MP3 left alone do not
        // call this (see `AudioFormat.needsConversion` and `ReencodePolicy`).

        print("🔄 [AudioConversion] Converting \(sourceURL.pathExtension.uppercased()) to MP3 at \(quality.bitrate) kbps...")

        // For formats the encoder reads directly (WAV, AIFF)
        if format.isLAMECompatible {
            try await encodeToMP3(from: sourceURL, to: destinationURL, quality: quality, progress: progress)
            return
        }

        // For other formats (M4A, etc.), first convert to WAV using AVFoundation
        let tempWavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")

        defer {
            try? FileManager.default.removeItem(at: tempWavURL)
        }

        // Step 1: Convert to WAV using AVFoundation (0% - 50%)
        print("🔄 [AudioConversion] Step 1/2: Converting to WAV intermediate...")
        try await convertToWAV(from: sourceURL, to: tempWavURL) { p in
            progress?(p * 0.5)
        }
        // A cancelled read ends the WAV early instead of throwing.
        try Task.checkCancellation()

        // Step 2: Encode WAV to MP3 (50% - 100%)
        print("🔄 [AudioConversion] Step 2/2: Encoding to MP3...")
        try await encodeToMP3(from: tempWavURL, to: destinationURL, quality: quality) { p in
            progress?(0.5 + p * 0.5)
        }

        print("🔄 [AudioConversion] ✅ Conversion complete")
    }

    /// Convert audio to WAV format using AVFoundation
    private static func convertToWAV(
        from sourceURL: URL,
        to destinationURL: URL,
        progress: ((Double) -> Void)? = nil
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)

        // Get the audio track
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioConversionError.conversionFailed("No audio track found")
        }

        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds

        // Keep what the source has instead of forcing everything to 44.1 kHz
        // stereo: a mono show stays mono (half the data to spend bits on) and
        // 48 kHz audio is not resampled. Anything else becomes 44.1 kHz, and
        // anything past stereo is mixed down to two channels.
        var channelCount = 2
        var sampleRate = 44100.0
        if let description = try await audioTrack.load(.formatDescriptions).first,
           let basic = description.audioStreamBasicDescription {
            if basic.mChannelsPerFrame == 1 { channelCount = 1 }
            if basic.mSampleRate == 48000 { sampleRate = 48000 }
        }

        // Create asset reader
        let reader = try AVAssetReader(asset: asset)

        // Configure output settings for PCM audio (for reading)
        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount
        ]

        let readerOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerOutputSettings)
        reader.add(readerOutput)

        // Create asset writer for WAV
        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .wav)

        // Configure writer input settings for WAV (must match reader output)
        let writerInputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount
        ]

        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: writerInputSettings)
        writerInput.expectsMediaDataInRealTime = false
        writer.add(writerInput)

        // Start reading and writing
        reader.startReading()
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        // Process audio samples. Cancelling the task cancels the reader,
        // which makes the next copyNextSampleBuffer return nil and lets the
        // loop below wind down; the caller checks for cancellation after.
        try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let queue = DispatchQueue(label: "com.chapterpod.audioconversion")

            writerInput.requestMediaDataWhenReady(on: queue) {
                while writerInput.isReadyForMoreMediaData {
                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        writerInput.append(sampleBuffer)

                        // Report progress
                        let currentTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                        let progressValue = min(currentTime / durationSeconds, 1.0)
                        DispatchQueue.main.async {
                            progress?(progressValue)
                        }
                    } else {
                        writerInput.markAsFinished()

                        if reader.status == .cancelled {
                            writer.cancelWriting()
                            continuation.resume(throwing: CancellationError())
                            return
                        }

                        if reader.status == .failed {
                            writer.cancelWriting()
                            continuation.resume(throwing: AudioConversionError.conversionFailed(
                                reader.error?.localizedDescription ?? "Unknown read error"
                            ))
                            return
                        }

                        writer.finishWriting {
                            if writer.status == .failed {
                                continuation.resume(throwing: AudioConversionError.exportFailed(
                                    writer.error?.localizedDescription ?? "Unknown write error"
                                ))
                            } else {
                                DispatchQueue.main.async {
                                    progress?(1.0)
                                }
                                continuation.resume()
                            }
                        }
                        return
                    }
                }
            }
        }
        } onCancel: {
            reader.cancelReading()
        }
    }

    /// The audio bitrate of a file in kbps, or nil when it cannot be read.
    /// For a VBR file this is the average.
    static func bitrate(of url: URL) async -> Int? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let rate = try? await track.load(.estimatedDataRate), rate > 0 else { return nil }
        return Int((rate / 1000).rounded())
    }

    /// Encode WAV/AIFF to MP3 with FLAME (the `FlameEncoder` package).
    /// Cancelling the calling task stops the encode and throws
    /// `CancellationError`.
    static func encodeToMP3(
        from sourceURL: URL,
        to destinationURL: URL,
        quality: MP3Quality = .standard,
        progress: ((Double) -> Void)? = nil
    ) async throws {
        let progressTracker = Progress()

        // Observe progress
        let observation = progressTracker.observe(\.fractionCompleted) { prog, _ in
            DispatchQueue.main.async {
                progress?(prog.fractionCompleted)
            }
        }

        defer {
            observation.invalidate()
        }

        try await FlameEncoder.encode(
            source: sourceURL,
            destination: destinationURL,
            bitrate: quality.bitrate,
            progress: progressTracker
        )
        progress?(1.0)
    }
}
