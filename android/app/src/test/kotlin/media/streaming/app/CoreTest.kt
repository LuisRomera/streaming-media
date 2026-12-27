package media.streaming.app

import java.net.URLDecoder
import media.streaming.app.core.Address
import media.streaming.app.core.Bucket
import media.streaming.app.core.Home
import media.streaming.app.core.HlsRequest
import media.streaming.app.core.PhotoFilter
import media.streaming.app.core.PhotoRef
import media.streaming.app.core.Playback
import media.streaming.app.core.Row
import media.streaming.app.core.Server
import media.streaming.app.core.Timeline
import media.streaming.app.core.UploadPlan
import media.streaming.app.core.Vtt
import media.streaming.app.core.body
import media.streaming.app.core.clock
import media.streaming.app.core.json
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CoreTest {
    @Test fun addresses() {
        assertEquals(listOf("http://192.168.1.10:8096", "http://192.168.1.10", "https://192.168.1.10"), Address.candidates(" 192.168.1.10 "))
        assertEquals(listOf("http://nas.local:9000", "https://nas.local:9000"), Address.candidates("nas.local:9000/"))
        assertEquals(listOf("https://media.example.com", "http://media.example.com:8096"), Address.candidates("Media.Example.com"))
        assertEquals(listOf("https://example.com/films"), Address.candidates("https://example.com/films/?a=1"))
        assertEquals(listOf("http://10.0.0.2:8096"), Address.candidates("http://10.0.0.2:8096/tv/"))
        assertEquals("http://100.100.1.1:8096", Address.candidates("100.100.1.1").first())
        assertEquals(listOf("http://mac.tail1.ts.net:8096", "http://mac.tail1.ts.net", "https://mac.tail1.ts.net"), Address.candidates("mac.tail1.ts.net"))
        for (bad in listOf("", "  ", "a b", "ftp://x", "nas:99999", "nas:", "user@nas", "http://")) assertEquals(bad, emptyList<String>(), Address.candidates(bad))
    }

    @Test fun `the session only goes to the server`() {
        val s = Server("http://nas:8096/media", "secret")
        assertTrue(s.owns("http://nas:8096/media/api/home".toHttpUrl()))
        assertFalse(s.owns("http://100.64.0.9:8096/api/home".toHttpUrl()))
        assertTrue(s.copy(away = "http://100.64.0.9:8096").owns("http://100.64.0.9:8096/api/home".toHttpUrl()))
        for (other in listOf("http://nas:8096/api/home", "http://nas/media/api/home", "https://nas:8096/media/api/home", "http://radio.example/media/api/x")) assertFalse(other, s.owns(other.toHttpUrl()))
    }

    @Test fun `answers of the server`() {
        val home = json.decodeFromString<Home>("""{"continue":[{"file_id":7,"position_ms":5}],"next_up":[],"something_new":1,"movies":[{"id":1,"poster":null,"year":null}]}""")
        assertEquals(7L, home.resume.single().fileId)
        assertEquals(0, home.movies.single().year)
        assertEquals(listOf(Bucket("2026-12-25", 14)), json.decodeFromString<List<Bucket>>("""[["2026-12-25",14]]"""))
        assertEquals(listOf(PhotoRef(3, true, 90), PhotoRef(4, false, 0)), json.decodeFromString<List<PhotoRef>>("[[3,true,90],[4,false,0]]"))
        assertEquals("3-4", json.decodeFromString<UploadPlan>("""{"path":"a","episode":"3-4","follows":null}""").episode)
        assertNull(json.decodeFromString<Playback>("""{"id":1,"next":null}""").next)
        // The cache keeps what it read, so it has to be the same afterwards.
        assertEquals(home, json.decodeFromString<Home>(json.encodeToString(Home.serializer(), home)))
    }

    @Test fun requests() {
        assertEquals("""{"start":1.5,"hevc":true,"force_transcode":false,"player":"p","order":1}""", json.encodeToString(HlsRequest.serializer(), HlsRequest(1.5, player = "p", order = 1)))
        assertEquals("""{"ids":[1,2],"on":true,"name":"a\"b"}""", body("ids" to listOf(1L, 2L), "none" to null, "on" to true, "name" to "a\"b").toString())
    }

    @Test fun `filters travel in an address`() {
        val f = PhotoFilter(dir = "/media/Niños & co/50%", recursive = true)
        assertEquals(f, PhotoFilter.read(URLDecoder.decode(f.encoded, "UTF-8")))
        assertFalse('/' in f.encoded)
    }

    @Test fun timeline() {
        val days = listOf(Bucket("2026-12-25", 3), Bucket("2026-12-24", 950), Bucket("2026-11-02", 390), Bucket("2026-11-01", 20))
        val chunks = Timeline.chunks(days)
        assertEquals(days.sumOf { it.count }, chunks.sumOf { it.limit })
        // One after another, without holes.
        chunks.zipWithNext { a, b -> assertEquals(a.start + a.limit, b.start) }
        assertEquals(listOf(0, 400, 800), chunks.filter { it.from == "2026-12-24" }.map { it.offset })
        for (i in listOf(0, 2, 3, 402, 403, 952, 953, 1362)) assertTrue("$i", chunks[Timeline.chunkAt(chunks, i)].let { i >= it.start && i < it.start + it.limit })

        val rows = Timeline.rows(days, 4, byMonth = true)
        assertEquals(listOf(953, 410), rows.filterIsInstance<Row.Header>().map { it.count })
        assertEquals(1363, rows.filterIsInstance<Row.Photos>().sumOf { it.count })
        assertEquals(4, Timeline.rows(days, 4, byMonth = false).count { it is Row.Header })
        assertTrue(Timeline.chunks(emptyList()).isEmpty())
    }

    @Test fun subtitles() {
        val cues = Vtt.parse("WEBVTT\r\n\r\nNOTE hi\r\n\r\n1\r\n00:01.500 --> 00:03.000 align:start\r\n<i>Hello</i> &amp; bye\r\nTwo\r\n\r\n01:00:00.000 --> 01:00:01.000\r\nLate\r\n\r\nbad --> worse\r\nx\r\n")
        assertEquals(2, cues.size)
        assertEquals("Hello & bye\nTwo", Vtt.at(cues, 1500))
        assertNull(Vtt.at(cues, 3000))
        assertEquals("Late", Vtt.at(cues, 3_600_500))
    }

    @Test fun clocks() {
        assertEquals("1:02:03", clock(3_723_000))
        assertEquals("0:07", clock(7_900))
    }
}
