package media.streaming.app.offline

import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.io.File
import java.io.IOException
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import media.streaming.app.R
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.Playback
import media.streaming.app.core.Track
import media.streaming.app.core.await
import media.streaming.app.core.readable
import okhttp3.Request

enum class Kind { Video, Song, Photo }

@Serializable data class Download(
    val id: Long, val kind: Kind, val name: String, val detail: String = "", val image: String? = null,
    val size: Long = 0, val got: Long = 0, val done: Boolean = false, val error: String? = null,
    /** To see it without asking the server. */
    val track: Track? = null, val playback: Playback? = null,
)

/** Files kept in the phone. They are the originals, in the folder of the app, which disappears with it. */
class Downloads(private val context: Context) {
    private val store = Store(File(context.filesDir, "downloads.json"), ListSerializer(Download.serializer()), emptyList())
    private val dir = File(context.getExternalFilesDir(null) ?: context.filesDir, "downloads")
    private val state = MutableStateFlow(store.read())
    val all: StateFlow<List<Download>> = state

    fun file(id: Long) = File(dir, id.toString())
    /** The file, if it is whole. */
    fun local(id: Long): File? = file(id).takeIf { f -> state.value.any { it.id == id && it.done } && f.exists() }

    fun add(items: List<Download>) {
        change { list -> list.filter { d -> items.none { it.id == d.id && d.error != null } }.let { kept -> kept + items.filter { n -> kept.none { it.id == n.id } } } }
        start()
    }
    fun addSongs(tracks: List<Track>) =
        add(tracks.filter { it.stream == null }.map { Download(it.id, Kind.Song, it.title, it.artist, it.cover, track = it) })

    suspend fun addVideo(file: Long) {
        val p = app.api.get<Playback>("/files/$file/playback")
        val title = p.title
        val detail = title?.takeIf { it.season != null }?.let { listOfNotNull("S${it.season} E${it.number}", it.episode).joinToString(" · ") }
        add(listOf(Download(file, Kind.Video, title?.title ?: p.name, detail.orEmpty(), title?.poster, p.size, playback = p)))
    }

    fun remove(ids: Collection<Long>) {
        change { list -> list.filter { it.id !in ids } }
        app.scope.launch(Dispatchers.IO) {
            ids.forEach {
                file(it).delete()
                part(it).delete()
            }
        }
    }
    fun retry() {
        change { list -> list.map { it.copy(error = null) } }
        start()
    }
    fun start() {
        val wifi = context.getSharedPreferences("settings", Context.MODE_PRIVATE).getBoolean("downloads_wifi", false)
        val request = OneTimeWorkRequestBuilder<DownloadWorker>()
            .setConstraints(Constraints(requiredNetworkType = if (wifi) NetworkType.UNMETERED else NetworkType.CONNECTED)).build()
        WorkManager.getInstance(context).enqueueUniqueWork("downloads", ExistingWorkPolicy.APPEND_OR_REPLACE, request)
    }

    private fun part(id: Long) = File(dir, "$id.part")
    private fun change(edit: (List<Download>) -> List<Download>) {
        state.update(edit)
        app.scope.launch { store.write(state.value) }
    }
    private fun set(id: Long, edit: (Download) -> Download) = change { list -> list.map { if (it.id == id) edit(it) else it } }
    internal fun next() = state.value.firstOrNull { !it.done && it.error == null }

    /** Goes on from where it was left. */
    internal suspend fun fetch(d: Download, tell: suspend (Download) -> Unit) = withContext(Dispatchers.IO) {
        dir.mkdirs()
        val part = part(d.id)
        val had = part.length()
        try {
            val request = Request.Builder().url(app.api.stream(d.id)).apply { if (had > 0) header("Range", "bytes=$had-") }.build()
            app.api.http.newCall(request).await().use { r ->
                if (r.code == 416) {
                    part.delete()
                    throw IOException("The file has changed. Try again.")
                }
                if (!r.isSuccessful) throw ApiException(r.code, if (r.code == 404) "It is no longer on the server" else "The server answered with an error (${r.code})")
                val from = if (r.code == 206) had else 0
                val length = r.body.contentLength()
                val total = if (length > 0) from + length else d.size
                if (total - from > dir.usableSpace - RESERVE) throw ApiException(-1, "There isn't enough space on this device")
                var got = from
                var told = 0L
                java.io.FileOutputStream(part, from > 0).use { out ->
                    val input = r.body.byteStream()
                    val buffer = ByteArray(1 shl 17)
                    while (true) {
                        coroutineContext.ensureActive()
                        // Removed from the list meanwhile.
                        if (state.value.none { it.id == d.id }) return@use
                        val n = input.read(buffer)
                        if (n < 0) break
                        out.write(buffer, 0, n)
                        got += n
                        val now = System.currentTimeMillis()
                        if (now - told > 700) {
                            told = now
                            state.update { list -> list.map { if (it.id == d.id) it.copy(got = got, size = total) else it } }
                            tell(d.copy(got = got, size = total))
                        }
                    }
                }
                if (state.value.none { it.id == d.id }) return@withContext part.delete().let { }
                if (total > 0 && got < total) throw IOException("The connection was lost")
                part.renameTo(file(d.id))
                set(d.id) { it.copy(done = true, got = got, size = got) }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            set(d.id) { it.copy(error = e.readable()) }
        }
    }
    private companion object {
        const val RESERVE = 200L shl 20
    }
}

/** Downloads with the app closed too, with a notice while it lasts. */
class DownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        runCatching { setForeground(notice("Downloading", null)) }
        while (true) {
            val d = app.downloads.next() ?: return Result.success()
            try {
                app.downloads.fetch(d) {
                    runCatching { setForeground(notice(it.name, if (it.size > 0) (it.got * 100 / it.size).toInt() else null)) }
                }
            } catch (e: IOException) {
                // The network failed: WorkManager calls again when it is back.
                return if (runAttemptCount < 20) Result.retry() else Result.failure()
            }
        }
    }
    override suspend fun getForegroundInfo() = notice("Downloading", null)
    private fun notice(text: String, percent: Int?) = working(applicationContext, 11, "Downloading", text, percent)
}

const val WORK_CHANNEL = "work"

fun working(context: Context, id: Int, title: String, text: String, percent: Int?): ForegroundInfo {
    val manager = context.getSystemService(android.app.NotificationManager::class.java)
    manager.createNotificationChannel(android.app.NotificationChannel(WORK_CHANNEL, "Downloads and backup", android.app.NotificationManager.IMPORTANCE_LOW))
    val open = android.app.PendingIntent.getActivity(
        context, 0, android.content.Intent(context, media.streaming.app.ui.MainActivity::class.java), android.app.PendingIntent.FLAG_IMMUTABLE,
    )
    val notice = NotificationCompat.Builder(context, WORK_CHANNEL).setSmallIcon(R.drawable.ic_mark).setContentTitle(title).setContentText(text)
        .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open).setProgress(100, percent ?: 0, percent == null).build()
    return if (Build.VERSION.SDK_INT >= 29) ForegroundInfo(id, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) else ForegroundInfo(id, notice)
}
