package com.margelo.nitro.media

import java.io.Closeable
import java.io.File

/**
 * An input file on disk. When the caller passed a `content://` URI the file
 * is a temporary copy in the cache directory, and [close] deletes it.
 */
internal class ResolvedInput(
    val file: File,
    private val isTemporaryCopy: Boolean
) : Closeable {
    override fun close() {
        if (isTemporaryCopy) {
            file.delete()
        }
    }
}
