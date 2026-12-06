package com.margelo.nitro.media

import kotlin.math.abs

/** Small numeric rules shared by the AAC and MP3 paths. Mirrors the iOS file. */
internal object AudioFormatMath {
    /** Sample rates both AAC-LC and MP3 can carry. */
    private val supportedSampleRates = intArrayOf(8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000)

    fun nearestSampleRate(requested: Int): Int {
        if (requested <= 0) return 44100
        return supportedSampleRates.minByOrNull { abs(it - requested) } ?: 44100
    }

    /** 1 or 2. Anything else (0 = unknown, 5.1, ...) becomes stereo. */
    fun outputChannels(requested: Int): Int = if (requested == 1) 1 else 2
}
