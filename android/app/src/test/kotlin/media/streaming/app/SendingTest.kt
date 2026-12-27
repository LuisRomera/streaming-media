package media.streaming.app

import java.time.Instant
import java.time.ZoneOffset
import kotlinx.coroutines.test.runTest
import media.streaming.app.core.ApiException
import media.streaming.app.core.FileEntry
import media.streaming.app.offline.Destination
import media.streaming.app.offline.LocalPhoto
import media.streaming.app.offline.Outcome
import media.streaming.app.offline.PhotoSender
import media.streaming.app.offline.PhotoServer
import media.streaming.app.offline.Sent
import media.streaming.app.offline.Source
import media.streaming.app.offline.cleanName
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class SendingTest {
    private val day = Instant.parse("2026-12-25T10:00:00Z")

    private class Disk : PhotoServer {
        val files = sortedMapOf<String, FileEntry>()
        val uploads = mutableListOf<String>()
        override suspend fun list(folder: String): List<FileEntry> {
            if (files.keys.none { it.startsWith("$folder/") }) throw ApiException(404, "Not found")
            return files.filterKeys { it.substringBeforeLast('/') == folder }.values.toList()
        }
        override suspend fun upload(source: Source, folder: String, name: String, overwrite: Boolean) {
            val path = "$folder/$name"
            if (!overwrite && path in files) throw ApiException(409, "It exists")
            uploads += path
            files[path] = FileEntry(path.substringAfterLast('/'), path, size = source.size, modified = source.modified?.epochSecond)
        }
    }
    private fun photo(id: String, name: String, size: Long, changed: Long = 1, date: Instant = day) = LocalPhoto(id, name, size, date, changed) { Source(name, size, date) { ByteArray(size.toInt()).inputStream() } }
    private fun sender(disk: Disk, log: MutableMap<String, Sent>, replaces: Boolean = false) = PhotoSender(Destination("/media", "Phone", true, replaces), log, disk, ZoneOffset.UTC)

    @Test fun `by month, and only once`() = runTest {
        val disk = Disk()
        val log = mutableMapOf<String, Sent>()
        assertEquals(Outcome.Sent, sender(disk, log).send(photo("1", "IMG_1.jpg", 10)))
        assertEquals(listOf("/media/Phone/2026/12/IMG_1.jpg"), disk.uploads)
        // Deleted on the server on purpose: it doesn't come back.
        disk.files.clear()
        assertEquals(Outcome.AlreadyThere, sender(disk, log).send(photo("1", "IMG_1.jpg", 10)))
        assertEquals(1, disk.uploads.size)
    }

    @Test fun `what is already there is skipped, and another one gets a number`() = runTest {
        val disk = Disk()
        sender(disk, mutableMapOf()).send(photo("1", "IMG_1.jpg", 10))
        // Reinstalled: it doesn't remember anything.
        val log = mutableMapOf<String, Sent>()
        val again = sender(disk, log)
        assertEquals(Outcome.AlreadyThere, again.send(photo("1", "IMG_1.JPG", 10)))
        assertEquals(Outcome.Sent, again.send(photo("2", "IMG_1.jpg", 25)))
        assertEquals("/media/Phone/2026/12/IMG_1 (2).jpg", disk.uploads.last())
        assertFalse(again.needs(photo("2", "IMG_1.jpg", 30, changed = 9)))
    }

    @Test fun `replaces only when asked, and never another photo of the phone`() = runTest {
        val disk = Disk()
        val log = mutableMapOf<String, Sent>()
        sender(disk, mutableMapOf()).send(photo("0", "IMG_1.jpg", 10))
        val s = sender(disk, log, replaces = true)
        assertEquals(Outcome.Replaced, s.send(photo("1", "IMG_1.jpg", 20)))
        assertEquals(Outcome.Sent, s.send(photo("2", "img_1.jpg", 30)))
        assertEquals(2, disk.files.size)
        // Edited in the phone.
        assertEquals(Outcome.Replaced, s.send(photo("1", "IMG_1.jpg", 22, changed = 5)))
        assertEquals(22L, disk.files["/media/Phone/2026/12/IMG_1.jpg"]!!.size)
        assertEquals(Outcome.AlreadyThere, s.send(photo("1", "IMG_1.jpg", 22, changed = 6)))
    }

    @Test fun names() {
        assertEquals("trashed.jpg", cleanName(".trashed.jpg"))
        assertEquals("ab.jpg", cleanName("a/b.jpg"))
        assertEquals("/m/2026/12", Destination("/m", "../", true).path(day, ZoneOffset.UTC))
    }
}
