package media.streaming.app.core

import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

class ApiException(val status: Int, message: String, cause: Throwable? = null) : IOException(message, cause) {
    /** Nothing answered. */
    val offline get() = status == 0
}

fun Throwable.readable(): String = message?.takeIf { it.isNotBlank() } ?: "Something went wrong"

/** `null` values are left out, as in the query of an address. */
fun body(vararg values: Pair<String, Any?>): JsonObject = buildJsonObject {
    for ((key, value) in values) when (value) {
        null -> Unit
        is JsonElement -> put(key, value)
        is Boolean -> put(key, value)
        is Number -> put(key, JsonPrimitive(value))
        is List<*> -> put(key, buildJsonArray {
            for (v in value) when (v) {
                is Number -> add(JsonPrimitive(v))
                is JsonElement -> add(v)
                else -> add(v.toString())
            }
        })
        else -> put(key, value.toString())
    }
}

class Api(private val session: Session) {
    /** Also used by the images and the players, so all of them share connections and session. */
    val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(6, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .addInterceptor { chain ->
            val request = chain.request()
            val server = session.server.value
            val token = server?.token
            chain.proceed(
                if (!token.isNullOrEmpty() && server.owns(request.url)) request.newBuilder().header("Cookie", "$COOKIE=$token").build() else request,
            )
        }
        .build()

    /** For places that haven't shown yet that they are the server: without the session. */
    private val stranger = http.newBuilder().apply { interceptors().clear() }.build()

    // Addresses -----------------------------------------------------------------

    private val base get() = session.using.ifEmpty { "http://localhost" }
    private val switching = Mutex()

    /** Changes to the address that answers: the one of home if possible, and if not the other. */
    suspend fun reconnect() {
        val server = session.server.value ?: return
        if (server.away == null) return
        val failed = session.using
        switching.withLock {
            // Another request has just done it.
            if (session.using != failed) return
            coroutineScope {
                val home = async { alive(server.url) }
                val away = async { alive(server.away) }
                // Away from home, nobody answers in that one: it isn't worth waiting for it whole.
                if (away.await()) {
                    if (withTimeoutOrNull(700) { home.await() } == true) session.use(server.url) else session.use(server.away)
                } else if (home.await()) session.use(server.url)
                home.cancel()
            }
        }
    }
    /** Without the session, as at that address there may be something else. */
    private suspend fun alive(url: String): Boolean = withTimeoutOrNull(4000) {
        runCatching { json.parseToJsonElement(read(stranger.newCall(Request.Builder().url("$url/api/health").build()))).jsonObject["ok"]?.jsonPrimitive?.contentOrNull == "true" }.getOrDefault(false)
    } ?: false

    fun url(path: String, params: Map<String, Any?> = emptyMap()): String {
        val builder = "$base/api$path".toHttpUrl().newBuilder()
        for ((k, v) in params) if (v != null && v != false && v != "") builder.addQueryParameter(k, v.toString())
        return builder.build().toString()
    }
    /** For the addresses that the server gives, such as `/api/hls/…`. */
    fun absolute(path: String) = base + path
    fun artwork(name: String?) = name?.let { url("/artwork/$it") }
    fun thumb(file: Long, size: String = "sm", rotation: Int = 0) = url("/files/$file/thumb/$size", mapOf("r" to rotation.takeIf { it != 0 }))
    fun stream(file: Long) = url("/files/$file/stream")

    // Requests ------------------------------------------------------------------

    suspend fun text(method: String, path: String, params: Map<String, Any?> = emptyMap(), body: RequestBody? = null, seconds: Long = 30): String {
        val server = session.server.value ?: throw ApiException(401, "Not connected")
        val request = { Request.Builder().url(url(path, params)).method(method, body ?: if (method in setOf("POST", "PUT", "PATCH")) EMPTY else null).build() }
        val client = if (seconds == 30L) http else http.newBuilder().readTimeout(seconds, TimeUnit.SECONDS).writeTimeout(seconds, TimeUnit.SECONDS).build()
        return try {
            val used = session.using
            try {
                read(client.newCall(request()))
            } catch (e: ApiException) {
                if (!e.offline || server.away == null) throw e
                reconnect()
                // Only what can be repeated without doing it twice.
                if (session.using == used || !(method == "GET" || e.cause is ConnectException || e.cause is SocketTimeoutException && e.cause?.message?.contains("connect") == true)) throw e
                read(client.newCall(request()))
            }
        } catch (e: ApiException) {
            if (e.status == 401) session.expired(server.token)
            throw e
        }
    }

    suspend inline fun <reified T> get(path: String, vararg params: Pair<String, Any?>, seconds: Long = 30): T =
        decode(text("GET", path, params.toMap(), seconds = seconds))

    suspend inline fun <reified T> send(method: String, path: String, body: JsonElement? = null, seconds: Long = 30): T =
        decode(text(method, path, body = body?.toString()?.toRequestBody(JSON), seconds = seconds))

    /** When only its success matters. */
    suspend fun tell(method: String, path: String, body: JsonElement? = null, seconds: Long = 30) {
        text(method, path, body = body?.toString()?.toRequestBody(JSON), seconds = seconds)
    }

    suspend inline fun <reified T> decode(text: String): T = withContext(Dispatchers.Default) {
        try {
            json.decodeFromString<T>(text)
        } catch (e: IllegalArgumentException) {
            throw ApiException(-1, "The server answered something unexpected. It may need an update.")
        }
    }

    // Connection ----------------------------------------------------------------

    /** The first address with a media server. */
    suspend fun find(input: String): String {
        val list = Address.candidates(input)
        if (list.isEmpty()) throw ApiException(-1, "Write an address like 192.168.1.10:8096")
        var problem = "Nothing answers at $input. Check the address, and that this device is in the same network."
        for (url in list) {
            val answer = runCatching { read(stranger.newCall(Request.Builder().url("$url/api/auth/me").build())) }
            answer.onSuccess {
                val me = runCatching { json.parseToJsonElement(it).jsonObject }.getOrNull()
                if (me?.containsKey("auth_enabled") == true) return url
            }
            val error = answer.exceptionOrNull()
            if (answer.isSuccess || (error as? ApiException)?.offline == false) problem = "There is something at $url, but it isn't a Streaming Media server."
        }
        throw ApiException(0, problem)
    }

    /** Whether it lets anyone in. */
    suspend fun open(url: String): Boolean {
        val me = json.parseToJsonElement(read(stranger.newCall(Request.Builder().url("$url/api/auth/me").build()))).jsonObject
        return me["auth_enabled"]?.jsonPrimitive?.contentOrNull == "false"
    }

    /** Returns the session. */
    suspend fun signIn(url: String, password: String): String {
        val request = Request.Builder().url("$url/api/auth/login").post(json.encodeToString(mapOf("password" to password)).toRequestBody(JSON)).build()
        val response = stranger.newCall(request).await()
        return withContext(Dispatchers.IO) {
            response.use {
                check(it)
                it.headers("Set-Cookie").firstNotNullOfOrNull { c -> c.substringBefore(';').removePrefix("$COOKIE=").takeIf { t -> c.startsWith("$COOKIE=") && t.isNotEmpty() } }
                    ?: Session.OPEN
            }
        }
    }

    private suspend fun read(call: Call): String {
        val response = try {
            call.await()
        } catch (e: IOException) {
            throw ApiException(0, "The server can't be reached", e)
        }
        return withContext(Dispatchers.IO) {
            response.use {
                check(it)
                try {
                    it.body.string()
                } catch (e: IOException) {
                    throw ApiException(0, "The connection was lost")
                }
            }
        }
    }

    private fun check(response: Response) {
        if (response.isSuccessful) return
        val message = runCatching { json.parseToJsonElement(response.body.string()).jsonObject["error"]?.jsonPrimitive?.contentOrNull }.getOrNull()
        throw ApiException(response.code, message ?: "The server answered with an error (${response.code})")
    }

    companion object {
        const val COOKIE = "sm_session"
        val JSON = "application/json".toMediaType()
        private val EMPTY = ByteArray(0).toRequestBody()
    }
}

suspend fun Call.await(): Response = suspendCancellableCoroutine { c ->
    c.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (!c.isCancelled) c.resumeWithException(e)
        }
        override fun onResponse(call: Call, response: Response) = c.resume(response) { _, r, _ -> r.close() }
    })
}
