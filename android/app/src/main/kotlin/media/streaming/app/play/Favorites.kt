package media.streaming.app.play

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.body
import media.streaming.app.core.fetchOrKept
import media.streaming.app.core.readable
import media.streaming.app.ui.say

/** Songs with a heart. It changes at once, and goes back if the server says no. */
class Favorites {
    var ids: Set<Long> by mutableStateOf(emptySet())
        private set

    suspend fun load() {
        try {
            ids = fetchOrKept<List<Long>>("/music/favorites").toSet()
        } catch (e: ApiException) {
            // An older server: hearts stay empty, and touching one says why.
        }
    }
    fun set(tracks: List<Long>, on: Boolean) {
        val before = ids
        ids = if (on) ids + tracks else ids - tracks.toSet()
        app.scope.launch {
            try {
                app.api.tell("POST", "/music/favorites", body("tracks" to tracks, "favorite" to on))
                app.changed()
            } catch (e: ApiException) {
                ids = before
                say(if (e.status in setOf(404, 405)) "Your server needs an update for this" else e.readable())
            }
        }
    }
    fun toggle(track: Long) = set(listOf(track), track !in ids)
    fun clear() { ids = emptySet() }
}
