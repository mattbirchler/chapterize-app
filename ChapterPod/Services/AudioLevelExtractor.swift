//
//  AudioLevelExtractor.swift
//  ChapterPod
//

import AVFoundation

/// Pre-analyzes an audio file and returns per-frame RMS volume levels.
/// The whole-file decode is CPU-heavy, so extraction always runs on the
/// concurrent pool; without these annotations the project's default
/// MainActor isolation would put it on the main thread and hang the UI.
nonisolated struct AudioLevelExtractor {

    /// Extracts RMS audio levels for each video frame.
    @concurrent
    static func extract(from url: URL, fps: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.seconds

        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            return []
        }

        let sampleRate: Double = 44100
        let channelCount = 2
        let reader = try AVAssetReader(asset: asset)

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        reader.startReading()

        let totalFrames = Int(durationSeconds * Double(fps))
        let samplesPerFrame = Int(sampleRate) / fps
        var levels: [Float] = []
        levels.reserveCapacity(totalFrames)

        var sampleBuffer: [Int16] = []
        var bufferOffset = 0
        let samplesNeededPerFrame = samplesPerFrame * channelCount

        while let buffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(buffer) else { continue }

            let length = CMBlockBufferGetDataLength(blockBuffer)
            let sampleCount = length / MemoryLayout<Int16>.size
            var rawSamples = [Int16](repeating: 0, count: sampleCount)
            CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &rawSamples)

            sampleBuffer.append(contentsOf: rawSamples)

            while sampleBuffer.count - bufferOffset >= samplesNeededPerFrame {
                var sumSquares: Float = 0
                for i in bufferOffset..<(bufferOffset + samplesNeededPerFrame) {
                    let normalized = Float(sampleBuffer[i]) / Float(Int16.max)
                    sumSquares += normalized * normalized
                }
                bufferOffset += samplesNeededPerFrame

                let rms = sqrt(sumSquares / Float(samplesNeededPerFrame))
                levels.append(rms)
            }

            // Compact buffer when consumed portion gets large
            if bufferOffset > 100_000 {
                sampleBuffer.removeFirst(bufferOffset)
                bufferOffset = 0
            }
        }

        let remaining = sampleBuffer.count - bufferOffset
        if remaining > 0 && levels.count < totalFrames {
            var sumSquares: Float = 0
            for i in bufferOffset..<sampleBuffer.count {
                let normalized = Float(sampleBuffer[i]) / Float(Int16.max)
                sumSquares += normalized * normalized
            }
            let rms = sqrt(sumSquares / Float(remaining))
            levels.append(rms)
        }

        while levels.count < totalFrames {
            levels.append(0)
        }

        let peak = levels.max() ?? 1.0
        if peak > 0 {
            for i in levels.indices {
                levels[i] = levels[i] / peak
            }
        }

        return levels
    }
}
