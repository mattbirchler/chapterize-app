//
//  TranscriptClipExportService.swift
//  ChapterPod
//

import AVFoundation
import CoreVideo

enum VideoExportError: LocalizedError {
    case noAudioTrack
    case writerSetupFailed(String)
    case readerSetupFailed(String)
    case exportFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noAudioTrack:
            return "No audio track found in the source file."
        case .writerSetupFailed(let reason):
            return "Failed to set up video writer: \(reason)"
        case .readerSetupFailed(let reason):
            return "Failed to set up audio reader: \(reason)"
        case .exportFailed(let reason):
            return "Video export failed: \(reason)"
        case .cancelled:
            return "Video export was cancelled."
        }
    }
}

class TranscriptClipExportService {

    /// Export a transcript clip as an MP4 video with karaoke-style text and trimmed audio.
    static func export(
        episode: Episode,
        subtitles: [Subtitle],
        configuration: VideoConfiguration,
        audioSourceURL: URL,
        destinationURL: URL,
        progress: @escaping (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)

        let sortedSubtitles = subtitles.sorted { $0.startTime < $1.startTime }
        guard let firstSubtitle = sortedSubtitles.first,
              let lastSubtitle = sortedSubtitles.last else {
            throw VideoExportError.exportFailed("No subtitles provided")
        }
        let clipStartTime = firstSubtitle.startTime
        let clipEndTime = lastSubtitle.endTime
        let clipDuration = clipEndTime - clipStartTime

        let asset = AVURLAsset(url: audioSourceURL)
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw VideoExportError.noAudioTrack
        }

        let width = configuration.resolution.width
        let height = configuration.resolution.height
        let fps = 30

        // Pre-analyze audio levels for the clip range
        let allAudioLevels = try await AudioLevelExtractor.extract(from: audioSourceURL, fps: fps)
        let startFrame = Int(clipStartTime * Double(fps))
        let endFrame = min(Int(clipEndTime * Double(fps)), allAudioLevels.count)
        let clipAudioLevels = startFrame < allAudioLevels.count
            ? Array(allAudioLevels[startFrame..<endFrame])
            : []

        // MARK: - Asset Writer Setup

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ] as [String: Any]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        guard writer.canAdd(videoInput) else {
            throw VideoExportError.writerSetupFailed("Cannot add video input")
        }
        writer.add(videoInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(audioInput) else {
            throw VideoExportError.writerSetupFailed("Cannot add audio input")
        }
        writer.add(audioInput)

        // MARK: - Asset Reader Setup (trimmed to clip range)

        let reader = try AVAssetReader(asset: asset)
        let clipStartCMTime = CMTime(seconds: clipStartTime, preferredTimescale: 44100)
        let clipDurationCMTime = CMTime(seconds: clipDuration, preferredTimescale: 44100)
        reader.timeRange = CMTimeRange(start: clipStartCMTime, duration: clipDurationCMTime)

        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerOutputSettings)
        guard reader.canAdd(readerOutput) else {
            throw VideoExportError.readerSetupFailed("Cannot add audio output")
        }
        reader.add(readerOutput)

        // MARK: - Start Writing

        reader.startReading()
        writer.startWriting()
        writer.startSession(atSourceTime: clipStartCMTime)

        let renderer = TranscriptClipRenderer(
            episode: episode,
            subtitles: sortedSubtitles,
            config: configuration,
            audioLevels: clipAudioLevels,
            clipStartTime: clipStartTime,
            clipDuration: clipDuration
        )
        let totalFrames = Int(clipDuration * Double(fps))

        // MARK: - Write Audio + Video

        let audioQueue = DispatchQueue(label: "com.chapterpod.clipexport.audio")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var audioFinished = false
            var videoFinished = false
            let lock = NSLock()

            func checkCompletion() {
                lock.lock()
                let bothDone = audioFinished && videoFinished
                lock.unlock()

                if bothDone {
                    writer.finishWriting {
                        if writer.status == .failed {
                            continuation.resume(throwing: VideoExportError.exportFailed(
                                writer.error?.localizedDescription ?? "Unknown write error"
                            ))
                        } else {
                            continuation.resume()
                        }
                    }
                }
            }

            // Audio writing
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        audioInput.markAsFinished()
                        lock.lock()
                        audioFinished = true
                        lock.unlock()
                        reader.cancelReading()
                        writer.cancelWriting()
                        continuation.resume(throwing: VideoExportError.cancelled)
                        return
                    }

                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        audioInput.append(sampleBuffer)
                    } else {
                        audioInput.markAsFinished()
                        lock.lock()
                        audioFinished = true
                        lock.unlock()
                        checkCompletion()
                        return
                    }
                }
            }

            // Video writing: parallel batch rendering
            let videoQueue = DispatchQueue(label: "com.chapterpod.clipexport.video")
            let renderQueue = DispatchQueue(label: "com.chapterpod.clipexport.render", attributes: .concurrent)
            let batchSize = max(4, ProcessInfo.processInfo.activeProcessorCount)
            var frameIndex = 0
            var renderedBatch: [(index: Int, buffer: CVPixelBuffer)] = []

            videoInput.requestMediaDataWhenReady(on: videoQueue) {
                while videoInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        videoInput.markAsFinished()
                        lock.lock()
                        videoFinished = true
                        lock.unlock()
                        return
                    }

                    guard frameIndex < totalFrames else {
                        videoInput.markAsFinished()
                        lock.lock()
                        videoFinished = true
                        lock.unlock()
                        checkCompletion()
                        return
                    }

                    if renderedBatch.isEmpty {
                        let batchStart = frameIndex
                        let batchEnd = min(frameIndex + batchSize, totalFrames)
                        let count = batchEnd - batchStart
                        var results = [CVPixelBuffer?](repeating: nil, count: count)
                        let batchLock = NSLock()
                        let group = DispatchGroup()

                        for offset in 0..<count {
                            group.enter()
                            renderQueue.async {
                                let idx = batchStart + offset
                                let time = Double(idx) / Double(fps)
                                let buffer = renderer.renderFrame(at: time)
                                batchLock.lock()
                                results[offset] = buffer
                                batchLock.unlock()
                                group.leave()
                            }
                        }
                        group.wait()

                        renderedBatch = results.enumerated().compactMap { offset, buffer in
                            guard let buffer else { return nil }
                            return (index: batchStart + offset, buffer: buffer)
                        }
                    }

                    if let frame = renderedBatch.first {
                        renderedBatch.removeFirst()
                        let presentationTime = CMTime(value: CMTimeValue(frame.index), timescale: CMTimeScale(fps)) + clipStartCMTime
                        adaptor.append(frame.buffer, withPresentationTime: presentationTime)
                    }

                    frameIndex += 1

                    if frameIndex % fps == 0 {
                        let p = Double(frameIndex) / Double(totalFrames)
                        DispatchQueue.main.async {
                            progress(min(p, 1.0))
                        }
                    }
                }
            }
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: destinationURL)
            throw VideoExportError.cancelled
        }

        DispatchQueue.main.async {
            progress(1.0)
        }
    }
}
