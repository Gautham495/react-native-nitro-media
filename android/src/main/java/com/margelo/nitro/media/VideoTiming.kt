package com.margelo.nitro.media

import android.media.MediaExtractor
import java.io.File
import kotlin.math.abs

/**
 * Frame-timing facts measured from the start of a video track.
 * Same rule as the iOS implementation, so both platforms agree.
 *
 * @property fps frames per second from the median frame spacing, 0 when unknown
 * @property isVariableFrameRate more than 5% of gaps differ from the median by over 25%
 */
internal class VideoTiming(val fps: Double, val isVariableFrameRate: Boolean) {
    companion object {
        private const val MAX_SAMPLES = 240
        private const val MAX_TIME_US = 8_000_000L

        val UNKNOWN = VideoTiming(0.0, false)

        /**
         * Reads presentation timestamps of the first frames (nothing is
         * decoded). Samples come in decode order, so with B-frames the
         * timestamps are not monotonic; they are sorted before measuring.
         */
        fun measure(file: File, videoTrackIndex: Int): VideoTiming {
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(file.absolutePath)
                extractor.selectTrack(videoTrackIndex)
                val timestamps = ArrayList<Long>(MAX_SAMPLES)
                while (timestamps.size < MAX_SAMPLES) {
                    val time = extractor.sampleTime
                    if (time < 0 || time > MAX_TIME_US) break
                    timestamps.add(time)
                    if (!extractor.advance()) break
                }
                return from(timestamps)
            } catch (e: Exception) {
                return UNKNOWN
            } finally {
                extractor.release()
            }
        }

        fun from(timestampsUs: List<Long>): VideoTiming {
            val sorted = timestampsUs.sorted()
            val gaps = sorted.zipWithNext { earlier, later -> later - earlier }.filter { it > 0 }
            if (gaps.size < 10) return UNKNOWN
            val median = gaps.sorted()[gaps.size / 2].toDouble()
            val irregular = gaps.count { abs(it - median) > 0.25 * median }
            val irregularShare = irregular.toDouble() / gaps.size
            return VideoTiming(1_000_000.0 / median, irregularShare > 0.05)
        }
    }
}
