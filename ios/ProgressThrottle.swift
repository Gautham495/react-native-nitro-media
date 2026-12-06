import Foundation

/// Forwards progress to JS at most once per percent, and never past 99%:
/// the final 1.0 is sent by the caller once the output file is complete.
/// Used from a single encode queue at a time.
final class ProgressThrottle: @unchecked Sendable {
    private let onProgress: ((Double) -> Void)?
    private var lastReported = 0.0

    init(_ onProgress: ((Double) -> Void)?) {
        self.onProgress = onProgress
    }

    func report(seconds: Double, of duration: Double) {
        guard let onProgress, duration > 0, seconds.isFinite else {
            return
        }
        let fraction = min(max(seconds / duration, 0), 0.99)
        if fraction - lastReported >= 0.01 {
            lastReported = fraction
            onProgress(fraction)
        }
    }
}
