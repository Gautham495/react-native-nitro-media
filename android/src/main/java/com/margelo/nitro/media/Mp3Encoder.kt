package com.margelo.nitro.media

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteOrder

/**
 * MP3 encoding: MediaExtractor -> MediaCodec (decode to PCM) -> LAME.
 *
 * Android has no MP3 encoder of its own, so PCM is pushed through LAME and
 * the returned frames are appended to the output file. An MP3 file is just
 * that stream of frames, so no muxer is involved.
 */
internal object Mp3Encoder {
    private const val TIMEOUT_US = 10_000L

    /**
     * Blocking; call it from a background thread.
     *
     * @param requestedSampleRate null = keep what the decoder produces
     * @param requestedChannels null = keep what the decoder produces (max 2)
     */
    fun encode(
        input: File,
        output: File,
        requestedSampleRate: Int?,
        requestedChannels: Int?,
        bitrateKbps: Int,
        isCancelled: () -> Boolean,
        onProgress: ((Double) -> Unit)?
    ) {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var lame: LameEncoder? = null
        try {
            extractor.setDataSource(input.absolutePath)
            val trackIndex = (0 until extractor.trackCount).firstOrNull { index ->
                extractor.getTrackFormat(index).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw MediaException.CompressFailed("No audio track in ${input.name}")
            extractor.selectTrack(trackIndex)

            val trackFormat = extractor.getTrackFormat(trackIndex)
            val mime = trackFormat.getString(MediaFormat.KEY_MIME)
                ?: throw MediaException.CompressFailed("Audio track has no MIME type")
            val durationUs =
                if (trackFormat.containsKey(MediaFormat.KEY_DURATION)) trackFormat.getLong(MediaFormat.KEY_DURATION) else 0L
            // Ask for 16-bit PCM; some decoders would otherwise hand out float.
            trackFormat.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)

            val codec = MediaCodec.createDecoderByType(mime)
            decoder = codec
            codec.configure(trackFormat, null, null, 0)
            codec.start()

            BufferedOutputStream(FileOutputStream(output)).use { sink ->
                val bufferInfo = MediaCodec.BufferInfo()
                var pcm = ShortArray(0)
                var mp3 = ByteArray(0)
                var decodedChannels = 0
                var lameChannels = 0
                var inputDone = false
                var outputDone = false
                var lastReported = 0.0

                while (!outputDone) {
                    if (isCancelled()) {
                        throw MediaException.Cancelled()
                    }

                    if (!inputDone) {
                        val inputIndex = codec.dequeueInputBuffer(TIMEOUT_US)
                        if (inputIndex >= 0) {
                            val inputBuffer = codec.getInputBuffer(inputIndex)
                                ?: throw MediaException.CompressFailed("Decoder returned no input buffer")
                            val size = extractor.readSampleData(inputBuffer, 0)
                            if (size < 0) {
                                codec.queueInputBuffer(inputIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inputIndex, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }

                    val outputIndex = codec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                    if (outputIndex < 0) {
                        // Try again later, or the output format changed (it is
                        // read from the codec when the first PCM arrives).
                        continue
                    }

                    if (bufferInfo.size > 0) {
                        val encoder = lame ?: run {
                            // The decoder's real output format is the truth:
                            // HE-AAC, for one, decodes to twice the sample rate
                            // its container advertises.
                            val pcmFormat = codec.outputFormat
                            val decodedRate = pcmFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            decodedChannels = pcmFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            val pcmEncoding =
                                if (pcmFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                    pcmFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                                } else {
                                    AudioFormat.ENCODING_PCM_16BIT
                                }
                            if (pcmEncoding != AudioFormat.ENCODING_PCM_16BIT) {
                                throw MediaException.UnsupportedFormat(
                                    "Decoder produced PCM encoding $pcmEncoding; only 16-bit PCM is handled"
                                )
                            }
                            // More than two channels: the first two (front left / right) are kept.
                            lameChannels = minOf(decodedChannels, 2)
                            val outChannels = minOf(requestedChannels ?: lameChannels, lameChannels)
                            LameEncoder(
                                inSampleRate = decodedRate,
                                inChannels = lameChannels,
                                outSampleRate = AudioFormatMath.nearestSampleRate(requestedSampleRate ?: decodedRate),
                                outChannels = outChannels,
                                bitrateKbps = bitrateKbps
                            ).also { lame = it }
                        }

                        val outputBuffer = codec.getOutputBuffer(outputIndex)
                            ?: throw MediaException.CompressFailed("Decoder returned no output buffer")
                        outputBuffer.position(bufferInfo.offset)
                        outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        val shorts = outputBuffer.order(ByteOrder.nativeOrder()).asShortBuffer()
                        val frames = shorts.remaining() / decodedChannels

                        if (pcm.size < frames * lameChannels) {
                            pcm = ShortArray(frames * lameChannels)
                        }
                        if (decodedChannels == lameChannels) {
                            shorts.get(pcm, 0, frames * lameChannels)
                        } else {
                            for (frame in 0 until frames) {
                                pcm[frame * 2] = shorts.get(frame * decodedChannels)
                                pcm[frame * 2 + 1] = shorts.get(frame * decodedChannels + 1)
                            }
                        }

                        val needed = LameEncoder.requiredOutputSize(frames)
                        if (mp3.size < needed) {
                            mp3 = ByteArray(needed)
                        }
                        val written = encoder.encode(pcm, frames, mp3)
                        if (written > 0) {
                            sink.write(mp3, 0, written)
                        }

                        if (onProgress != null && durationUs > 0) {
                            val fraction = (bufferInfo.presentationTimeUs.toDouble() / durationUs).coerceIn(0.0, 0.99)
                            if (fraction - lastReported >= 0.01) {
                                lastReported = fraction
                                onProgress(fraction)
                            }
                        }
                    }

                    if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        outputDone = true
                    }
                    codec.releaseOutputBuffer(outputIndex, false)
                }

                val encoder = lame ?: throw MediaException.CompressFailed("The audio track decoded to no samples")
                if (mp3.size < 7200) {
                    mp3 = ByteArray(7200)
                }
                val flushed = encoder.flush(mp3)
                if (flushed > 0) {
                    sink.write(mp3, 0, flushed)
                }
            }
        } finally {
            lame?.close()
            decoder?.let { codec ->
                runCatching { codec.stop() }
                codec.release()
            }
            extractor.release()
        }
    }
}
