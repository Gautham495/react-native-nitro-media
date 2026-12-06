package com.margelo.nitro.media

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.Transformer
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Audio probe and compression.
 *
 * AAC goes through Media3 Transformer (hardware/platform AAC encoder, .m4a).
 * MP3 goes through [Mp3Encoder] (LAME). One audio compression at a time.
 */
@OptIn(UnstableApi::class)
internal class AudioService(
    private val context: Context,
    scope: CoroutineScope
) {
    private val runner = TransformerRunner(scope, "audio")
    private val mp3Cancel = AtomicReference<AtomicBoolean?>(null)

    // region Probe

    suspend fun probe(uri: String): AudioProbe = withContext(Dispatchers.IO) {
        FileUtils.input(context, uri).use { input -> probe(input.file) }
    }

    private fun probe(file: File): AudioProbe {
        var audioFormat: MediaFormat? = null
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                if (format.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    audioFormat = format
                    break
                }
            }
        } catch (e: Exception) {
            throw MediaException.ProbeFailed("Could not read ${file.name}: ${e.message}")
        } finally {
            extractor.release()
        }
        val format = audioFormat ?: throw MediaException.ProbeFailed("No audio track in ${file.name}")

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            fun text(key: Int): String? = retriever.extractMetadata(key)

            val durationMs = text(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val trackBitrate = if (format.containsKey(MediaFormat.KEY_BIT_RATE)) format.getInteger(MediaFormat.KEY_BIT_RATE) else 0
            val fileBitrate = text(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toDoubleOrNull() ?: 0.0

            return AudioProbe(
                codec = audioCodecName(format.getString(MediaFormat.KEY_MIME) ?: ""),
                container = file.extension.lowercase(Locale.US),
                duration = durationMs / 1000.0,
                bitrate = if (trackBitrate > 0) trackBitrate.toDouble() else fileBitrate,
                sampleRate = (if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) format.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 0).toDouble(),
                channels = (if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) else 0).toDouble(),
                fileSize = file.length().toDouble(),
                title = text(MediaMetadataRetriever.METADATA_KEY_TITLE),
                artist = text(MediaMetadataRetriever.METADATA_KEY_ARTIST),
                album = text(MediaMetadataRetriever.METADATA_KEY_ALBUM)
            )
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
        options: AudioCompressOptions,
        onProgress: ((Double) -> Unit)?
    ): CompressResult {
        val start = System.nanoTime()
        val codec = options.codec ?: AudioCodec.AAC
        if (codec == AudioCodec.MP3 && !BuildConfig.MP3_ENABLED) {
            throw MediaException.CodecNotAvailable(
                "MP3 encoding is not part of this build. It uses LAME (LGPL) and must be switched on " +
                    "explicitly: add NitroMedia_enableMp3=true to the app's gradle.properties and rebuild. " +
                    "AAC needs no extra library."
            )
        }
        return FileUtils.input(context, inputUri).use { input ->
            val source = withContext(Dispatchers.IO) { probe(input.file) }
            val output = FileUtils.output(context, outputUri, input.file)

            val requestedSampleRate = options.sampleRate?.roundToInt()?.takeIf { it > 0 }
            val requestedChannels = options.channels?.roundToInt()?.takeIf { it == 1 || it == 2 }
            // Default: 128 kbit/s, but never above what the source already uses.
            val sourceBitrate = if (source.bitrate > 0) source.bitrate else DEFAULT_BITRATE
            val bitrate = options.bitrate?.roundToInt()?.takeIf { it > 0 }
                ?: min(DEFAULT_BITRATE, sourceBitrate).roundToInt()

            try {
                when (codec) {
                    AudioCodec.AAC -> encodeAac(
                        input.file, output, source, requestedSampleRate, requestedChannels, bitrate, onProgress
                    )
                    AudioCodec.MP3 -> encodeMp3(
                        input.file, output, requestedSampleRate, requestedChannels, bitrate, onProgress
                    )
                }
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

    private suspend fun encodeAac(
        input: File,
        output: File,
        source: AudioProbe,
        requestedSampleRate: Int?,
        requestedChannels: Int?,
        bitrate: Int,
        onProgress: ((Double) -> Unit)?
    ) {
        if (mp3Cancel.get() != null) {
            throw MediaException.Busy("audio")
        }
        val sourceSampleRate = source.sampleRate.roundToInt()
        val sourceChannels = source.channels.roundToInt()
        val targetSampleRate = AudioFormatMath.nearestSampleRate(requestedSampleRate ?: sourceSampleRate)
        val targetChannels = AudioFormatMath.outputChannels(requestedChannels ?: sourceChannels)

        val processors = ArrayList<AudioProcessor>()
        if (sourceChannels != targetChannels && sourceChannels in 1..6) {
            processors.add(
                ChannelMixingAudioProcessor().apply {
                    putChannelMixingMatrix(ChannelMixingMatrix.createForConstantPower(sourceChannels, targetChannels))
                }
            )
        }
        if (sourceSampleRate != targetSampleRate) {
            processors.add(SonicAudioProcessor().apply { setOutputSampleRateHz(targetSampleRate) })
        }

        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(input)))
            .setRemoveVideo(true)
            .setEffects(Effects(processors, emptyList()))
            .build()

        val createTransformer = {
            // A non-default bitrate is also what forces a re-encode when the
            // input is already AAC; otherwise Transformer would copy it through.
            val encoderFactory = DefaultEncoderFactory.Builder(context)
                .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(bitrate).build())
                .build()
            Transformer.Builder(context)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoderFactory)
                .build()
        }
        runner.run(createTransformer, item, output.absolutePath, onProgress)
    }

    private suspend fun encodeMp3(
        input: File,
        output: File,
        requestedSampleRate: Int?,
        requestedChannels: Int?,
        bitrate: Int,
        onProgress: ((Double) -> Unit)?
    ) {
        val cancelled = AtomicBoolean(false)
        if (!mp3Cancel.compareAndSet(null, cancelled)) {
            throw MediaException.Busy("audio")
        }
        try {
            withContext(Dispatchers.IO) {
                Mp3Encoder.encode(
                    input = input,
                    output = output,
                    requestedSampleRate = requestedSampleRate,
                    requestedChannels = requestedChannels,
                    bitrateKbps = (bitrate / 1000).coerceIn(8, 320),
                    isCancelled = { cancelled.get() },
                    onProgress = onProgress
                )
            }
        } finally {
            mp3Cancel.compareAndSet(cancelled, null)
        }
    }

    fun cancelCurrent(): Boolean {
        val mp3 = mp3Cancel.get()
        if (mp3 != null) {
            mp3.set(true)
            return true
        }
        return runner.cancel()
    }

    // endregion

    companion object {
        private const val DEFAULT_BITRATE = 128_000.0

        fun audioCodecName(mime: String): String {
            val lowercased = mime.lowercase(Locale.US)
            return when {
                lowercased.contains("mp4a") || lowercased.contains("aac") -> "aac"
                lowercased == "audio/mpeg" -> "mp3"
                lowercased.contains("opus") -> "opus"
                lowercased.contains("vorbis") -> "vorbis"
                lowercased.contains("flac") -> "flac"
                lowercased.contains("alac") -> "alac"
                lowercased.contains("raw") -> "pcm"
                else -> lowercased.substringAfter('/')
            }
        }
    }
}
