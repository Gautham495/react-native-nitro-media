@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Frame-timing facts measured from the start of a video track.
struct VideoTiming {
    /// Frames per second from the median frame spacing. 0 when unknown.
    let fps: Double
    /// True when more than 5% of frame gaps differ from the median by over 25%.
    let isVariableFrameRate: Bool

    static let unknown = VideoTiming(fps: 0, isVariableFrameRate: false)

    private static let maxSamples = 240
    private static let maxSeconds = 8.0

    /// Reads the presentation timestamps of the first frames (compressed
    /// samples, nothing is decoded) and derives fps and regularity.
    ///
    /// Samples come back in decode order, so with B-frames the timestamps
    /// are not monotonic. They are sorted before the gaps are measured.
    static func measure(asset: AVAsset, track: AVAssetTrack) -> VideoTiming {
        guard let reader = try? AVAssetReader(asset: asset) else {
            return .unknown
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return .unknown
        }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: maxSeconds, preferredTimescale: 600)
        )
        guard reader.startReading() else {
            return .unknown
        }
        defer { reader.cancelReading() }

        var timestamps: [Double] = []
        while timestamps.count < maxSamples, let sample = output.copyNextSampleBuffer() {
            let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if seconds.isFinite {
                timestamps.append(seconds)
            }
        }
        return from(timestamps: timestamps)
    }

    static func from(timestamps: [Double]) -> VideoTiming {
        let sorted = timestamps.sorted()
        var gaps: [Double] = []
        for index in 1..<max(sorted.count, 1) {
            let gap = sorted[index] - sorted[index - 1]
            if gap > 0 {
                gaps.append(gap)
            }
        }
        guard gaps.count >= 10 else {
            return .unknown
        }
        let median = gaps.sorted()[gaps.count / 2]
        guard median > 0 else {
            return .unknown
        }
        let irregularGaps = gaps.filter { abs($0 - median) > 0.25 * median }
        let irregularShare = Double(irregularGaps.count) / Double(gaps.count)
        return VideoTiming(fps: 1.0 / median, isVariableFrameRate: irregularShare > 0.05)
    }
}
