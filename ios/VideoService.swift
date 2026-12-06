@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Video probe and compression.
///
/// Compression runs through `VideoTranscoder` (AVAssetReader + AVAssetWriter),
/// so size, frame rate and bitrate are all explicit.
final class VideoService {
    private let lock = NSLock()
    private var currentFlag: CancelFlag?

    // MARK: - Probe

    func probe(uri: String) async throws -> VideoProbe {
        let url = try FileUtils.inputURL(from: uri)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw MediaError.probeFailed("No video track in \(url.lastPathComponent)")
        }
        let duration = try await asset.load(.duration).seconds
        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let videoBitrate = try await videoTrack.load(.estimatedDataRate)
        let videoFormats = try await videoTrack.load(.formatDescriptions)

        let rotation = Self.rotationDegrees(from: transform)
        let isSideways = rotation == 90 || rotation == 270
        let displayWidth = isSideways ? abs(naturalSize.height) : abs(naturalSize.width)
        let displayHeight = isSideways ? abs(naturalSize.width) : abs(naturalSize.height)

        let timing = VideoTiming.measure(asset: asset, track: videoTrack)
        let fps = timing.fps > 0 ? timing.fps : Double(nominalFrameRate)

        var audioCodec: String?
        var audioChannels: Double?
        var audioSampleRate: Double?
        var audioBitrate: Double?
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        if let audioTrack {
            let audioFormats = try await audioTrack.load(.formatDescriptions)
            audioCodec = audioFormats.first.map { Self.codecName(for: $0) }
            audioBitrate = Double(try await audioTrack.load(.estimatedDataRate))
            if let format = audioFormats.first,
               let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                audioSampleRate = description.mSampleRate
                audioChannels = Double(description.mChannelsPerFrame)
            }
        }

        var dateTaken: String?
        var make: String?
        var model: String?
        var gps: GpsInfo?
        let commonMetadata = try await asset.load(.commonMetadata)
        for item in commonMetadata {
            guard let key = item.commonKey else {
                continue
            }
            switch key {
            case .commonKeyCreationDate:
                if let date = try? await item.load(.dateValue) {
                    dateTaken = ISO8601DateFormatter().string(from: date)
                } else if let text = try? await item.load(.stringValue) {
                    dateTaken = text
                }
            case .commonKeyMake:
                make = try? await item.load(.stringValue)
            case .commonKeyModel:
                model = try? await item.load(.stringValue)
            case .commonKeyLocation:
                if let text = try? await item.load(.stringValue) {
                    gps = Self.parseISO6709(text)
                }
            default:
                break
            }
        }

        return VideoProbe(
            container: url.pathExtension.lowercased(),
            codec: videoFormats.first.map { Self.codecName(for: $0) } ?? "",
            width: Double(displayWidth),
            height: Double(displayHeight),
            rotation: Double(rotation),
            duration: duration.isFinite ? duration : 0,
            bitrate: Double(videoBitrate),
            fps: fps,
            isVariableFrameRate: timing.isVariableFrameRate,
            hasAudio: audioTrack != nil,
            audioCodec: audioCodec,
            audioChannels: audioChannels,
            audioSampleRate: audioSampleRate,
            audioBitrate: audioBitrate,
            fileSize: FileUtils.fileSize(at: url),
            dateTaken: dateTaken,
            make: make,
            model: model,
            gps: gps
        )
    }

    // MARK: - Compress

    func compress(
        inputUri: String,
        outputUri: String,
        options: VideoCompressOptions,
        onProgress: ((Double) -> Void)?
    ) async throws -> CompressResult {
        let start = Date()
        let inputURL = try FileUtils.inputURL(from: inputUri)
        let asset = AVURLAsset(url: inputURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.compressFailed("No video track in \(inputURL.lastPathComponent)")
        }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = Double(try await videoTrack.load(.nominalFrameRate))
        let sourceBitrate = Double(try await videoTrack.load(.estimatedDataRate))

        // Source size as displayed (rotation applied).
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let sourceWidth = Double(abs(displayRect.width))
        let sourceHeight = Double(abs(displayRect.height))
        let sourceLongEdge = max(sourceWidth, sourceHeight)
        guard min(sourceWidth, sourceHeight) >= 2 else {
            throw MediaError.compressFailed("\(inputURL.lastPathComponent) reports no video dimensions")
        }

        // Output size: cap the long edge, never upscale, keep dimensions even.
        var scale = 1.0
        if let maxDimension = options.maxDimension, maxDimension >= 16, maxDimension < sourceLongEdge {
            scale = maxDimension / sourceLongEdge
        }
        let width = Self.even(sourceWidth * scale)
        let height = Self.even(sourceHeight * scale)

        // Output frame rate: only ever lowered.
        let sourceFps = nominalFrameRate > 0 ? nominalFrameRate : 30
        var fps = sourceFps
        if let requestedFps = options.fps, requestedFps >= 1 {
            fps = min(requestedFps, sourceFps)
        }

        // HEVC falls back to H.264 on devices without an HEVC encoder.
        let wantsHEVC = (options.codec ?? .h264) == .hevc
        let codec: AVVideoCodecType = (wantsHEVC && VideoTranscoder.canEncodeHEVC) ? .hevc : .h264

        var videoBitrate = Self.defaultVideoBitrate(
            width: width, height: height, fps: fps, isHEVC: codec == .hevc, sourceBitrate: sourceBitrate
        )
        if let requestedBitrate = options.bitrate, requestedBitrate >= 1 {
            videoBitrate = Int(requestedBitrate)
        }
        var audioBitrate = 128_000
        if let requestedAudioBitrate = options.audioBitrate, requestedAudioBitrate >= 1 {
            audioBitrate = Int(requestedAudioBitrate)
        }

        let plan = VideoTranscodePlan(
            codec: codec,
            fileType: (options.container ?? .mp4) == .mov ? .mov : .mp4,
            width: width,
            height: height,
            fps: fps,
            videoBitrate: videoBitrate,
            audioBitrate: audioBitrate,
            keepAudio: options.keepAudio ?? true
        )

        let flag = CancelFlag()
        try begin(flag: flag)
        defer { end(flag: flag) }

        let outputURL = try FileUtils.outputURL(from: outputUri, input: inputURL)
        do {
            try await VideoTranscoder.run(
                asset: asset,
                videoTrack: videoTrack,
                plan: plan,
                outputURL: outputURL,
                flag: flag,
                onProgress: onProgress
            )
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
            throw MediaError.busy("video")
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

    // MARK: - Sizing

    /// A starting point when the caller gives no bitrate: bits per pixel per
    /// frame (0.10 for H.264, 0.06 for HEVC), clamped to 0.5..20 Mbit/s and
    /// never above what the source already uses. Same rule as Android.
    private static func defaultVideoBitrate(
        width: Int,
        height: Int,
        fps: Double,
        isHEVC: Bool,
        sourceBitrate: Double
    ) -> Int {
        let bitsPerPixel = isHEVC ? 0.06 : 0.10
        let estimate = Double(width) * Double(height) * min(fps, 60) * bitsPerPixel
        let clamped = min(max(estimate, 500_000), 20_000_000)
        let capped = sourceBitrate > 0 ? min(clamped, sourceBitrate) : clamped
        return Int(capped.rounded())
    }

    private static func even(_ value: Double) -> Int {
        let rounded = Int(value.rounded())
        return max(2, rounded - (rounded % 2))
    }

    // MARK: - Helpers

    static func codecName(for description: CMFormatDescription) -> String {
        let code = CMFormatDescriptionGetMediaSubType(description)
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        let fourCC = (String(bytes: bytes, encoding: .ascii) ?? "")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        switch fourCC {
        case "avc1", "avc3": return "h264"
        case "hvc1", "hev1": return "hevc"
        case "vp09": return "vp9"
        case "av01": return "av1"
        case "mp4a", "aac": return "aac"
        case ".mp3": return "mp3"
        case "lpcm", "sowt", "twos": return "pcm"
        case "flac": return "flac"
        case "alac": return "alac"
        case "opus": return "opus"
        default: return fourCC
        }
    }

    private static func rotationDegrees(from transform: CGAffineTransform) -> Int {
        let radians = atan2(Double(transform.b), Double(transform.a))
        let degrees = Int((radians * 180.0 / Double.pi).rounded())
        return ((degrees % 360) + 360) % 360
    }

    /// ISO 6709 as stored by cameras: `+37.3349-122.0090+010.000/`.
    private static func parseISO6709(_ text: String) -> GpsInfo? {
        var numbers: [Double] = []
        var current = ""
        for character in text {
            if character == "+" || character == "-" {
                if let value = Double(current) {
                    numbers.append(value)
                }
                current = String(character)
            } else if character.isNumber || character == "." {
                current.append(character)
            }
        }
        if let value = Double(current) {
            numbers.append(value)
        }
        guard numbers.count >= 2 else {
            return nil
        }
        let altitude: Double? = numbers.count >= 3 ? numbers[2] : nil
        return GpsInfo(latitude: numbers[0], longitude: numbers[1], altitude: altitude, timestamp: nil)
    }
}
