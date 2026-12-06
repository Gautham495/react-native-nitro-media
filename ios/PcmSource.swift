@preconcurrency import AVFoundation
import Foundation

/// The first audio track of a file, decoded by AVAssetReader into
/// interleaved 16-bit PCM at a chosen sample rate and channel count.
/// AVAssetReader does the resampling and the downmix.
struct PcmSource {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    /// Seconds. 0 when unknown.
    let duration: Double

    /// AVAssetReader output settings for interleaved 16-bit little-endian PCM.
    static func readerSettings(sampleRate: Int, channels: Int) -> [String: Any] {
        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    static func open(url: URL, sampleRate: Int, channels: Int) async throws -> PcmSource {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw MediaError.compressFailed("No audio track in \(url.lastPathComponent)")
        }
        let duration = try await asset.load(.duration).seconds

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: readerSettings(sampleRate: sampleRate, channels: channels)
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MediaError.compressFailed("Could not attach a PCM reader to the audio track")
        }
        reader.add(output)
        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "unknown error"
            throw MediaError.compressFailed("Could not start decoding audio: \(reason)")
        }
        return PcmSource(reader: reader, output: output, duration: duration.isFinite ? duration : 0)
    }
}
