@preconcurrency import AVFoundation
import Foundation

/// Audio probe and compression (AAC via AVAssetWriter, MP3 via LAME).
final class AudioService {
    private static let mp3Queue = DispatchQueue(label: "com.margelo.nitro.media.mp3", qos: .userInitiated)

    /// True only when the pod was installed with the MP3 option (LAME, LGPL).
    static var isMp3EncoderAvailable: Bool {
        #if NITRO_MEDIA_MP3
        return true
        #else
        return false
        #endif
    }

    private let lock = NSLock()
    private var currentFlag: CancelFlag?

    // MARK: - Probe

    func probe(uri: String) async throws -> AudioProbe {
        let url = try FileUtils.inputURL(from: uri)
        return try await probe(url: url)
    }

    private func probe(url: URL) async throws -> AudioProbe {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw MediaError.probeFailed("No audio track in \(url.lastPathComponent)")
        }
        let duration = try await asset.load(.duration).seconds
        let bitrate = try await track.load(.estimatedDataRate)
        let formats = try await track.load(.formatDescriptions)

        var sampleRate = 0.0
        var channels = 0.0
        if let format = formats.first,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            sampleRate = description.mSampleRate
            channels = Double(description.mChannelsPerFrame)
        }

        var title: String?
        var artist: String?
        var album: String?
        let commonMetadata = try await asset.load(.commonMetadata)
        for item in commonMetadata {
            guard let key = item.commonKey else {
                continue
            }
            switch key {
            case .commonKeyTitle:
                title = try? await item.load(.stringValue)
            case .commonKeyArtist:
                artist = try? await item.load(.stringValue)
            case .commonKeyAlbumName:
                album = try? await item.load(.stringValue)
            default:
                break
            }
        }

        return AudioProbe(
            codec: formats.first.map { VideoService.codecName(for: $0) } ?? "",
            container: url.pathExtension.lowercased(),
            duration: duration.isFinite ? duration : 0,
            bitrate: Double(bitrate),
            sampleRate: sampleRate,
            channels: channels,
            fileSize: FileUtils.fileSize(at: url),
            title: title,
            artist: artist,
            album: album
        )
    }

    // MARK: - Compress

    func compress(
        inputUri: String,
        outputUri: String,
        options: AudioCompressOptions,
        onProgress: ((Double) -> Void)?
    ) async throws -> CompressResult {
        let start = Date()
        let codec = options.codec ?? .aac
        if codec == .mp3 && !Self.isMp3EncoderAvailable {
            throw MediaError.codecNotAvailable(
                "MP3 encoding is not part of this build. It uses LAME (LGPL) and must be switched on "
                + "explicitly: set $NitroMediaEnableMp3 = true in the Podfile and run pod install. "
                + "AAC needs no extra library."
            )
        }
        let inputURL = try FileUtils.inputURL(from: inputUri)
        let sourceInfo = try await probe(url: inputURL)

        let requestedSampleRate = Int(options.sampleRate ?? sourceInfo.sampleRate)
        let sampleRate = AudioFormatMath.nearestSampleRate(to: requestedSampleRate)
        let channels = AudioFormatMath.outputChannels(requested: Int(options.channels ?? sourceInfo.channels))

        // Default: 128 kbit/s, but never above what the source already uses.
        let sourceBitrate = sourceInfo.bitrate > 0 ? sourceInfo.bitrate : 128_000
        let bitrate = Int(options.bitrate ?? min(128_000, sourceBitrate))

        let flag = CancelFlag()
        try begin(flag: flag)
        defer { end(flag: flag) }

        let outputURL = try FileUtils.outputURL(from: outputUri, input: inputURL)
        let source = try await PcmSource.open(url: inputURL, sampleRate: sampleRate, channels: channels)

        do {
            switch codec {
            case .aac:
                try await AacEncoder.encode(
                    source: source,
                    outputURL: outputURL,
                    sampleRate: sampleRate,
                    channels: channels,
                    bitrate: bitrate,
                    flag: flag,
                    onProgress: onProgress
                )
            case .mp3:
                #if NITRO_MEDIA_MP3
                // LAME's loop is blocking, so it gets its own queue instead
                // of occupying a Swift concurrency thread.
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    Self.mp3Queue.async {
                        do {
                            try Mp3Encoder.encode(
                                source: source,
                                outputURL: outputURL,
                                sampleRate: sampleRate,
                                channels: channels,
                                bitrate: bitrate,
                                flag: flag,
                                onProgress: onProgress
                            )
                            continuation.resume()
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                #else
                // Unreachable: rejected at the top of compress().
                throw MediaError.codecNotAvailable("MP3 encoding is not part of this build")
                #endif
            }
        } catch {
            FileUtils.removeIfExists(outputURL)
            throw error
        }

        onProgress?(1.0)
        return CompressResult(
            uri: outputURL.absoluteString,
            fileSize: FileUtils.fileSize(at: outputURL),
            elapsedMs: FileUtils.elapsedMs(since: start)
        )
    }

    // MARK: - Cancel

    func cancelCurrent() -> Bool {
        lock.lock()
        let flag = currentFlag
        lock.unlock()

        guard let flag else {
            return false
        }
        flag.cancel()
        return true
    }

    private func begin(flag: CancelFlag) throws {
        lock.lock()
        defer { lock.unlock() }
        if currentFlag != nil {
            throw MediaError.busy("audio")
        }
        currentFlag = flag
    }

    private func end(flag: CancelFlag) {
        lock.lock()
        defer { lock.unlock() }
        if currentFlag === flag {
            currentFlag = nil
        }
    }
}
