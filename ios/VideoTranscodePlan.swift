@preconcurrency import AVFoundation
import Foundation

/// Every number a video transcode needs, already resolved from the caller's
/// options and the source file.
struct VideoTranscodePlan {
    let codec: AVVideoCodecType
    let fileType: AVFileType
    /// Output size in pixels, upright (rotation is baked into the frames).
    let width: Int
    let height: Int
    /// Output frame rate. Frames are produced at exactly this cadence.
    let fps: Double
    /// Average video bitrate, bits per second.
    let videoBitrate: Int
    /// AAC bitrate, bits per second.
    let audioBitrate: Int
    let keepAudio: Bool
}
