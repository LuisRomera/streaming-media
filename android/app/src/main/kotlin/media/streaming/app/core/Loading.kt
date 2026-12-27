package media.streaming.app.core

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.LifecycleResumeEffect
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.KSerializer
import kotlinx.serialization.serializer
import media.streaming.app.app

/** Something of the server that a screen shows. What there was stays while the new version arrives, or if it doesn't. */
@Stable
class Loaded<T : Any>(first: T?) {
    var data: T? by mutableStateOf(first)
    var error: String? by mutableStateOf(null)
    var busy by mutableStateOf(false)
    internal var turn by mutableIntStateOf(0)
    fun reload() { turn++ }
}

/** Asks again when the screen comes back, and after any change made from here. A null `path` asks for nothing. */
@Composable
inline fun <reified T : Any> load(path: String?, vararg params: Pair<String, Any?>): Loaded<T> = load(serializer<T>(), path, params.toMap())

@Composable
fun <T : Any> load(type: KSerializer<T>, path: String?, params: Map<String, Any?>): Loaded<T> {
    val key = path?.let { cacheKey(it, params) }
    @Suppress("UNCHECKED_CAST")
    val state = remember(key) { Loaded(key?.let { app.cache.memory.get(it) as T? }) }
    val changes by app.changes.collectAsState()
    var seen by remember(key) { mutableIntStateOf(0) }
    LifecycleResumeEffect(key) {
        seen++
        onPauseOrDispose { }
    }
    LaunchedEffect(state, state.turn, changes, seen) {
        if (path == null || key == null || seen == 0) return@LaunchedEffect
        state.busy = true
        try {
            if (state.data == null) app.cache.read(key)?.let { state.data = runCatching { json.decodeFromString(type, it) }.getOrNull() }
            state.data = fetch(type, path, params)
            state.error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            state.error = e.readable()
        } finally {
            state.busy = false
        }
    }
    return state
}

fun cacheKey(path: String, params: Map<String, Any?>) = path + params.entries.filter { it.value != null }.sortedBy { it.key }.joinToString("&", "?") { "${it.key}=${it.value}" }

/** Asks the server and keeps the answer. */
suspend fun <T : Any> fetch(type: KSerializer<T>, path: String, params: Map<String, Any?> = emptyMap()): T {
    val text = app.api.text("GET", path, params)
    val value = try {
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) { json.decodeFromString(type, text) }
    } catch (e: IllegalArgumentException) {
        throw ApiException(-1, "The server answered something unexpected. It may need an update.")
    }
    val key = cacheKey(path, params)
    app.cache.memory.put(key, value)
    app.cache.write(key, text)
    return value
}

/** The server's answer or, without a connection, the last one. */
suspend inline fun <reified T : Any> fetchOrKept(path: String): T = try {
    fetch(serializer<T>(), path)
} catch (e: ApiException) {
    app.cache.read(cacheKey(path, emptyMap()))?.let { runCatching { json.decodeFromString(serializer<T>(), it) }.getOrNull() } ?: throw e
}
