import AVFAudio
import Foundation
import Testing
@testable import FlameEncoder

/// Writes a WAV of a slow sine sweep, so the encoder has real work to do.
private func makeWAV(seconds: Double, sampleRate: Double = 44100, channels: AVAudioChannelCount = 2) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("flame-test-\(UUID().uuidString).wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let total = Int(seconds * sampleRate)
    let chunk = 4096
    var written = 0
    while written < total {
        let count = min(chunk, total - written)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for channel in 0..<Int(channels) {
            let samples = buffer.floatChannelData![channel]
            for i in 0..<count {
                let t = Double(written + i) / sampleRate
                let frequency = 220.0 + 40.0 * t + Double(channel) * 110.0
                samples[i] = Float(0.4 * sin(2 * .pi * frequency * t))
            }
        }
        try file.write(from: buffer)
        written += count
    }
    return url
}

private func duration(of url: URL) throws -> Double {
    let file = try AVAudioFile(forReading: url)
    return Double(file.length) / file.fileFormat.sampleRate
}

@Suite struct FlameEncoderTests {
    /// Every quality the app offers, stereo and mono. 256 kbps stereo is the
    /// case whose flush overflows a 32 KB buffer, and mono at 192 and 256 is
    /// the stock LAME fallback.
    @Test(arguments: [64, 96, 128, 192, 256], [1, 2])
    func encodesTheWholeFile(bitrate: Int, channels: Int) throws {
        let seconds = 6.0
        let wav = try makeWAV(seconds: seconds, channels: AVAudioChannelCount(channels))
        let mp3 = wav.deletingPathExtension().appendingPathExtension("mp3")
        defer {
            try? FileManager.default.removeItem(at: wav)
            try? FileManager.default.removeItem(at: mp3)
        }

        try FlameEncoder.encodeSync(source: wav, destination: mp3, bitrate: bitrate)

        // Nothing lost off the end, and no more than encoder padding added.
        let encoded = try duration(of: mp3)
        #expect(abs(encoded - seconds) < 0.1, "duration \(encoded)")

        // CBR: the size is the bitrate times the duration, within a few frames.
        let size = try FileManager.default.attributesOfItem(atPath: mp3.path)[.size] as! Int
        let expected = Double(bitrate) * 1000 / 8 * seconds
        #expect(abs(Double(size) - expected) < expected * 0.05 + 4000, "size \(size)")

        let decoded = try AVAudioFile(forReading: mp3)
        #expect(Int(decoded.fileFormat.channelCount) == channels)
    }

    @Test func writesAnInfoFrameWithTheTotals() throws {
        let wav = try makeWAV(seconds: 3)
        let mp3 = wav.deletingPathExtension().appendingPathExtension("mp3")
        defer {
            try? FileManager.default.removeItem(at: wav)
            try? FileManager.default.removeItem(at: mp3)
        }
        try FlameEncoder.encodeSync(source: wav, destination: mp3, bitrate: 96)
        let head = try Data(contentsOf: mp3).prefix(400)
        // A CBR stream's first frame is tagged "Info", and the encoder name
        // follows once the frame has been filled in.
        #expect(head.range(of: Data("Info".utf8)) != nil)
        #expect(head.range(of: Data("LAME".utf8)) != nil)
    }

    @Test func cancellingRemovesThePartialFile() throws {
        let wav = try makeWAV(seconds: 3)
        let mp3 = wav.deletingPathExtension().appendingPathExtension("mp3")
        defer { try? FileManager.default.removeItem(at: wav) }
        let progress = Progress()
        progress.cancel()
        #expect(throws: CancellationError.self) {
            try FlameEncoder.encodeSync(source: wav, destination: mp3, bitrate: 96, progress: progress)
        }
        #expect(!FileManager.default.fileExists(atPath: mp3.path))
    }
}
