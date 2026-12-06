import Foundation

/// Errors surfaced to JS. Nitro builds the JS error message from
/// `String(describing:)`, so `description` is what callers see.
enum MediaError: Error, LocalizedError, CustomStringConvertible {
    case invalidUri(String)
    case fileNotFound(String)
    case sameInputAndOutput(String)
    case probeFailed(String)
    case compressFailed(String)
    case metadataWriteFailed(String)
    case unsupportedFormat(String)
    case codecNotAvailable(String)
    case busy(String)
    case cancelled

    var description: String {
        switch self {
        case .invalidUri(let uri): return "Invalid URI: \(uri)"
        case .fileNotFound(let path): return "File not found: \(path)"
        case .sameInputAndOutput(let path): return "Input and output are the same file: \(path)"
        case .probeFailed(let reason): return "Probe failed: \(reason)"
        case .compressFailed(let reason): return "Compress failed: \(reason)"
        case .metadataWriteFailed(let reason): return "Metadata write failed: \(reason)"
        case .unsupportedFormat(let reason): return "Unsupported format: \(reason)"
        case .codecNotAvailable(let reason): return "Codec not available: \(reason)"
        case .busy(let what): return "Another \(what) compression is already running"
        case .cancelled: return "Cancelled"
        }
    }

    var errorDescription: String? { description }
}
