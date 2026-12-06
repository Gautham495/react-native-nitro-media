@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Video transcoding with explicit size, frame rate and bitrate:
/// AVAssetReader (decode + scale + rotate) -> AVAssetWriter (hardware encode).
///
/// `AVAssetExportSession` presets cannot set a bitrate or frame rate, so this
/// pipeline is used instead. The video goes through a video composition,
/// which does three jobs at once: it scales to the target size, bakes the
/// rotation into the pixels, and emits frames at a constant frame rate.
/// Audio is decoded to PCM and re-encoded as AAC.
enum VideoTranscoder {
    private static let videoQueue = DispatchQueue(label: "com.margelo.nitro.media.video.frames", qos: .userInitiated)
    private static let audioQueue = DispatchQueue(label: "com.margelo.nitro.media.video.audio", qos: .userInitiated)
    private static let finishQueue = DispatchQueue(label: "com.margelo.nitro.media.video.finish", qos: .userInitiated)

    /// Devices without a hardware HEVC encoder do not list the HEVC presets.
    static var canEncodeHEVC: Bool {
        return AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVCHighestQuality)
    }

    static func run(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        plan: VideoTranscodePlan,
        outputURL: URL,
        flag: CancelFlag,
        onProgress: ((Double) -> Void)?
    ) async throws {
        let duration = try await asset.load(.duration)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)

        // MARK: Reader

        let reader = try AVAssetReader(asset: asset)

        let composition = makeComposition(
            videoTrack: videoTrack,
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            duration: duration,
            plan: plan
        )
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
        )
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw MediaError.compressFailed("Could not attach the video decoder")
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        var audioSettings: [String: Any]?
        if plan.keepAudio, let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
            var sourceSampleRate = 44_100
            var sourceChannels = 2
            if let format = try await audioTrack.load(.formatDescriptions).first,
               let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                sourceSampleRate = Int(description.mSampleRate)
                sourceChannels = Int(description.mChannelsPerFrame)
            }
            let sampleRate = AudioFormatMath.nearestSampleRate(to: sourceSampleRate)
            let channels = AudioFormatMath.outputChannels(requested: sourceChannels)

            let output = AVAssetReaderTrackOutput(
                track: audioTrack,
                outputSettings: PcmSource.readerSettings(sampleRate: sampleRate, channels: channels)
            )
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
                audioSettings = AacEncoder.writerSettings(
                    sampleRate: sampleRate, channels: channels, bitrate: plan.audioBitrate
                )
            }
        }

        // MARK: Writer

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: plan.fileType)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = await carriedMetadata(from: asset)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.videoBitrate,
            AVVideoExpectedSourceFrameRateKey: Int(plan.fps.rounded()),
            // A keyframe at least every two seconds keeps seeking responsive.
            AVVideoMaxKeyFrameIntervalKey: max(1, Int((plan.fps * 2).rounded())),
        ]
        if plan.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        // Checked first: AVAssetWriterInput raises an Objective-C exception
        // (a crash) for settings it cannot apply.
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw MediaError.compressFailed(
                "This device cannot encode \(plan.width)x\(plan.height) \(plan.codec.rawValue) at \(plan.videoBitrate) bit/s"
            )
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw MediaError.compressFailed("Could not attach the video encoder")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        // MARK: Run

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "unknown error"
            throw MediaError.compressFailed("Could not start decoding: \(reason)")
        }
        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "unknown error"
            reader.cancelReading()
            throw MediaError.compressFailed("Could not start encoding: \(reason)")
        }
        writer.startSession(atSourceTime: .zero)

        let failure = TranscodeFailure()
        let progress = ProgressThrottle(onProgress)
        let durationSeconds = duration.seconds.isFinite ? duration.seconds : 0

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()

            group.enter()
            pump(
                from: videoOutput, into: videoInput, on: videoQueue,
                writer: writer, flag: flag, failure: failure,
                onSample: { seconds in progress.report(seconds: seconds, of: durationSeconds) },
                done: { group.leave() }
            )

            if let audioOutput, let audioInput {
                group.enter()
                pump(
                    from: audioOutput, into: audioInput, on: audioQueue,
                    writer: writer, flag: flag, failure: failure,
                    onSample: nil,
                    done: { group.leave() }
                )
            }

            group.notify(queue: finishQueue) {
                if flag.isCancelled {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: MediaError.cancelled)
                    return
                }
                if let message = failure.message {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: MediaError.compressFailed(message))
                    return
                }
                if reader.status == .failed {
                    let reason = reader.error?.localizedDescription ?? "unknown error"
                    writer.cancelWriting()
                    continuation.resume(throwing: MediaError.compressFailed("Decode failed: \(reason)"))
                    return
                }
                writer.finishWriting {
                    if writer.status == .completed {
                        continuation.resume()
                    } else {
                        let reason = writer.error?.localizedDescription ?? "unknown error"
                        continuation.resume(throwing: MediaError.compressFailed("Encode failed: \(reason)"))
                    }
                }
            }
        }
    }

    // MARK: - Pieces

    /// Moves samples from one reader output to one writer input until the
    /// output runs dry, a failure is recorded, or the job is cancelled.
    /// `done` is called exactly once, after `markAsFinished()`; the writer
    /// never calls the block again after that.
    private static func pump(
        from output: AVAssetReaderOutput,
        into input: AVAssetWriterInput,
        on queue: DispatchQueue,
        writer: AVAssetWriter,
        flag: CancelFlag,
        failure: TranscodeFailure,
        onSample: ((Double) -> Void)?,
        done: @escaping () -> Void
    ) {
        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData {
                if flag.isCancelled || failure.hasFailed {
                    input.markAsFinished()
                    done()
                    return
                }
                guard let sample = output.copyNextSampleBuffer() else {
                    input.markAsFinished()
                    done()
                    return
                }
                guard input.append(sample) else {
                    let reason = writer.error?.localizedDescription ?? "unknown error"
                    failure.record("Encode failed: \(reason)")
                    input.markAsFinished()
                    done()
                    return
                }
                onSample?(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            }
        }
    }

    /// The camera metadata worth keeping: when, where, and on what device.
    /// Only QuickTime-keyspace items are carried over (that is how iPhone
    /// recordings store them); both .mp4 and .mov accept those.
    private static func carriedMetadata(from asset: AVAsset) async -> [AVMetadataItem] {
        guard let items = try? await asset.load(.metadata) else {
            return []
        }
        let kept: [AVMetadataIdentifier] = [
            .quickTimeMetadataCreationDate,
            .quickTimeMetadataLocationISO6709,
            .quickTimeMetadataMake,
            .quickTimeMetadataModel,
            .quickTimeMetadataSoftware,
        ]
        return kept.flatMap { identifier in
            AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier)
        }
    }

    /// A composition that renders the track upright, scaled to the plan's
    /// size, at the plan's frame rate.
    private static func makeComposition(
        videoTrack: AVAssetTrack,
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        duration: CMTime,
        plan: VideoTranscodePlan
    ) -> AVMutableVideoComposition {
        // Where the frame lands after the track's own rotation. Rotations
        // can leave it at a negative origin, so it is moved back to (0, 0)
        // before scaling to the output size.
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let scaleX = CGFloat(plan.width) / max(displayRect.width, 1)
        let scaleY = CGFloat(plan.height) / max(displayRect.height, 1)
        let transform = preferredTransform
            .concatenating(CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY))
            .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layer.setTransform(transform, at: .zero)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]

        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = CGSize(width: plan.width, height: plan.height)
        // 1000 / (fps * 1000) keeps fractional rates such as 29.97 exact enough.
        // Render in Rec. 709 so HDR (HLG / Dolby Vision) sources come out as
        // ordinary SDR that every player and browser shows correctly.
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        composition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((plan.fps * 1000).rounded()))
        return composition
    }
}
