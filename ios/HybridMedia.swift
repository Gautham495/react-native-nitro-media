import Foundation
import NitroModules

/// The Nitro HybridObject. It only dispatches: the work lives in
/// ImageService / VideoService / AudioService.
final class HybridMedia: HybridMediaSpec {
    /// Image work is synchronous ImageIO code, so it runs on its own queue.
    private static let imageQueue = DispatchQueue(label: "com.margelo.nitro.media.image", qos: .userInitiated)

    private let imageService = ImageService()
    private let videoService = VideoService()
    private let audioService = AudioService()

    var isMp3EncoderAvailable: Bool {
        return AudioService.isMp3EncoderAvailable
    }

    // MARK: - Probe

    func probeImage(uri: String) throws -> Promise<ImageProbe> {
        let service = imageService
        return Promise.parallel(Self.imageQueue) {
            return try service.probe(uri: uri)
        }
    }

    func probeVideo(uri: String) throws -> Promise<VideoProbe> {
        let service = videoService
        return Promise.async {
            return try await service.probe(uri: uri)
        }
    }

    func probeAudio(uri: String) throws -> Promise<AudioProbe> {
        let service = audioService
        return Promise.async {
            return try await service.probe(uri: uri)
        }
    }

    // MARK: - Compress

    func compressImage(
        inputUri: String,
        outputUri: String,
        options: ImageCompressOptions
    ) throws -> Promise<CompressResult> {
        let service = imageService
        return Promise.parallel(Self.imageQueue) {
            return try service.compress(inputUri: inputUri, outputUri: outputUri, options: options)
        }
    }

    func compressVideo(
        inputUri: String,
        outputUri: String,
        options: VideoCompressOptions,
        onProgress: ((_ fraction: Double) -> Void)?
    ) throws -> Promise<CompressResult> {
        let service = videoService
        return Promise.async {
            return try await service.compress(
                inputUri: inputUri,
                outputUri: outputUri,
                options: options,
                onProgress: onProgress
            )
        }
    }

    func compressAudio(
        inputUri: String,
        outputUri: String,
        options: AudioCompressOptions,
        onProgress: ((_ fraction: Double) -> Void)?
    ) throws -> Promise<CompressResult> {
        let service = audioService
        return Promise.async {
            return try await service.compress(
                inputUri: inputUri,
                outputUri: outputUri,
                options: options,
                onProgress: onProgress
            )
        }
    }

    // MARK: - Metadata

    func writeImageMetadata(uri: String, metadata: WritableImageMetadata) throws -> Promise<Void> {
        let service = imageService
        return Promise.parallel(Self.imageQueue) {
            try service.writeMetadata(uri: uri, metadata: metadata)
        }
    }

    // MARK: - Cancellation

    func cancelCurrentVideoCompress() throws -> Bool {
        return videoService.cancelCurrent()
    }

    func cancelCurrentAudioCompress() throws -> Bool {
        return audioService.cancelCurrent()
    }
}
