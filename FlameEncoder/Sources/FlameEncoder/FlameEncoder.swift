import AVFAudio
import CFlame
import Foundation

public enum FlameEncoderError: LocalizedError {
    case cannotOpenSource(String)
    case unsupportedFormat
    case encoderSetupFailed(Int32)
    case encodeFailed(Int32)
    case cannotWriteOutput

    public var errorDescription: String? {
        switch self {
        case .cannotOpenSource(let reason): return "The audio could not be read: \(reason)"
        case .unsupportedFormat: return "This audio format cannot be encoded to MP3."
        case .encoderSetupFailed(let code): return "The MP3 encoder could not start (code \(code))."
        case .encodeFailed(let code): return "MP3 encoding failed (code \(code))."
        case .cannotWriteOutput: return "The MP3 file could not be written."
        }
    }
}

/// Encodes PCM audio files (WAV, AIFF, anything `AVAudioFile` opens) to
/// constant-bitrate MP3 with FLAME.
///
/// FLAME's quantizer is on by default for CBR at 44.1 and 48 kHz up to
/// 160 kbps per channel; outside that (mono at 192 kbps and up, sample rates
/// under 44.1 kHz) the library falls back to stock LAME on its own.
public enum FlameEncoder {
    /// Frames read from the source per encoder call.
    private static let chunkFrames: AVAudioFrameCount = 8192

    /// FLAME holds 48 frames of lookahead, so `lame_encode_flush` can hand
    /// back far more than stock LAME's 7200 bytes: that plus one frame of the
    /// largest size per lookahead frame. This is `LAME_FLAME_FLUSH_BUFFER_SIZE`
    /// from lame.h (the macro is an expression, which Swift does not import).
    /// A smaller buffer makes the flush return -1 and drops the last second
    /// of the file.
    private static let flushBufferSize = 7200 + 48 * 1441

    /// Encodes `source` to `destination` at `bitrate` kbps. Blocks the calling
    /// thread. Cancelling `progress` stops the encode and removes the partial
    /// file; the call then throws `CancellationError`.
    public static func encodeSync(
        source: URL,
        destination: URL,
        bitrate: Int,
        progress: Progress = Progress()
    ) throws {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw FlameEncoderError.cannotOpenSource(error.localizedDescription)
        }
        let format = file.processingFormat
        // Anything past stereo is encoded from its first two channels.
        let channels = min(Int(format.channelCount), 2)
        guard channels >= 1,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw FlameEncoderError.unsupportedFormat
        }

        guard let lame = lame_init() else { throw FlameEncoderError.encoderSetupFailed(0) }
        defer { lame_close(lame) }
        lame_set_in_samplerate(lame, Int32(format.sampleRate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_VBR(lame, vbr_off)
        lame_set_brate(lame, Int32(bitrate))
        // Quality, stereo mode, cutoffs and the rest are left alone on
        // purpose: FLAME picks its CBR defaults from the bitrate, channel
        // count and sample rate in lame_init_params, and an explicit setting
        // overrides them.
        let setup = lame_init_params(lame)
        guard setup >= 0 else { throw FlameEncoderError.encoderSetupFailed(setup) }

        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        guard fm.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw FlameEncoderError.cannotWriteOutput
        }
        var finished = false
        defer {
            try? output.close()
            if !finished { try? fm.removeItem(at: destination) }
        }

        // lame.h's worst case for one call is 1.25 bytes a sample plus 7200.
        let bufferSize = max(Int(Double(chunkFrames) * 1.25) + 7200, flushBufferSize)
        var buffer = [UInt8](repeating: 0, count: bufferSize)

        progress.totalUnitCount = max(file.length, 1)
        while file.framePosition < file.length {
            if progress.isCancelled { throw CancellationError() }
            do {
                try file.read(into: pcm)
            } catch {
                throw FlameEncoderError.cannotOpenSource(error.localizedDescription)
            }
            guard pcm.frameLength > 0, let data = pcm.floatChannelData else { break }
            let left = data[0]
            let right = channels == 2 ? data[1] : data[0]
            let written = lame_encode_buffer_ieee_float(
                lame, left, right, Int32(pcm.frameLength), &buffer, Int32(bufferSize))
            guard written >= 0 else { throw FlameEncoderError.encodeFailed(written) }
            // The lookahead means the first calls legitimately produce
            // nothing. (SwiftLAME wrote those zero bytes to an OutputStream,
            // which ends the stream: every FLAME file came out one frame
            // long.)
            if written > 0 {
                try write(buffer, count: Int(written), to: output)
            }
            progress.completedUnitCount = file.framePosition
        }

        let flushed = lame_encode_flush(lame, &buffer, Int32(bufferSize))
        guard flushed >= 0 else { throw FlameEncoderError.encodeFailed(flushed) }
        if flushed > 0 {
            try write(buffer, count: Int(flushed), to: output)
        }

        // The stream opens with a placeholder Xing/Info frame. Now that the
        // totals are known, fill it in: it carries the encoder delay and
        // padding, which is how players report the exact duration.
        let tagSize = lame_get_lametag_frame(lame, &buffer, bufferSize)
        if tagSize > 0, tagSize <= bufferSize {
            do {
                try output.seek(toOffset: 0)
                try write(buffer, count: tagSize, to: output)
            } catch {
                throw FlameEncoderError.cannotWriteOutput
            }
        }
        progress.completedUnitCount = progress.totalUnitCount
        finished = true
    }

    /// Async form of `encodeSync`, off the caller's actor. Cancelling the
    /// surrounding task cancels the encode.
    public static func encode(
        source: URL,
        destination: URL,
        bitrate: Int,
        progress: Progress = Progress()
    ) async throws {
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try encodeSync(source: source, destination: destination, bitrate: bitrate, progress: progress)
            }.value
        } onCancel: {
            progress.cancel()
        }
    }

    private static func write(_ buffer: [UInt8], count: Int, to output: FileHandle) throws {
        do {
            try buffer.withUnsafeBufferPointer { pointer in
                try output.write(contentsOf: UnsafeBufferPointer(rebasing: pointer[0..<count]))
            }
        } catch {
            throw FlameEncoderError.cannotWriteOutput
        }
    }
}
