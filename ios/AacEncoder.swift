@preconcurrency import AVFoundation
import Foundation

/// AAC-LC in an .m4a container: AVAssetReader (PCM) -> AVAssetWriter (AAC).
///
/// A reader/writer pair is used instead of `AVAssetExportPresetAppleM4A`
/// because the export preset has no bitrate, sample-rate or channel
/// controls, and those are the whole point of compressing audio.
enum AacEncoder {
    private static let queue = DispatchQueue(label: "com.margelo.nitro.media.aac", qos: .userInitiated)

    static func encode(
        source: PcmSource,
        outputURL: URL,
        sampleRate: Int,
        channels: Int,
        bitrate: Int,
        flag: CancelFlag,
        onProgress: ((Double) -> Void)?
    ) async throws {
        let settings = writerSettings(sampleRate: sampleRate, channels: channels, bitrate: bitrate)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
        // Checked first: AVAssetWriterInput raises an Objective-C exception
        // (a crash) for settings it cannot apply.
        guard writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw MediaError.compressFailed(
                "AAC at \(bitrate) bit/s, \(sampleRate) Hz, \(channels) ch is not supported on this device"
            )
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw MediaError.compressFailed("Could not attach the AAC encoder input")
        }
        writer.add(input)
        writer.shouldOptimizeForNetworkUse = true

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "unknown error"
            throw MediaError.compressFailed("Could not start the AAC writer: \(reason)")
        }
        writer.startSession(atSourceTime: .zero)

        let reader = source.reader
        let output = source.output
        let duration = source.duration
        let progress = ProgressThrottle(onProgress)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // The block is called again whenever the encoder can take more
            // data. Every exit that resumes the continuation first calls
            // markAsFinished(), after which the block is never called again.
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    if flag.isCancelled {
                        reader.cancelReading()
                        input.markAsFinished()
                        writer.cancelWriting()
                        continuation.resume(throwing: MediaError.cancelled)
                        return
                    }
                    guard let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished()
                        if reader.status == .failed {
                            let reason = reader.error?.localizedDescription ?? "unknown error"
                            writer.cancelWriting()
                            continuation.resume(throwing: MediaError.compressFailed("Audio decode failed: \(reason)"))
                            return
                        }
                        writer.finishWriting {
                            if writer.status == .completed {
                                continuation.resume()
                            } else {
                                let reason = writer.error?.localizedDescription ?? "unknown error"
                                continuation.resume(throwing: MediaError.compressFailed("AAC writer failed: \(reason)"))
                            }
                        }
                        return
                    }
                    guard input.append(sample) else {
                        let reason = writer.error?.localizedDescription ?? "unknown error"
                        reader.cancelReading()
                        input.markAsFinished()
                        writer.cancelWriting()
                        continuation.resume(throwing: MediaError.compressFailed("AAC encode failed: \(reason)"))
                        return
                    }
                    let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    progress.report(seconds: seconds, of: duration)
                }
            }
        }
    }

    /// AVAssetWriterInput settings for AAC-LC, with the bitrate snapped to
    /// one the system encoder accepts for this sample rate and channel count.
    static func writerSettings(sampleRate: Int, channels: Int, bitrate: Int) -> [String: Any] {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: nearestSupportedBitrate(to: bitrate, sampleRate: sampleRate, channels: channels),
            AVChannelLayoutKey: layoutData,
        ]
    }

    /// AAC only accepts certain bitrates for a given sample rate and channel
    /// count. Ask the system encoder which ones and pick the closest.
    private static func nearestSupportedBitrate(to requested: Int, sampleRate: Int, channels: Int) -> Int {
        let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(sampleRate),
            channels: AVAudioChannelCount(channels),
            interleaved: true
        )
        let aacFormat = AVAudioFormat(settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ])
        guard let pcmFormat, let aacFormat,
              let converter = AVAudioConverter(from: pcmFormat, to: aacFormat),
              let rates = converter.applicableEncodeBitRates, !rates.isEmpty else {
            return requested
        }
        var best = rates[0].intValue
        for rate in rates.map({ $0.intValue }) where abs(rate - requested) < abs(best - requested) {
            best = rate
        }
        return best
    }
}
