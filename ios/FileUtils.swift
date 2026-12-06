import Foundation

enum FileUtils {
    /// Accepts `file://` URLs, absolute paths, and paths relative to the
    /// app's Documents directory.
    private static func resolve(_ uri: String) throws -> URL {
        if uri.isEmpty {
            throw MediaError.invalidUri(uri)
        }
        if uri.hasPrefix("file://") {
            // Well-formed (percent-encoded) file URLs parse directly. Raw
            // paths with spaces behind a file:// prefix do not, so fall back
            // to treating the remainder as a plain path.
            if let url = URL(string: uri), url.isFileURL {
                return url
            }
            let path = String(uri.dropFirst("file://".count))
            return URL(fileURLWithPath: path.removingPercentEncoding ?? path)
        }
        if uri.hasPrefix("/") {
            return URL(fileURLWithPath: uri)
        }
        if uri.contains("://") {
            // ph://, assets-library://, http(s):// are not files on disk.
            throw MediaError.invalidUri("\(uri) (only local files are supported)")
        }
        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return documents.appendingPathComponent(uri)
    }

    static func inputURL(from uri: String) throws -> URL {
        let url = try resolve(uri)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MediaError.fileNotFound(url.path)
        }
        return url
    }

    /// Resolves the output location, creates its parent directory, and
    /// removes any file already there (AVFoundation writers refuse to
    /// overwrite). Throws when the output would replace the input.
    static func outputURL(from uri: String, input: URL) throws -> URL {
        let url = try resolve(uri)
        if url.standardizedFileURL.path == input.standardizedFileURL.path {
            throw MediaError.sameInputAndOutput(url.path)
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        return url
    }

    static func removeIfExists(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func fileSize(at url: URL) -> Double {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.doubleValue
        return size ?? 0
    }

    static func elapsedMs(since start: Date) -> Double {
        return Date().timeIntervalSince(start) * 1000.0
    }
}
