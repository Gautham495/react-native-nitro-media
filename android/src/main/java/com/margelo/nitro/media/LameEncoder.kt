package com.margelo.nitro.media

import androidx.annotation.Keep
import java.io.Closeable

/**
 * One LAME MP3 encoder. The native side lives in LameEncoderJni.cpp inside
 * libNitroMedia.so and is bound by method name, hence @Keep.
 *
 * The native side only exists when the app is built with
 * `NitroMedia_enableMp3=true`. AudioService checks `BuildConfig.MP3_ENABLED`
 * before this class is ever constructed.
 *
 * Not thread-safe: use one instance from one thread.
 *
 * @param inSampleRate sample rate of the PCM that will be fed in
 * @param inChannels 1 or 2: layout of the PCM that will be fed in
 * @param outSampleRate MP3 sample rate (LAME resamples when it differs)
 * @param outChannels 1 or 2 (stereo input with 1 here is mixed down by LAME)
 * @param bitrateKbps constant bitrate in kbit/s
 */
@Keep
internal class LameEncoder(
    inSampleRate: Int,
    private val inChannels: Int,
    outSampleRate: Int,
    outChannels: Int,
    bitrateKbps: Int
) : Closeable {

    private var handle: Long

    init {
        NitroMediaOnLoad.initializeNative()
        handle = nativeCreate(inSampleRate, inChannels, outSampleRate, outChannels, bitrateKbps, QUALITY)
        if (handle == 0L) {
            throw MediaException.CompressFailed(
                "LAME rejected $bitrateKbps kbit/s at $outSampleRate Hz, $outChannels ch"
            )
        }
    }

    /**
     * Encodes [frames] frames from [pcm] (interleaved L/R for stereo) into
     * [out] and returns the number of MP3 bytes written.
     * [out] must hold at least [requiredOutputSize] bytes for this call.
     */
    fun encode(pcm: ShortArray, frames: Int, out: ByteArray): Int {
        val written = nativeEncode(handle, pcm, frames, inChannels, out)
        if (written < 0) {
            throw MediaException.CompressFailed("LAME encode failed (code $written)")
        }
        return written
    }

    /** Writes the frames LAME still buffers. [out] needs at least 7200 bytes. */
    fun flush(out: ByteArray): Int {
        val written = nativeFlush(handle, out)
        if (written < 0) {
            throw MediaException.CompressFailed("LAME flush failed (code $written)")
        }
        return written
    }

    override fun close() {
        if (handle != 0L) {
            nativeClose(handle)
            handle = 0L
        }
    }

    private external fun nativeCreate(
        inSampleRate: Int,
        inChannels: Int,
        outSampleRate: Int,
        outChannels: Int,
        bitrateKbps: Int,
        quality: Int
    ): Long

    private external fun nativeEncode(handle: Long, pcm: ShortArray, frames: Int, inChannels: Int, out: ByteArray): Int

    private external fun nativeFlush(handle: Long, out: ByteArray): Int

    private external fun nativeClose(handle: Long)

    companion object {
        /** LAME quality: 0 = best/slowest ... 9 = worst/fastest. */
        private const val QUALITY = 2

        /** LAME's documented worst case for one encode call. */
        fun requiredOutputSize(frames: Int): Int = frames * 5 / 4 + 7200
    }
}
