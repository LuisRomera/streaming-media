package media.streaming.app.core

import android.util.LruCache
import java.io.File
import java.security.MessageDigest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Last answers of the server: screens appear at once, and can also be seen without a connection. */
class Cache(private val dir: File) {
    val memory = LruCache<String, Any>(200)

    private fun file(key: String) = File(dir, MessageDigest.getInstance("SHA-256").digest(key.toByteArray()).joinToString("") { "%02x".format(it) }.take(40))

    suspend fun read(key: String): String? = withContext(Dispatchers.IO) { runCatching { file(key).readText() }.getOrNull() }

    suspend fun write(key: String, text: String) = withContext(Dispatchers.IO) {
        runCatching {
            dir.mkdirs()
            val new = File.createTempFile("new", null, dir)
            new.writeText(text)
            new.renameTo(file(key))
        }
        Unit
    }

    /** Leaves only the newest ones. */
    suspend fun trim(keep: Int = 600) = withContext(Dispatchers.IO) {
        dir.listFiles().orEmpty().sortedByDescending { it.lastModified() }.drop(keep).forEach { it.delete() }
    }

    suspend fun clear() {
        memory.evictAll()
        withContext(Dispatchers.IO) { dir.deleteRecursively() }
    }
}
