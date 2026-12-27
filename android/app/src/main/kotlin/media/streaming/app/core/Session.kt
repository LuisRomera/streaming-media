package media.streaming.app.core

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl

/**
 * The server in use. `token` is null until signing in.
 * `away` is another address of the same server, such as the one of Tailscale, for when `url` can't be reached.
 */
data class Server(val url: String, val token: String?, val away: String? = null) {
    val all get() = listOfNotNull(url, away)

    /** The session must never reach another place, such as a radio station. */
    fun owns(other: HttpUrl) = all.any {
        val own = it.toHttpUrl()
        other.host == own.host && other.port == own.port && other.scheme == own.scheme && other.encodedPath.startsWith(own.encodedPath.trimEnd('/') + "/api/")
    }
}

/** Address and session. Both stay in the private folder of the app, out of the backups of the phone. */
class Session(context: Context) {
    private val saved: SharedPreferences = context.getSharedPreferences("session", Context.MODE_PRIVATE)
    private val state = MutableStateFlow(saved.getString("url", null)?.let { Server(it, saved.getString("token", null), saved.getString("away", null)) })
    val server: StateFlow<Server?> = state

    /** The address that works now. Screens that read it are drawn again when it changes. */
    var using: String by mutableStateOf(state.value?.url.orEmpty())
        private set

    fun use(url: String) { if (state.value?.all?.contains(url) == true) using = url }

    fun open(server: Server) {
        saved.edit { putString("url", server.url).putString("token", server.token).putString("away", server.away) }
        state.value = server
        if (using !in server.all) using = server.url
    }
    fun setAway(url: String?) { state.value?.let { open(it.copy(away = url?.takeIf { u -> u != it.url })) } }

    /** The server no longer accepts this session. Its addresses stay. */
    fun expired(token: String?) {
        val now = state.value ?: return
        if (now.token == token && token != null) open(now.copy(token = null))
    }
    fun close() {
        saved.edit { clear() }
        state.value = null
        using = ""
    }

    companion object {
        /** Servers without a password don't give any session. */
        const val OPEN = ""
    }
}
