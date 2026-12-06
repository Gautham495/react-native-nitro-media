package com.margelo.nitro.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Image probe / compress / metadata.
 *
 * Decoding is BitmapFactory, encoding is Bitmap.compress, metadata is
 * androidx ExifInterface (reads JPEG, PNG, WebP, HEIF, AVIF; writes JPEG,
 * PNG, WebP).
 */
internal class ImageService(private val context: Context) {

    // region Probe

    suspend fun probe(uri: String): ImageProbe = withContext(Dispatchers.IO) {
        FileUtils.input(context, uri).use { input ->
            val file = input.file
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                throw MediaException.ProbeFailed("${file.name} is not an image this device can decode")
            }
            val format = formatName(bounds.outMimeType, file.extension)
            val exif = runCatching { ExifInterface(file.absolutePath) }.getOrNull()

            ImageProbe(
                format = format,
                width = bounds.outWidth.toDouble(),
                height = bounds.outHeight.toDouble(),
                orientation = (exif?.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
                    ?: ExifInterface.ORIENTATION_NORMAL).coerceIn(1, 8).toDouble(),
                hasAlpha = format != "jpeg" && decodesWithAlpha(file, bounds),
                // BitmapFactory does not report bit depth.
                bitDepth = 8.0,
                colorSpace = colorSpaceName(bounds),
                fileSize = file.length().toDouble(),
                make = exif?.getAttribute(ExifInterface.TAG_MAKE),
                model = exif?.getAttribute(ExifInterface.TAG_MODEL),
                lens = exif?.getAttribute(ExifInterface.TAG_LENS_MODEL),
                iso = exif?.getAttributeInt(ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY, 0)
                    ?.takeIf { it > 0 }?.toDouble(),
                shutterSpeed = exif?.getAttributeDouble(ExifInterface.TAG_EXPOSURE_TIME, 0.0)?.takeIf { it > 0 },
                aperture = exif?.getAttributeDouble(ExifInterface.TAG_F_NUMBER, 0.0)?.takeIf { it > 0 },
                focalLength = exif?.getAttributeDouble(ExifInterface.TAG_FOCAL_LENGTH, 0.0)?.takeIf { it > 0 },
                dateTaken = exif?.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL),
                gps = exif?.let { readGps(it) }
            )
        }
    }

    // endregion

    // region Compress

    suspend fun compress(
        inputUri: String,
        outputUri: String,
        options: ImageCompressOptions
    ): CompressResult = withContext(Dispatchers.IO) {
        val start = System.nanoTime()
        FileUtils.input(context, inputUri).use { input ->
            val inputFile = input.file
            val format = options.format ?: ImageFormat.JPEG
            val quality = (options.quality ?: 80.0).roundToInt().coerceIn(0, 100)

            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(inputFile.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                throw MediaException.CompressFailed("${inputFile.name} is not an image this device can decode")
            }
            val sourceLongEdge = max(bounds.outWidth, bounds.outHeight)
            // Never upscale.
            val targetLongEdge = options.maxDimension
                ?.takeIf { it >= 1 }
                ?.roundToInt()
                ?.coerceAtMost(sourceLongEdge)
                ?: sourceLongEdge

            val sourceExif = runCatching { ExifInterface(inputFile.absolutePath) }.getOrNull()
            val orientation = sourceExif
                ?.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
                ?: ExifInterface.ORIENTATION_NORMAL

            val outputFile = FileUtils.output(context, outputUri, inputFile)
            var bitmap: Bitmap? = null
            try {
                // Subsampled decode keeps memory proportional to the target
                // size instead of the source size.
                val decodeOptions = BitmapFactory.Options().apply {
                    inSampleSize = sampleSizeFor(sourceLongEdge, targetLongEdge)
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                var working = BitmapFactory.decodeFile(inputFile.absolutePath, decodeOptions)
                    ?: throw MediaException.CompressFailed("Could not decode ${inputFile.name}")
                bitmap = working

                val longEdge = max(working.width, working.height)
                if (longEdge > targetLongEdge) {
                    val scale = targetLongEdge.toFloat() / longEdge
                    val scaled = Bitmap.createScaledBitmap(
                        working,
                        max(1, (working.width * scale).roundToInt()),
                        max(1, (working.height * scale).roundToInt()),
                        true
                    )
                    if (scaled !== working) working.recycle()
                    working = scaled
                    bitmap = working
                }

                // Bake the EXIF orientation into the pixels; the output is
                // tagged "upright" below. Same contract as iOS.
                val upright = applyOrientation(working, orientation)
                if (upright !== working) working.recycle()
                working = upright
                bitmap = working

                FileOutputStream(outputFile).use { stream ->
                    if (!working.compress(compressFormat(format), quality, stream)) {
                        throw MediaException.CompressFailed("The encoder refused the image")
                    }
                }
            } catch (e: OutOfMemoryError) {
                outputFile.delete()
                throw MediaException.CompressFailed(
                    "Not enough memory to process ${bounds.outWidth}x${bounds.outHeight} pixels. " +
                        "Pass maxDimension to decode at a smaller size."
                )
            } catch (e: Exception) {
                outputFile.delete()
                throw e
            } finally {
                bitmap?.recycle()
            }

            if ((options.preserveMetadata ?: true) && sourceExif != null) {
                copyExif(sourceExif, outputFile, stripGps = options.stripGps ?: false)
            }

            CompressResult(
                uri = FileUtils.toUri(outputFile),
                fileSize = outputFile.length().toDouble(),
                elapsedMs = FileUtils.elapsedMs(start)
            )
        }
    }

    // endregion

    // region Metadata write

    suspend fun writeMetadata(uri: String, metadata: WritableImageMetadata): Unit = withContext(Dispatchers.IO) {
        val file = FileUtils.editableFile(context, uri)
        val extension = file.extension.lowercase(Locale.US)
        if (extension !in WRITABLE_EXTENSIONS) {
            throw MediaException.UnsupportedFormat(
                "ExifInterface can write metadata to JPEG, PNG and WebP only, not .$extension. " +
                    "Compress to one of those first."
            )
        }
        val exif = try {
            ExifInterface(file.absolutePath)
        } catch (e: Exception) {
            throw MediaException.MetadataWriteFailed("Could not read ${file.name}: ${e.message}")
        }

        metadata.orientation?.let {
            exif.setAttribute(ExifInterface.TAG_ORIENTATION, it.roundToInt().coerceIn(1, 8).toString())
        }
        metadata.make?.let { exif.setAttribute(ExifInterface.TAG_MAKE, it) }
        metadata.model?.let { exif.setAttribute(ExifInterface.TAG_MODEL, it) }
        metadata.lens?.let { exif.setAttribute(ExifInterface.TAG_LENS_MODEL, it) }
        metadata.iso?.let { exif.setAttribute(ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY, it.roundToInt().toString()) }
        // ExifInterface converts decimal strings to rationals for these two tags...
        metadata.shutterSpeed?.let { exif.setAttribute(ExifInterface.TAG_EXPOSURE_TIME, it.toString()) }
        metadata.aperture?.let { exif.setAttribute(ExifInterface.TAG_F_NUMBER, it.toString()) }
        // ...but not for focal length, which must be passed as a rational.
        metadata.focalLength?.let {
            exif.setAttribute(ExifInterface.TAG_FOCAL_LENGTH, "${(it * 1000).roundToLong()}/1000")
        }
        metadata.dateTaken?.let {
            exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, it)
            exif.setAttribute(ExifInterface.TAG_DATETIME_DIGITIZED, it)
        }
        metadata.gps?.let { writeGps(exif, it) }

        try {
            exif.saveAttributes()
        } catch (e: Exception) {
            throw MediaException.MetadataWriteFailed("Could not save ${file.name}: ${e.message}")
        }
    }

    // endregion

    // region Helpers

    private fun compressFormat(format: ImageFormat): Bitmap.CompressFormat = when (format) {
        ImageFormat.JPEG -> Bitmap.CompressFormat.JPEG
        ImageFormat.PNG -> Bitmap.CompressFormat.PNG
        ImageFormat.WEBP ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION")
                Bitmap.CompressFormat.WEBP
            }
    }

    /** Largest power of two that still leaves the decoded long edge >= target. */
    private fun sampleSizeFor(sourceLongEdge: Int, targetLongEdge: Int): Int {
        var sampleSize = 1
        while (sourceLongEdge / (sampleSize * 2) >= targetLongEdge) {
            sampleSize *= 2
        }
        return sampleSize
    }

    private fun applyOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.setRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.setRotate(-90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    /** Whether the file's pixels carry an alpha channel, from a tiny decode. */
    private fun decodesWithAlpha(file: File, bounds: BitmapFactory.Options): Boolean {
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSizeFor(max(bounds.outWidth, bounds.outHeight), 64)
        }
        val thumbnail = runCatching { BitmapFactory.decodeFile(file.absolutePath, options) }.getOrNull()
            ?: return false
        val hasAlpha = thumbnail.hasAlpha()
        thumbnail.recycle()
        return hasAlpha
    }

    private fun colorSpaceName(bounds: BitmapFactory.Options): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return bounds.outColorSpace?.name ?: ""
        }
        return ""
    }

    private fun formatName(mimeType: String?, extension: String): String {
        val mime = mimeType?.lowercase(Locale.US) ?: ""
        return when {
            mime.contains("jpeg") -> "jpeg"
            mime.contains("png") -> "png"
            mime.contains("webp") -> "webp"
            mime.contains("heic") -> "heic"
            mime.contains("heif") -> "heif"
            mime.contains("avif") -> "avif"
            mime.contains("gif") -> "gif"
            else -> extension.lowercase(Locale.US)
        }
    }

    /**
     * Copies the tags that are still true after re-encoding. Orientation is
     * reset because the pixels were rotated upright; pixel dimensions are
     * left to the encoder.
     */
    private fun copyExif(source: ExifInterface, destination: File, stripGps: Boolean) {
        val target = runCatching { ExifInterface(destination.absolutePath) }.getOrNull() ?: return
        for (tag in COPIED_TAGS) {
            source.getAttribute(tag)?.let { target.setAttribute(tag, it) }
        }
        if (!stripGps) {
            for (tag in COPIED_GPS_TAGS) {
                source.getAttribute(tag)?.let { target.setAttribute(tag, it) }
            }
        }
        target.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
        // The image itself is already written; losing metadata is not a
        // reason to fail the whole compression.
        runCatching { target.saveAttributes() }
    }

    private fun readGps(exif: ExifInterface): GpsInfo? {
        val latLong = exif.latLong ?: return null
        val altitude = exif.getAltitude(Double.NaN).takeIf { !it.isNaN() }
        val timestamp = exif.gpsDateTime?.let { millis ->
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
                .apply { timeZone = TimeZone.getTimeZone("UTC") }
                .format(millis)
        }
        return GpsInfo(latitude = latLong[0], longitude = latLong[1], altitude = altitude, timestamp = timestamp)
    }

    /** JS passes ISO 8601 (`2026-10-05T14:30:00Z`); EXIF wants `2026:10:05` and `14:30:00`. */
    private fun writeGps(exif: ExifInterface, gps: GpsInfo) {
        exif.setLatLong(gps.latitude, gps.longitude)
        gps.altitude?.let { exif.setAltitude(it) }
        gps.timestamp?.let { timestamp ->
            val parts = timestamp.split("T", limit = 2)
            if (parts.size == 2) {
                exif.setAttribute(ExifInterface.TAG_GPS_DATESTAMP, parts[0].replace('-', ':'))
                exif.setAttribute(ExifInterface.TAG_GPS_TIMESTAMP, parts[1].removeSuffix("Z").take(8))
            }
        }
    }

    // endregion

    private companion object {
        val WRITABLE_EXTENSIONS = setOf("jpg", "jpeg", "png", "webp")

        val COPIED_TAGS = listOf(
            ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL,
            ExifInterface.TAG_SOFTWARE,
            ExifInterface.TAG_ARTIST,
            ExifInterface.TAG_COPYRIGHT,
            ExifInterface.TAG_IMAGE_DESCRIPTION,
            ExifInterface.TAG_USER_COMMENT,
            ExifInterface.TAG_DATETIME,
            ExifInterface.TAG_DATETIME_ORIGINAL,
            ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_OFFSET_TIME,
            ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
            ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
            ExifInterface.TAG_SUBSEC_TIME,
            ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
            ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
            ExifInterface.TAG_LENS_MAKE,
            ExifInterface.TAG_LENS_MODEL,
            ExifInterface.TAG_EXPOSURE_TIME,
            ExifInterface.TAG_F_NUMBER,
            ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
            ExifInterface.TAG_FOCAL_LENGTH,
            ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
            ExifInterface.TAG_EXPOSURE_PROGRAM,
            ExifInterface.TAG_EXPOSURE_BIAS_VALUE,
            ExifInterface.TAG_METERING_MODE,
            ExifInterface.TAG_WHITE_BALANCE,
            ExifInterface.TAG_FLASH,
            ExifInterface.TAG_SCENE_CAPTURE_TYPE
        )

        val COPIED_GPS_TAGS = listOf(
            ExifInterface.TAG_GPS_LATITUDE,
            ExifInterface.TAG_GPS_LATITUDE_REF,
            ExifInterface.TAG_GPS_LONGITUDE,
            ExifInterface.TAG_GPS_LONGITUDE_REF,
            ExifInterface.TAG_GPS_ALTITUDE,
            ExifInterface.TAG_GPS_ALTITUDE_REF,
            ExifInterface.TAG_GPS_TIMESTAMP,
            ExifInterface.TAG_GPS_DATESTAMP,
            ExifInterface.TAG_GPS_PROCESSING_METHOD,
            ExifInterface.TAG_GPS_H_POSITIONING_ERROR
        )
    }
}
