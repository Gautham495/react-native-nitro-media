import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image probe / compress / metadata, all through ImageIO.
///
/// ImageIO (not UIImage) because it reads and writes metadata dictionaries
/// directly and never needs the main thread.
final class ImageService: Sendable {

    // MARK: - Probe

    func probe(uri: String) throws -> ImageProbe {
        let url = try FileUtils.inputURL(from: uri)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw MediaError.probeFailed("ImageIO could not open \(url.lastPathComponent)")
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw MediaError.probeFailed("ImageIO could not read image properties")
        }

        let uti = (CGImageSourceGetType(source) as String?) ?? ""
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let exifAux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let gpsDictionary = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]

        let lens = (exif?[kCGImagePropertyExifLensModel] as? String)
            ?? (exifAux?[kCGImagePropertyExifAuxLensModel] as? String)
        let isoValues = exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber]

        return ImageProbe(
            format: Self.formatName(forUTI: uti),
            width: Self.double(properties[kCGImagePropertyPixelWidth]) ?? 0,
            height: Self.double(properties[kCGImagePropertyPixelHeight]) ?? 0,
            orientation: Self.double(properties[kCGImagePropertyOrientation]) ?? 1,
            hasAlpha: (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false,
            bitDepth: Self.double(properties[kCGImagePropertyDepth]) ?? 8,
            colorSpace: (properties[kCGImagePropertyProfileName] as? String) ?? "",
            fileSize: FileUtils.fileSize(at: url),
            make: tiff?[kCGImagePropertyTIFFMake] as? String,
            model: tiff?[kCGImagePropertyTIFFModel] as? String,
            lens: lens,
            iso: isoValues?.first?.doubleValue,
            shutterSpeed: Self.double(exif?[kCGImagePropertyExifExposureTime]),
            aperture: Self.double(exif?[kCGImagePropertyExifFNumber]),
            focalLength: Self.double(exif?[kCGImagePropertyExifFocalLength]),
            dateTaken: exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
            gps: gpsDictionary.flatMap { Self.parseGps($0) }
        )
    }

    // MARK: - Compress

    func compress(inputUri: String, outputUri: String, options: ImageCompressOptions) throws -> CompressResult {
        let start = Date()
        let inputURL = try FileUtils.inputURL(from: inputUri)

        let format = options.format ?? .jpeg
        let outputType = try Self.outputType(for: format)

        guard let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil) else {
            throw MediaError.compressFailed("ImageIO could not open the input image")
        }
        let sourceProperties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let sourceWidth = Self.double(sourceProperties[kCGImagePropertyPixelWidth]) ?? 0
        let sourceHeight = Self.double(sourceProperties[kCGImagePropertyPixelHeight]) ?? 0
        let sourceLongEdge = max(sourceWidth, sourceHeight)
        guard sourceLongEdge > 0 else {
            throw MediaError.compressFailed("Input image has no pixel dimensions")
        }

        // Never upscale.
        var targetLongEdge = sourceLongEdge
        if let maxDimension = options.maxDimension, maxDimension >= 1 {
            targetLongEdge = min(sourceLongEdge, maxDimension)
        }

        // The thumbnail API is used for every size, including "no resize",
        // because it is the one ImageIO call that bakes the EXIF orientation
        // into the pixels. The output is therefore always upright and is
        // tagged orientation = 1 below.
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(targetLongEdge.rounded()),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) else {
            throw MediaError.compressFailed("ImageIO could not decode the input image")
        }

        let outputURL = try FileUtils.outputURL(from: outputUri, input: inputURL)
        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, outputType, 1, nil) else {
            throw MediaError.compressFailed("ImageIO could not create the output file")
        }

        var outputProperties: [CFString: Any] = [:]
        if format != .png {
            let quality = min(max(options.quality ?? 80, 0), 100)
            outputProperties[kCGImageDestinationLossyCompressionQuality] = quality / 100.0
        }
        if options.preserveMetadata ?? true {
            let stripGps = options.stripGps ?? false
            let forwarded = Self.forwardableMetadata(from: sourceProperties, stripGps: stripGps)
            outputProperties.merge(forwarded) { _, new in new }
        }
        // Pixels are upright now, whatever the source said.
        outputProperties[kCGImagePropertyOrientation] = 1

        CGImageDestinationAddImage(destination, image, outputProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            FileUtils.removeIfExists(outputURL)
            throw MediaError.compressFailed("ImageIO could not write the output image")
        }

        return CompressResult(
            uri: outputURL.absoluteString,
            fileSize: FileUtils.fileSize(at: outputURL),
            elapsedMs: FileUtils.elapsedMs(since: start)
        )
    }

    // MARK: - Metadata write

    /// Updates metadata in place. First tries ImageIO's lossless path, which
    /// rewrites only the metadata blocks (JPEG, PNG, TIFF and, on current
    /// iOS, HEIC). If ImageIO refuses, falls back to re-encoding the image
    /// once with the new metadata.
    func writeMetadata(uri: String, metadata: WritableImageMetadata) throws {
        let url = try FileUtils.inputURL(from: uri)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) else {
            throw MediaError.metadataWriteFailed("ImageIO could not open \(url.lastPathComponent)")
        }

        let temporaryURL = url.deletingLastPathComponent()
            .appendingPathComponent(".nitromedia-\(UUID().uuidString).\(url.pathExtension)")
        defer { FileUtils.removeIfExists(temporaryURL) }

        let wroteLosslessly = Self.writeLosslessly(
            source: source, type: type, metadata: metadata, to: temporaryURL
        )
        if !wroteLosslessly {
            FileUtils.removeIfExists(temporaryURL)
            try Self.writeByReencoding(source: source, type: type, metadata: metadata, to: temporaryURL)
        }

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporaryURL)
        } catch {
            throw MediaError.metadataWriteFailed("Could not replace the original file: \(error.localizedDescription)")
        }
    }

    private static func writeLosslessly(
        source: CGImageSource,
        type: CFString,
        metadata: WritableImageMetadata,
        to url: URL
    ) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            return false
        }
        let tags = CGImageMetadataCreateMutable()
        var allTagsAccepted = true
        for (dictionary, values) in propertyUpdates(from: metadata) {
            for (property, value) in values {
                let accepted = CGImageMetadataSetValueMatchingImageProperty(
                    tags, dictionary, property, value as CFTypeRef
                )
                allTagsAccepted = allTagsAccepted && accepted
            }
        }
        guard allTagsAccepted else {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: tags,
            kCGImageDestinationMergeMetadata: true,
        ]
        var error: Unmanaged<CFError>?
        let succeeded = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error)
        error?.release()
        return succeeded
    }

    private static func writeByReencoding(
        source: CGImageSource,
        type: CFString,
        metadata: WritableImageMetadata,
        to url: URL
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw MediaError.metadataWriteFailed("ImageIO cannot write this image format")
        }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        for (dictionary, values) in propertyUpdates(from: metadata) {
            var merged = (properties[dictionary] as? [CFString: Any]) ?? [:]
            merged.merge(values) { _, new in new }
            properties[dictionary] = merged
        }
        if let orientation = metadata.orientation {
            properties[kCGImagePropertyOrientation] = Int(orientation)
        }
        // Only reached when the lossless path is unavailable; keep quality high.
        properties[kCGImageDestinationLossyCompressionQuality] = 0.92

        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaError.metadataWriteFailed("ImageIO could not write the updated image")
        }
    }

    /// The requested changes, grouped by ImageIO metadata dictionary.
    private static func propertyUpdates(from metadata: WritableImageMetadata) -> [CFString: [CFString: Any]] {
        var tiff: [CFString: Any] = [:]
        if let make = metadata.make { tiff[kCGImagePropertyTIFFMake] = make }
        if let model = metadata.model { tiff[kCGImagePropertyTIFFModel] = model }
        if let orientation = metadata.orientation { tiff[kCGImagePropertyTIFFOrientation] = Int(orientation) }

        var exif: [CFString: Any] = [:]
        if let lens = metadata.lens { exif[kCGImagePropertyExifLensModel] = lens }
        if let iso = metadata.iso { exif[kCGImagePropertyExifISOSpeedRatings] = [Int(iso)] }
        if let shutterSpeed = metadata.shutterSpeed { exif[kCGImagePropertyExifExposureTime] = shutterSpeed }
        if let aperture = metadata.aperture { exif[kCGImagePropertyExifFNumber] = aperture }
        if let focalLength = metadata.focalLength { exif[kCGImagePropertyExifFocalLength] = focalLength }
        if let dateTaken = metadata.dateTaken {
            exif[kCGImagePropertyExifDateTimeOriginal] = dateTaken
            exif[kCGImagePropertyExifDateTimeDigitized] = dateTaken
        }

        var updates: [CFString: [CFString: Any]] = [:]
        if !tiff.isEmpty { updates[kCGImagePropertyTIFFDictionary] = tiff }
        if !exif.isEmpty { updates[kCGImagePropertyExifDictionary] = exif }
        if let gps = metadata.gps { updates[kCGImagePropertyGPSDictionary] = serializeGps(gps) }
        return updates
    }

    // MARK: - Helpers

    /// ImageIO decodes WebP but has shipped no WebP encoder, so the list of
    /// writable types is checked at runtime instead of assumed.
    private static func outputType(for format: ImageFormat) throws -> CFString {
        let type: UTType
        switch format {
        case .jpeg: type = .jpeg
        case .png: type = .png
        case .webp: type = .webP
        }
        let writableTypes = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        guard writableTypes.contains(type.identifier) else {
            throw MediaError.codecNotAvailable(
                "This iOS version cannot encode \(type.identifier). Use 'jpeg' or 'png'."
            )
        }
        return type.identifier as CFString
    }

    /// Metadata that is still true after re-encoding. Orientation and pixel
    /// dimensions are dropped because the output pixels changed.
    private static func forwardableMetadata(
        from properties: [CFString: Any],
        stripGps: Bool
    ) -> [CFString: Any] {
        var forwarded: [CFString: Any] = [:]
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            forwarded[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            forwarded[kCGImagePropertyExifDictionary] = exif
        }
        if let exifAux = properties[kCGImagePropertyExifAuxDictionary] {
            forwarded[kCGImagePropertyExifAuxDictionary] = exifAux
        }
        if let iptc = properties[kCGImagePropertyIPTCDictionary] {
            forwarded[kCGImagePropertyIPTCDictionary] = iptc
        }
        if !stripGps, let gps = properties[kCGImagePropertyGPSDictionary] {
            forwarded[kCGImagePropertyGPSDictionary] = gps
        }
        return forwarded
    }

    private static func double(_ value: Any?) -> Double? {
        return (value as? NSNumber)?.doubleValue
    }

    private static func formatName(forUTI uti: String) -> String {
        let lowercased = uti.lowercased()
        if lowercased.contains("jpeg") { return "jpeg" }
        if lowercased.contains("png") { return "png" }
        if lowercased.contains("heic") { return "heic" }
        if lowercased.contains("heif") { return "heif" }
        if lowercased.contains("webp") { return "webp" }
        if lowercased.contains("gif") { return "gif" }
        if lowercased.contains("tiff") { return "tiff" }
        if lowercased.contains("avif") { return "avif" }
        return lowercased
    }

    /// EXIF stores GPS as unsigned degrees plus N/S/E/W reference letters and
    /// a `YYYY:MM:DD` date stamp. JS gets signed degrees and ISO 8601.
    private static func parseGps(_ dictionary: [CFString: Any]) -> GpsInfo? {
        guard let latitude = double(dictionary[kCGImagePropertyGPSLatitude]),
              let longitude = double(dictionary[kCGImagePropertyGPSLongitude]) else {
            return nil
        }
        let latitudeRef = (dictionary[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N"
        let longitudeRef = (dictionary[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"

        var altitude: Double?
        if let rawAltitude = double(dictionary[kCGImagePropertyGPSAltitude]) {
            let belowSeaLevel = double(dictionary[kCGImagePropertyGPSAltitudeRef]) == 1
            altitude = belowSeaLevel ? -rawAltitude : rawAltitude
        }

        var timestamp: String?
        if let dateStamp = dictionary[kCGImagePropertyGPSDateStamp] as? String,
           let timeStamp = dictionary[kCGImagePropertyGPSTimeStamp] as? String {
            let isoDate = dateStamp.replacingOccurrences(of: ":", with: "-")
            timestamp = "\(isoDate)T\(timeStamp)Z"
        }

        return GpsInfo(
            latitude: latitudeRef.uppercased() == "S" ? -latitude : latitude,
            longitude: longitudeRef.uppercased() == "W" ? -longitude : longitude,
            altitude: altitude,
            timestamp: timestamp
        )
    }

    private static func serializeGps(_ gps: GpsInfo) -> [CFString: Any] {
        var dictionary: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(gps.latitude),
            kCGImagePropertyGPSLatitudeRef: gps.latitude < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(gps.longitude),
            kCGImagePropertyGPSLongitudeRef: gps.longitude < 0 ? "W" : "E",
        ]
        if let altitude = gps.altitude {
            dictionary[kCGImagePropertyGPSAltitude] = abs(altitude)
            dictionary[kCGImagePropertyGPSAltitudeRef] = altitude < 0 ? 1 : 0
        }
        if let timestamp = gps.timestamp {
            let parts = timestamp.split(separator: "T", maxSplits: 1)
            if parts.count == 2 {
                let time = parts[1].replacingOccurrences(of: "Z", with: "")
                dictionary[kCGImagePropertyGPSDateStamp] = parts[0].replacingOccurrences(of: "-", with: ":")
                dictionary[kCGImagePropertyGPSTimeStamp] = String(time.prefix(8))
            }
        }
        return dictionary
    }
}
