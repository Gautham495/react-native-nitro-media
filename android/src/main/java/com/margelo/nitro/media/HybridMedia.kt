package com.margelo.nitro.media

import androidx.annotation.Keep
import com.facebook.proguard.annotations.DoNotStrip
import com.margelo.nitro.NitroModules
import com.margelo.nitro.core.Promise
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/**
 * The Nitro HybridObject. It only dispatches: the work lives in
 * ImageService / VideoService / AudioService.
 */
@Keep
@DoNotStrip
class HybridMedia : HybridMediaSpec() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val context
        get() = NitroModules.applicationContext
            ?: throw IllegalStateException("react-native-nitro-media: NitroModules.applicationContext is not set yet")

    private val imageService by lazy { ImageService(context) }
    private val videoService by lazy { VideoService(context, scope) }
    private val audioService by lazy { AudioService(context, scope) }

    override val isMp3EncoderAvailable: Boolean
        get() = BuildConfig.MP3_ENABLED

    // Probe

    override fun probeImage(uri: String): Promise<ImageProbe> {
        return Promise.async(scope) { imageService.probe(uri) }
    }

    override fun probeVideo(uri: String): Promise<VideoProbe> {
        return Promise.async(scope) { videoService.probe(uri) }
    }

    override fun probeAudio(uri: String): Promise<AudioProbe> {
        return Promise.async(scope) { audioService.probe(uri) }
    }

    // Compress

    override fun compressImage(
        inputUri: String,
        outputUri: String,
        options: ImageCompressOptions
    ): Promise<CompressResult> {
        return Promise.async(scope) { imageService.compress(inputUri, outputUri, options) }
    }

    override fun compressVideo(
        inputUri: String,
        outputUri: String,
        options: VideoCompressOptions,
        onProgress: ((fraction: Double) -> Unit)?
    ): Promise<CompressResult> {
        return Promise.async(scope) { videoService.compress(inputUri, outputUri, options, onProgress) }
    }

    override fun compressAudio(
        inputUri: String,
        outputUri: String,
        options: AudioCompressOptions,
        onProgress: ((fraction: Double) -> Unit)?
    ): Promise<CompressResult> {
        return Promise.async(scope) { audioService.compress(inputUri, outputUri, options, onProgress) }
    }

    // Metadata

    override fun writeImageMetadata(uri: String, metadata: WritableImageMetadata): Promise<Unit> {
        return Promise.async(scope) { imageService.writeMetadata(uri, metadata) }
    }

    // Cancellation

    override fun cancelCurrentVideoCompress(): Boolean = videoService.cancelCurrent()

    override fun cancelCurrentAudioCompress(): Boolean = audioService.cancelCurrent()
}
