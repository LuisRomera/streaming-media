package media.streaming.app

import android.content.SharedPreferences
import java.time.Instant
import kotlinx.coroutines.runBlocking
import media.streaming.app.core.Api
import media.streaming.app.core.ApiException
import media.streaming.app.core.Server
import media.streaming.app.core.Session
import media.streaming.app.core.SystemInfo
import media.streaming.app.offline.Source
import media.streaming.app.offline.Uploader
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.Headers.Companion.headersOf
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

class ApiTest {
    private val web = MockWebServer()
    private lateinit var session: Session
    private lateinit var api: Api
    private val url get() = web.url("/").toString().trimEnd('/')

    @Before fun start() {
        web.start()
        session = Session(FakeContext())
        api = Api(session)
    }
    @After fun stop() = web.close()
    private fun answer(text: String, code: Int = 200, vararg headers: String) = MockResponse(code, headersOf(*headers), text)

    @Test fun `signs in and sends the session`() = runBlocking {
        web.enqueue(answer("""{"auth_enabled":true,"authenticated":false}"""))
        web.enqueue(answer("""{"auth_enabled":true,"authenticated":false}"""))
        assertEquals(url, api.find(url))
        assertEquals(false, api.open(url))
        web.enqueue(answer("""{"error":"Wrong password"}""", 401))
        try {
            api.signIn(url, "no")
            fail()
        } catch (e: ApiException) {
            assertEquals("Wrong password", e.message)
        }
        web.enqueue(answer("{}", 200, "Set-Cookie", "sm_session=abc; HttpOnly; Path=/"))
        session.open(Server(url, api.signIn(url, "yes")))
        web.enqueue(answer("""{"version":"9"}"""))
        assertEquals("9", api.get<SystemInfo>("/system", "q" to "a&b").version)
        val last = generateSequence { web.takeRequest(0, java.util.concurrent.TimeUnit.SECONDS) }.last()
        assertEquals("sm_session=abc", last.headers["Cookie"])
        assertEquals("/api/system?q=a%26b", last.target)
        // The session ended: the address stays, to sign in again.
        web.enqueue(answer("""{"error":"Sign in"}""", 401))
        assertTrue(runCatching { api.get<SystemInfo>("/system") }.isFailure)
        assertEquals(url, session.server.value!!.url)
        assertNull(session.server.value!!.token)
    }

    @Test fun `away from home it uses the other address, and comes back`() = runBlocking {
        val home = MockWebServer()
        val port = java.net.ServerSocket(0).use { it.localPort }
        val away = url
        val at = { r: RecordedRequest -> if (r.url.encodedPath == "/api/health") answer("""{"ok":true}""") else answer("""{"version":"${if (r.url.port == port) "home" else "away"}"}""") }
        web.dispatcher = object : Dispatcher() { override fun dispatch(request: RecordedRequest) = at(request) }
        home.dispatcher = object : Dispatcher() { override fun dispatch(request: RecordedRequest) = at(request) }
        session.open(Server("http://127.0.0.1:$port", "abc", away))
        assertEquals("away", api.get<SystemInfo>("/system").version)
        assertEquals(away, session.using)
        // To know if it is there it doesn't send the session.
        assertNull(web.takeRequest().headers["Cookie"])
        assertEquals("sm_session=abc", web.takeRequest().headers["Cookie"])
        home.start(port)
        api.reconnect()
        assertEquals("home", api.get<SystemInfo>("/system").version)
        home.close()
    }

    @Test fun `something else at that address`() = runBlocking {
        web.enqueue(answer("<html>Router</html>"))
        val e = runCatching { api.find(url) }.exceptionOrNull()
        assertTrue("$e", e!!.message!!.contains("isn't a Streaming Media server"))
    }

    @Test fun `an upload goes on after a cut`() = runBlocking {
        val data = ByteArray(2500) { it.toByte() }
        var got = ByteArray(0)
        var cuts = 0
        web.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                if (request.method == "POST") return answer("""{"id":"u1","offset":0,"done":false}""")
                if (request.method == "GET") return answer("""{"id":"u1","offset":${got.size},"size":2500}""")
                val offset = request.url.queryParameter("offset")!!.toInt()
                if (offset != got.size) return answer("""{"error":"Wrong offset"}""", 409)
                val part = request.body!!.toByteArray()
                // Half of the second part arrives, and its answer is an error.
                if (offset == 1000 && cuts++ == 0) {
                    got += part.copyOf(500)
                    return answer("""{"error":"Cut"}""", 409)
                }
                got += part
                return answer("""{"offset":${got.size},"done":${got.size == 2500}}""")
            }
        }
        session.open(Server(url, ""))
        val seen = mutableListOf<Long>()
        Uploader(api, chunk = 1000, pause = 1).send(Source("a.jpg", 2500, Instant.now()) { data.inputStream() }, "/m", "a.jpg") { seen += it }
        assertArrayEquals(data, got)
        assertEquals(2500L, seen.last())
    }
}

/** Only what the session needs from Android. */
private class FakeContext : android.content.ContextWrapper(null) {
    private val saved = mutableMapOf<String, String?>()
    override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences = java.lang.reflect.Proxy.newProxyInstance(
        javaClass.classLoader, arrayOf(SharedPreferences::class.java, SharedPreferences.Editor::class.java),
    ) { proxy, method, args ->
        when (method.name) {
            "getString" -> saved[args[0]] ?: args[1]
            "putString" -> proxy.also { saved[args[0] as String] = args[1] as String? }
            "clear" -> proxy.also { saved.clear() }
            "commit" -> true
            "apply" -> null
            else -> proxy
        }
    } as SharedPreferences
}
