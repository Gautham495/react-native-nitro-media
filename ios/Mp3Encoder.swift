// Compiled only when the app opts in to MP3 (see README, "MP3 is opt-in").
// Without the flag this file is empty and LAME is not linked at all.
#if NITRO_MEDIA_MP3

@preconcurrency import AVFoundation
import Foundation
import LAME

/// MP3 via libmp3lame (the `LAME` module comes from the LAME-xcframework pod).
///
/// AVFoundation can decode MP3 but has no MP3 encoder, so PCM from
/// AVAssetReader is pushed through LAME and the returned frames are appended
/// to the output file. An MP3 file is just that stream of frames.
enum Mp3Encoder {
    /// Blocking. Call it off the JS thread and off Swift's cooperative pool.
    static func encode(
        source: PcmSource,
        outputURL: URL,
        sampleRate: Int,
        channels: Int,
        bitrate: Int,
        flag: CancelFlag,
        onProgress: ((Double) -> Void)?
    ) throws {
        guard let lame = lame_init() else {
            throw MediaError.compressFailed("lame_init failed")
        }
        defer { lame_close(lame) }

        // The reader already delivers PCM at the target rate and channel
        // count, so LAME's input and output formats are the same.
        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_out_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
        lame_set_brate(lame, Int32(max(bitrate / 1000, 8))) // LAME takes kbit/s
        lame_set_quality(lame, 2) // 0 = best/slowest ... 9 = worst/fastest
        // Plain CBR frame stream. No Info/Xing header frame is reserved,
        // because nothing seeks back to fill one in.
        lame_set_bWriteVbrTag(lame, 0)
        guard lame_init_params(lame) >= 0 else {
            throw MediaError.compressFailed(
                "LAME rejected \(bitrate) bit/s at \(sampleRate) Hz, \(channels) ch"
            )
        }

        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
            throw MediaError.compressFailed("Could not create \(outputURL.lastPathComponent)")
        }
        let fileHandle = try FileHandle(forWritingTo: outputURL)
        defer { try? fileHandle.close() }

        var pcm: [Int16] = []
        var mp3: [UInt8] = []
        let progress = ProgressThrottle(onProgress)

        while let sample = source.output.copyNextSampleBuffer() {
            if flag.isCancelled {
                source.reader.cancelReading()
                throw MediaError.cancelled
            }
            guard let block = CMSampleBufferGetDataBuffer(sample) else {
                continue
            }
            let byteCount = CMBlockBufferGetDataLength(block)
            let sampleCount = byteCount / MemoryLayout<Int16>.size
            let frameCount = sampleCount / channels
            if frameCount == 0 {
                continue
            }

            if pcm.count < sampleCount {
                pcm = [Int16](repeating: 0, count: sampleCount)
            }
            let copyStatus = pcm.withUnsafeMutableBytes { buffer in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: buffer.baseAddress!)
            }
            guard copyStatus == kCMBlockBufferNoErr else {
                throw MediaError.compressFailed("Could not read decoded audio (status \(copyStatus))")
            }

            // LAME's documented worst case for one call: 1.25 * frames + 7200 bytes.
            let neededCapacity = frameCount * 5 / 4 + 7200
            if mp3.count < neededCapacity {
                mp3 = [UInt8](repeating: 0, count: neededCapacity)
            }
            let capacity = Int32(mp3.count)
            let written: Int32 = pcm.withUnsafeMutableBufferPointer { pcmBuffer -> Int32 in
                return mp3.withUnsafeMutableBufferPointer { mp3Buffer -> Int32 in
                    if channels == 2 {
                        return lame_encode_buffer_interleaved(
                            lame, pcmBuffer.baseAddress, Int32(frameCount), mp3Buffer.baseAddress, capacity
                        )
                    }
                    return lame_encode_buffer(
                        lame, pcmBuffer.baseAddress, nil, Int32(frameCount), mp3Buffer.baseAddress, capacity
                    )
                }
            }
            guard written >= 0 else {
                throw MediaError.compressFailed("LAME encode failed (code \(written))")
            }
            if written > 0 {
                try fileHandle.write(contentsOf: Data(mp3[0..<Int(written)]))
            }

            let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            progress.report(seconds: seconds, of: source.duration)
        }

        if source.reader.status == .failed {
            let reason = source.reader.error?.localizedDescription ?? "unknown error"
            throw MediaError.compressFailed("Audio decode failed: \(reason)")
        }

        // Flush what LAME still buffers. It needs at most 7200 bytes.
        if mp3.count < 7200 {
            mp3 = [UInt8](repeating: 0, count: 7200)
        }
        let flushCapacity = Int32(mp3.count)
        let flushed: Int32 = mp3.withUnsafeMutableBufferPointer { mp3Buffer -> Int32 in
            return lame_encode_flush(lame, mp3Buffer.baseAddress, flushCapacity)
        }
        if flushed > 0 {
            try fileHandle.write(contentsOf: Data(mp3[0..<Int(flushed)]))
        }
    }
}

#endif
