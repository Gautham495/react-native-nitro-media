import Foundation

/// Remembers the first failure reported by any of the queues that feed an
/// AVAssetWriter, so the others can stop and the caller gets one reason.
final class TranscodeFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var firstMessage: String?

    var message: String? {
        lock.lock()
        defer { lock.unlock() }
        return firstMessage
    }

    var hasFailed: Bool {
        return message != nil
    }

    func record(_ message: String) {
        lock.lock()
        if firstMessage == nil {
            firstMessage = message
        }
        lock.unlock()
    }
}
