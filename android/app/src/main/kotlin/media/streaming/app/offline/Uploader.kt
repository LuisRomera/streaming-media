package media.streaming.app.offline

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import media.streaming.app.core.Api
import media.streaming.app.core.ApiException
import media.streaming.app.core.UploadState
import media.streaming.app.core.body
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody

/** Something to send. It may be opened several times. */
class Source(val name: String, val size: Long, val modified: Instant?, val open: () -> InputStream)

fun sourceOf(context: Context, uri: Uri): Source {
    var name = uri.lastPathSegment?.substringAfterLast('/') ?: "File"
    var size = -1L
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
        if (it.moveToFirst()) {
            it.getString(0)?.let { n -> name = n }
            if (!it.isNull(1)) size = it.getLong(1)
        }
    }
    val open = { context.contentResolver.openInputStream(uri) ?: throw IOException("The file can't be read") }
    if (size < 0) size = open().use { s ->
        val skip = ByteArray(1 shl 16)
        generateSequence { s.read(skip).takeIf { n -> n >= 0 } }.sumOf { n -> n.toLong() }
    }
    return Source(name, size, null, open)
}

/** Sends a file in parts: a cut only loses the last one. `name` may have folders, which are created. */
class Uploader(private val api: Api, private val chunk: Int = 8 shl 20, private val pause: Long = 1000) {
    suspend fun send(source: Source, dir: String, name: String, overwrite: Boolean = false, progress: suspend (Long) -> Unit = {}) = withContext(Dispatchers.IO) {
        val start: UploadState = api.send(
            "POST", "/fs/uploads",
            body("dir" to dir, "name" to name, "size" to source.size, "modified" to source.modified, "overwrite" to overwrite),
        )
        val id = start.id
        if (id == null || start.done) return@withContext progress(source.size)
        var input: InputStream? = null
        try {
            var offset = start.offset
            var at = -1L
            var failures = 0
            while (offset < source.size) {
                if (at != offset) {
                    input?.close()
                    input = source.open().also { it.skipFully(offset) }
                    at = offset
                }
                val part = input!!.readUpTo(minOf(chunk.toLong(), source.size - offset).toInt())
                if (part.isEmpty()) throw ApiException(-1, "The file changed while it was being sent")
                at += part.size
                try {
                    val text = api.text("PUT", "/fs/uploads/$id", mapOf("offset" to offset), part.toRequestBody(BINARY), seconds = 120)
                    offset = api.decode<UploadState>(text).offset
                    failures = 0
                } catch (e: ApiException) {
                    if (!e.offline && e.status != 409) throw e
                    if (++failures >= 5) throw e
                    delay(pause * failures)
                    // Part of it may have arrived.
                    offset = try {
                        api.get<UploadState>("/fs/uploads/$id").offset
                    } catch (again: ApiException) {
                        if (!again.offline) throw again
                        offset
                    }
                    if (offset != at) at = -1
                }
                progress(offset)
            }
        } catch (e: Exception) {
            withContext(NonCancellable) { runCatching { api.tell("DELETE", "/fs/uploads/$id") } }
            throw e
        } finally {
            input?.close()
        }
    }

    private fun InputStream.skipFully(n: Long) {
        var left = n
        while (left > 0) {
            val s = skip(left)
            if (s > 0) left -= s else if (read() >= 0) left-- else throw EOFException()
        }
    }
    private fun InputStream.readUpTo(n: Int): ByteArray {
        val buffer = ByteArray(n)
        var got = 0
        while (got < n) {
            val r = read(buffer, got, n - got)
            if (r < 0) break
            got += r
        }
        return if (got == n) buffer else buffer.copyOf(got)
    }
    private companion object {
        val BINARY = "application/octet-stream".toMediaType()
    }
}
