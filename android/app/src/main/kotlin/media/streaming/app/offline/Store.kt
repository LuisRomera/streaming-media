package media.streaming.app.offline

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import media.streaming.app.core.json

/** A small list kept in a file, written whole each time. */
class Store<T>(private val file: File, private val type: KSerializer<T>, private val empty: T) {
    private val lock = Mutex()

    fun read(): T = runCatching { json.decodeFromString(type, file.readText()) }.getOrDefault(empty)

    suspend fun write(value: T) = lock.withLock {
        withContext(Dispatchers.IO) {
            file.parentFile?.mkdirs()
            val new = File(file.path + ".new")
            new.writeText(json.encodeToString(type, value))
            new.renameTo(file)
            Unit
        }
    }
}
