package com.margelo.nitro.media

import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/**
 * Runs one Media3 [Transformer] export at a time and turns its listener
 * callbacks into a suspend function.
 *
 * Transformer must be created and driven from one Looper thread; the main
 * thread is used. Exactly one of {completed, failed, cancelled} resumes the
 * caller: whichever swaps [active] back to null first.
 */
@OptIn(UnstableApi::class)
internal class TransformerRunner(
    private val scope: CoroutineScope,
    private val what: String
) {
    private class ActiveExport(
        val transformer: Transformer,
        val continuation: CancellableContinuation<Unit>
    ) {
        var progressJob: Job? = null
    }

    private val active = AtomicReference<ActiveExport?>(null)
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * @param createTransformer called on the main thread
     * @throws MediaException.Busy when an export is already running here
     */
    suspend fun run(
        createTransformer: () -> Transformer,
        item: EditedMediaItem,
        outputPath: String,
        onProgress: ((Double) -> Unit)?
    ) = withContext(Dispatchers.Main) {
        val transformer = createTransformer()
        suspendCancellableCoroutine<Unit> { continuation ->
            val export = ActiveExport(transformer, continuation)
            if (!active.compareAndSet(null, export)) {
                continuation.resumeWithException(MediaException.Busy(what))
                return@suspendCancellableCoroutine
            }

            transformer.addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    finish(export) { continuation.resume(Unit) }
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException
                ) {
                    finish(export) { continuation.resumeWithException(describe(exportException)) }
                }
            })

            continuation.invokeOnCancellation {
                if (active.compareAndSet(export, null)) {
                    export.progressJob?.cancel()
                    mainHandler.post { transformer.cancel() }
                }
            }

            try {
                transformer.start(item, outputPath)
            } catch (e: Exception) {
                finish(export) {
                    continuation.resumeWithException(
                        MediaException.CompressFailed("Could not start the export: ${e.message}")
                    )
                }
                return@suspendCancellableCoroutine
            }

            if (onProgress != null) {
                export.progressJob = scope.launch(Dispatchers.Main) {
                    val holder = ProgressHolder()
                    while (isActive && active.get() === export) {
                        if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                            onProgress((holder.progress / 100.0).coerceIn(0.0, 0.99))
                        }
                        delay(PROGRESS_INTERVAL_MS)
                    }
                }
            }
        }
    }

    /**
     * Stops the running export, if any. `Transformer.cancel()` reports
     * nothing back, so the waiting caller is resumed from here.
     */
    fun cancel(): Boolean {
        val export = active.getAndSet(null) ?: return false
        export.progressJob?.cancel()
        mainHandler.post { export.transformer.cancel() }
        if (export.continuation.isActive) {
            export.continuation.resumeWithException(MediaException.Cancelled())
        }
        return true
    }

    private fun finish(export: ActiveExport, resume: () -> Unit) {
        export.progressJob?.cancel()
        if (active.compareAndSet(export, null) && export.continuation.isActive) {
            resume()
        }
    }

    private fun describe(exception: ExportException): MediaException {
        if (exception.errorCode == ExportException.ERROR_CODE_MUXING_TIMEOUT) {
            return MediaException.CompressFailed(
                "The muxer received no samples for too long and gave up. This is a known Media3 " +
                    "problem with variable-frame-rate video that has long gaps between frames " +
                    "(androidx/media#3357); check isVariableFrameRate in the probe result."
            )
        }
        return MediaException.CompressFailed("${exception.errorCodeName} (${exception.errorCode}): ${exception.message}")
    }

    private companion object {
        const val PROGRESS_INTERVAL_MS = 100L
    }
}
