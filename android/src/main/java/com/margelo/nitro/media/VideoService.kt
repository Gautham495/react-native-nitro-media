package com.margelo.nitro.media

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Video probe and compression (Media3 Transformer, hardware MediaCodec).
 *
 * The one rule that matters here: Transformer copies a track through
 * untouched ("transmuxes") whenever nothing forces a re-encode. Requesting
 * H.264 for an H.264 input with default encoder settings therefore produces
 * a same-size file. Explicit video and audio bitrates are always set below,
 * which makes Transformer re-encode every time.
 */
@OptIn(UnstableApi::class)
internal class VideoService(
    private val context: Context,
    scope: CoroutineScope
) {
    private val runner = TransformerRunner(scope, "video")

    // region Probe

    suspend fun probe(uri: String): VideoProbe = withContext(Dispatchers.IO) {
        FileUtils.input(context, uri).use { input -> probe(input.file) }
    }

    private fun probe(file: File): VideoProbe {
        var videoTrackIndex = -1
        var videoMime = ""
        var audioFormat: MediaFormat? = null

        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/") && videoTrackIndex < 0) {
                    videoTrackIndex = index
                    videoMime = mime
                } else if (mime.startsWith("audio/") && audioFormat == null) {
                    audioFormat = format
                }
            }
        } catch (e: Exception) {
            throw MediaException.ProbeFailed("Could not read ${file.name}: ${e.message}")
        } finally {
            extractor.release()
        }
        if (videoTrackIndex < 0) {
            throw MediaException.ProbeFailed("No video track in ${file.name}")
        }

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            fun text(key: Int): String? = retriever.extractMetadata(key)

            val storedWidth = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val storedHeight = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rotation = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            val isSideways = rotation == 90 || rotation == 270
            val durationMs = text(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L

            val timing = VideoTiming.measure(file, videoTrackIndex)
            val audio = audioFormat

            return VideoProbe(
                container = file.extension.lowercase(Locale.US),
                codec = videoCodecName(videoMime),
                width = (if (isSideways) storedHeight else storedWidth).toDouble(),
                height = (if (isSideways) storedWidth else storedHeight).toDouble(),
                rotation = rotation.toDouble(),
                duration = durationMs / 1000.0,
                bitrate = text(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toDoubleOrNull() ?: 0.0,
                fps = timing.fps,
                isVariableFrameRate = timing.isVariableFrameRate,
                hasAudio = audio != null,
                audioCodec = audio?.getString(MediaFormat.KEY_MIME)?.let { AudioService.audioCodecName(it) },
                audioChannels = audio?.intOrNull(MediaFormat.KEY_CHANNEL_COUNT)?.toDouble(),
                audioSampleRate = audio?.intOrNull(MediaFormat.KEY_SAMPLE_RATE)?.toDouble(),
                audioBitrate = audio?.intOrNull(MediaFormat.KEY_BIT_RATE)?.toDouble(),
                fileSize = file.length().toDouble(),
                dateTaken = text(MediaMetadataRetriever.METADATA_KEY_DATE)?.let { toIso8601(it) },
                // The platform retriever exposes no camera make/model for video.
                make = null,
                model = null,
                gps = text(MediaMetadataRetriever.METADATA_KEY_LOCATION)?.let { parseIso6709(it) }
            )
        } catch (e: MediaException) {
            throw e
        } catch (e: Exception) {
            throw MediaException.ProbeFailed("Could not read ${file.name}: ${e.message}")
        } finally {
            retriever.release()
        }
    }

    // endregion

    // region Compress

    suspend fun compress(
        inputUri: String,
        outputUri: String,
        options: VideoCompressOptions,
        onProgress: ((Double) -> Unit)?
    ): CompressResult {
        val start = System.nanoTime()
        if (options.container == VideoContainer.MOV) {
            throw MediaException.UnsupportedFormat("Android cannot write .mov. Use container 'mp4'.")
        }

        return FileUtils.input(context, inputUri).use { input ->
            val source = withContext(Dispatchers.IO) { probe(input.file) }
            val output = FileUtils.output(context, outputUri, input.file)

            val codec = options.codec ?: VideoCodec.H264
            val keepAudio = options.keepAudio ?: true

            // Output size: cap the long edge, never upscale, keep dimensions even.
            val sourceWidth = source.width.roundToInt()
            val sourceHeight = source.height.roundToInt()
            val sourceLongEdge = max(sourceWidth, sourceHeight)
            val sourceShortEdge = min(sourceWidth, sourceHeight)
            if (sourceShortEdge <= 0) {
                throw MediaException.CompressFailed("${input.file.name} reports no video dimensions")
            }
            val maxDimension = options.maxDimension?.roundToInt()?.takeIf { it in 16 until sourceLongEdge }
            val scale = if (maxDimension != null) maxDimension.toDouble() / sourceLongEdge else 1.0
            val targetShortEdge = even((sourceShortEdge * scale).roundToInt())
            val targetLongEdge = even((sourceLongEdge * scale).roundToInt())

            // Output frame rate: only ever lowered.
            val requestedFps = options.fps?.roundToInt()?.takeIf { it > 0 }
            val sourceFps = if (source.fps > 0) source.fps else 30.0
            val targetFps = if (requestedFps != null) min(requestedFps.toDouble(), sourceFps) else sourceFps

            val videoBitrate = options.bitrate?.roundToInt()?.takeIf { it > 0 }
                ?: defaultVideoBitrate(targetLongEdge, targetShortEdge, targetFps, codec, source.bitrate)
            val audioBitrate = options.audioBitrate?.roundToInt()?.takeIf { it > 0 } ?: DEFAULT_AUDIO_BITRATE

            val videoEffects = ArrayList<Effect>()
            if (maxDimension != null) {
                videoEffects.add(Presentation.createForShortSide(targetShortEdge))
            }
            val itemBuilder = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(input.file)))
                .setRemoveAudio(!keepAudio)
                .setEffects(Effects(emptyList(), videoEffects))
            if (requestedFps != null && requestedFps < sourceFps) {
                itemBuilder.setFrameRate(requestedFps)
            }
            val item = itemBuilder.build()

            val createTransformer = {
                val encoderFactory = DefaultEncoderFactory.Builder(context)
                    .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(videoBitrate).build())
                    .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(audioBitrate).build())
                    // Lets Media3 adjust resolution/bitrate/codec to what the
                    // device encoder supports instead of failing.
                    .setEnableFallback(true)
                    .build()
                Transformer.Builder(context)
                    .setVideoMimeType(if (codec == VideoCodec.HEVC) MimeTypes.VIDEO_H265 else MimeTypes.VIDEO_H264)
                    .setAudioMimeType(MimeTypes.AUDIO_AAC)
                    .setEncoderFactory(encoderFactory)
                    .build()
            }

            try {
                runner.run(createTransformer, item, output.absolutePath, onProgress)
            } catch (e: Throwable) {
                output.delete()
                throw e
            }

            onProgress?.invoke(1.0)
            CompressResult(
                uri = FileUtils.toUri(output),
                fileSize = output.length().toDouble(),
                elapsedMs = FileUtils.elapsedMs(start)
            )
        }
    }

    fun cancelCurrent(): Boolean = runner.cancel()

    // endregion

    // region Helpers

    /**
     * A starting point when the caller gives no bitrate: bits per pixel per
     * frame (0.10 for H.264, 0.06 for HEVC), clamped to 0.5..20 Mbit/s and
     * never above what the source already uses.
     */
    private fun defaultVideoBitrate(
        width: Int,
        height: Int,
        fps: Double,
        codec: VideoCodec,
        sourceBitrate: Double
    ): Int {
        val bitsPerPixel = if (codec == VideoCodec.HEVC) 0.06 else 0.10
        val estimate = (width.toDouble() * height * min(fps, 60.0) * bitsPerPixel).coerceIn(500_000.0, 20_000_000.0)
        val capped = if (sourceBitrate > 0) min(estimate, sourceBitrate) else estimate
        return capped.roundToInt()
    }

    private fun even(value: Int): Int = max(2, value - (value % 2))

    private fun videoCodecName(mime: String): String = when (mime.lowercase(Locale.US)) {
        "video/avc" -> "h264"
        "video/hevc" -> "hevc"
        "video/x-vnd.on2.vp9" -> "vp9"
        "video/x-vnd.on2.vp8" -> "vp8"
        "video/av01" -> "av1"
        else -> mime.substringAfter('/')
    }

    private fun MediaFormat.intOrNull(key: String): Int? = if (containsKey(key)) getInteger(key) else null

    /** MediaMetadataRetriever dates look like `20261005T143000.000Z`. */
    private fun toIso8601(raw: String): String {
        return try {
            val utc = TimeZone.getTimeZone("UTC")
            val parsed = SimpleDateFormat("yyyyMMdd'T'HHmmss", Locale.US).apply { timeZone = utc }.parse(raw)
            if (parsed == null) {
                raw
            } else {
                SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply { timeZone = utc }.format(parsed)
            }
        } catch (e: Exception) {
            raw
        }
    }

    /** ISO 6709 as stored by cameras: `+37.3349-122.0090+010.000/`. */
    private fun parseIso6709(text: String): GpsInfo? {
        val numbers = Regex("[+-]\\d+(?:\\.\\d+)?").findAll(text).mapNotNull { it.value.toDoubleOrNull() }.toList()
        if (numbers.size < 2) return null
        return GpsInfo(
            latitude = numbers[0],
            longitude = numbers[1],
            altitude = numbers.getOrNull(2),
            timestamp = null
        )
    }

    // endregion

    private companion object {
        const val DEFAULT_AUDIO_BITRATE = 128_000
    }
}
