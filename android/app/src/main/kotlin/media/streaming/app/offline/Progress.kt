package media.streaming.app.offline

import java.io.File
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.body

@Serializable data class Position(val positionMs: Long, val durationMs: Long)

/** Where each video was left. Without a connection it waits, and is sent when the server returns. */
class Progress(file: File) {
    private val store = Store(file, MapSerializer(Long.serializer(), Position.serializer()), emptyMap())
    private val waiting = store.read().toMutableMap()
    private var sending = false

    fun pending(file: Long): Long? = waiting[file]?.positionMs

    fun report(file: Long, positionMs: Long, durationMs: Long) {
        if (durationMs <= 0 || positionMs < 5000) return
        waiting[file] = Position(positionMs, durationMs)
        send()
    }

    fun send() {
        if (sending) return
        sending = true
        app.scope.launch {
            store.write(waiting.toMap())
            var sent = false
            for ((file, at) in waiting.toMap()) {
                try {
                    app.api.tell("PUT", "/files/$file/progress", body("position_ms" to at.positionMs, "duration_ms" to at.durationMs))
                } catch (e: ApiException) {
                    // 404: the video is no longer there.
                    if (e.offline || e.status == 401) break
                }
                if (waiting[file] == at) waiting.remove(file)
                sent = true
            }
            if (sent) store.write(waiting.toMap())
            sending = false
        }
    }
}
