package media.streaming.app.play

import java.io.File
import java.time.Instant
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.body
import media.streaming.app.offline.Store

@Serializable data class Play(val id: Long, val at: String)

/** Songs listened to, for the history of the server. Those without a connection wait. */
class Plays(file: File) {
    private val store = Store(file, ListSerializer(Play.serializer()), emptyList())
    private var waiting = store.read()

    fun add(track: Long) {
        waiting = (waiting + Play(track, Instant.now().toString())).takeLast(1000)
        send()
    }
    fun send() {
        val now = waiting
        if (now.isEmpty()) return
        app.scope.launch {
            store.write(waiting)
            try {
                app.api.tell("POST", "/music/plays", body("plays" to JsonArray(now.map { body("id" to it.id, "at" to it.at) as JsonObject })))
            } catch (e: ApiException) {
                if (e.status !in 400..499 || e.status == 401) return@launch
            }
            waiting = waiting - now.toSet()
            store.write(waiting)
        }
    }
}
