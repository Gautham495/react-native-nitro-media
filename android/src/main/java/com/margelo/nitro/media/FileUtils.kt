package com.margelo.nitro.media

import android.content.Context
import android.net.Uri
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileOutputStream

internal object FileUtils {

    /**
     * Accepts `file://` URIs, absolute paths, paths relative to the app's
     * files directory, and `content://` URIs.
     *
     * `content://` inputs are copied to the cache directory first, because
     * MediaExtractor, MediaMetadataRetriever and BitmapFactory behave more
     * predictably on plain files. Close the result to delete that copy.
     */
    fun input(context: Context, uri: String): ResolvedInput {
        if (uri.startsWith("content://")) {
            return ResolvedInput(copyToCache(context, Uri.parse(uri)), isTemporaryCopy = true)
        }
        val file = plainFile(context, uri)
        if (!file.isFile || !file.canRead()) {
            throw MediaException.FileNotFound(file.absolutePath)
        }
        return ResolvedInput(file, isTemporaryCopy = false)
    }

    /**
     * A file that will be modified in place. `content://` is refused: the
     * change would land on a private copy and silently never reach the
     * original.
     */
    fun editableFile(context: Context, uri: String): File {
        if (uri.startsWith("content://")) {
            throw MediaException.InvalidUri("$uri (in-place edits need a file path, not a content:// URI)")
        }
        val file = plainFile(context, uri)
        if (!file.isFile || !file.canRead() || !file.canWrite()) {
            throw MediaException.FileNotFound(file.absolutePath)
        }
        return file
    }

    /**
     * Resolves the output location, creates its parent directory and removes
     * any file already there (Media3's muxer does not overwrite). Throws when
     * the output would replace the input.
     */
    fun output(context: Context, uri: String, input: File): File {
        if (uri.startsWith("content://")) {
            throw MediaException.InvalidUri("$uri (output must be a file path)")
        }
        val file = plainFile(context, uri)
        if (file.canonicalPath == input.canonicalPath) {
            throw MediaException.SameInputAndOutput(file.absolutePath)
        }
        file.parentFile?.mkdirs()
        if (file.exists() && !file.delete()) {
            throw MediaException.CompressFailed("Could not replace existing file ${file.absolutePath}")
        }
        return file
    }

    fun toUri(file: File): String = Uri.fromFile(file).toString()

    fun elapsedMs(startNanos: Long): Double = (System.nanoTime() - startNanos) / 1_000_000.0

    private fun plainFile(context: Context, uri: String): File {
        if (uri.isEmpty()) {
            throw MediaException.InvalidUri(uri)
        }
        if (uri.startsWith("file://")) {
            val path = Uri.parse(uri).path ?: throw MediaException.InvalidUri(uri)
            return File(path)
        }
        if (uri.startsWith("/")) {
            return File(uri)
        }
        if (uri.contains("://")) {
            throw MediaException.InvalidUri("$uri (only local files are supported)")
        }
        return File(context.filesDir, uri)
    }

    private fun copyToCache(context: Context, uri: Uri): File {
        val resolver = context.contentResolver
        val extension = resolver.getType(uri)
            ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
            ?: "bin"
        val copy = File.createTempFile("nitromedia_", ".$extension", context.cacheDir)
        try {
            val stream = resolver.openInputStream(uri) ?: throw MediaException.FileNotFound(uri.toString())
            stream.use { source ->
                FileOutputStream(copy).use { target -> source.copyTo(target) }
            }
        } catch (e: Exception) {
            copy.delete()
            if (e is MediaException) throw e
            throw MediaException.FileNotFound("$uri (${e.message})")
        }
        return copy
    }
}
