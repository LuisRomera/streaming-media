package media.streaming.app.offline

import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import kotlin.math.absoluteValue
import kotlinx.serialization.Serializable
import media.streaming.app.core.ApiException
import media.streaming.app.core.FileEntry

/** Where the photos of this device go on the server, and how. */
@Serializable data class Destination(
    /** Folder of the server. It must exist. */
    val folder: String,
    /** Folders inside it, created when needed. */
    val subfolder: String = "",
    /** Adds folders like `2026/12`. */
    val byMonth: Boolean = true,
    /** Files with the same name are replaced. If not, photos already there are skipped, and different ones get a number. */
    val replaces: Boolean = false,
) {
    fun path(date: Instant, zone: ZoneId): String {
        val d = date.atZone(zone)
        val month = if (byMonth) "%04d/%02d".format(d.year, d.monthValue) else ""
        return listOf(folder, subfolder.split('/').map(::cleanName).filter { it.isNotEmpty() }.joinToString("/"), month).filter { it.isNotEmpty() }.joinToString("/")
    }
}

/** Only what the server accepts and doesn't ignore: it skips names that start with these. */
fun cleanName(name: String): String = Normalizer.normalize(name, Normalizer.Form.NFC)
    .filterNot { it.isISOControl() || it in "/\\:" }.trimStart('.', '@', ' ').take(120).trim()

class LocalPhoto(val id: String, name: String, val size: Long, val date: Instant, val changed: Long, val source: () -> Source) {
    val name = cleanName(name).ifEmpty { "Photo.jpg" }
}

@Serializable data class Sent(val path: String, val changed: Long)

/** What the backup needs from the server. */
interface PhotoServer {
    suspend fun list(folder: String): List<FileEntry>
    suspend fun upload(source: Source, folder: String, name: String, overwrite: Boolean)
}

enum class Outcome { Sent, Replaced, AlreadyThere }

/**
 * Sends photos one by one. `log` has those already sent, which aren't sent again even if they are deleted there.
 * It never deletes anything on the server.
 */
class PhotoSender(private val to: Destination, private val log: MutableMap<String, Sent>, private val server: PhotoServer, private val zone: ZoneId = ZoneId.systemDefault()) {
    /** Lowercase, as some disks don't tell them apart. */
    private val taken = log.values.mapTo(HashSet()) { it.path.lowercase() }
    /** Contents of the folder in use: most photos in a row share it. */
    private var listing: Pair<String, Map<String, FileEntry>>? = null

    fun needs(photo: LocalPhoto): Boolean {
        val sent = log[photo.id] ?: return true
        return to.replaces && photo.changed > sent.changed
    }

    suspend fun send(photo: LocalPhoto): Outcome {
        if (!needs(photo)) return Outcome.AlreadyThere
        log[photo.id]?.let { return update(photo, it.path) }
        val folder = to.path(photo.date, zone)
        var number = 1
        var retried = false
        while (true) {
            val name = numbered(photo.name, number)
            // Another photo of this device with the same name: it is never replaced.
            if ("$folder/$name".lowercase() in taken) {
                number++
                continue
            }
            val there = entries(folder)[name.lowercase()]
            if (there != null) {
                // The same one, sent when this device had no record of it.
                val sameDate = there.modified?.let { (it - photo.date.epochSecond).absoluteValue <= 1 } == true
                if (!there.isDir && (there.size == photo.size || (!to.replaces && sameDate))) return remember(photo, "$folder/${there.name}", Outcome.AlreadyThere)
                if (there.isDir || !to.replaces) {
                    number++
                    continue
                }
            }
            try {
                upload(photo, folder, there?.name ?: name, there != null)
                return remember(photo, "$folder/${there?.name ?: name}", if (there == null) Outcome.Sent else Outcome.Replaced)
            } catch (e: ApiException) {
                // Something else put it there after the folder was read.
                if (e.status != 409 || there != null || retried) throw e
                retried = true
                listing = null
            }
        }
    }

    /** It was edited after sending it. Its copy keeps its place, favorites and albums. */
    private suspend fun update(photo: LocalPhoto, path: String): Outcome {
        val folder = path.substringBeforeLast('/')
        val name = path.substringAfterLast('/')
        if (entries(folder)[name.lowercase()] == null) listing = null
        // Deleted there on purpose. Marking it as a favorite is a change too, but not of its contents.
        val there = entries(folder)[name.lowercase()] ?: return remember(photo, path, Outcome.AlreadyThere)
        if (there.size == photo.size) return remember(photo, path, Outcome.AlreadyThere)
        upload(photo, folder, there.name, true)
        listing = null
        return remember(photo, path, Outcome.Replaced)
    }

    /** From the chosen folder, so that those below it are created. */
    private suspend fun upload(photo: LocalPhoto, folder: String, name: String, overwrite: Boolean) {
        val below = folder.removePrefix(to.folder).trimStart('/')
        server.upload(photo.source(), to.folder, if (below.isEmpty()) name else "$below/$name", overwrite)
    }
    private suspend fun entries(folder: String): Map<String, FileEntry> {
        listing?.let { if (it.first == folder) return it.second }
        val found = try {
            server.list(folder)
        } catch (e: ApiException) {
            if (e.status != 404) throw e
            emptyList()
        }
        return found.associateBy { Normalizer.normalize(it.name, Normalizer.Form.NFC).lowercase() }.also { listing = folder to it }
    }
    private fun remember(photo: LocalPhoto, path: String, outcome: Outcome): Outcome {
        log[photo.id] = Sent(path, photo.changed)
        taken += path.lowercase()
        return outcome
    }
    private fun numbered(name: String, n: Int): String {
        if (n == 1) return name
        val dot = name.lastIndexOf('.')
        return if (dot > 0) "${name.take(dot)} ($n)${name.drop(dot)}" else "$name ($n)"
    }
}
