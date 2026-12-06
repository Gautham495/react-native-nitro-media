package com.margelo.nitro.media

/** Errors surfaced to JS. The message is what the rejected Promise carries. */
internal sealed class MediaException(message: String) : Exception(message) {
    class InvalidUri(uri: String) : MediaException("Invalid URI: $uri")
    class FileNotFound(path: String) : MediaException("File not found: $path")
    class SameInputAndOutput(path: String) : MediaException("Input and output are the same file: $path")
    class ProbeFailed(reason: String) : MediaException("Probe failed: $reason")
    class CompressFailed(reason: String) : MediaException("Compress failed: $reason")
    class MetadataWriteFailed(reason: String) : MediaException("Metadata write failed: $reason")
    class UnsupportedFormat(reason: String) : MediaException("Unsupported format: $reason")
    class CodecNotAvailable(reason: String) : MediaException("Codec not available: $reason")
    class Busy(what: String) : MediaException("Another $what compression is already running")
    class Cancelled : MediaException("Cancelled")
}
