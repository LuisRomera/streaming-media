package media.streaming.app.offline

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.core.content.edit
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.io.File
import java.io.IOException
import java.time.Instant
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.FileEntry
import media.streaming.app.core.FileListing
import media.streaming.app.core.Server
import media.streaming.app.core.json
import media.streaming.app.core.readable

@Serializable data class BackupSettings(
    /** Null until it is chosen: nothing is sent before that. */
    val to: Destination? = null,
    val on: Boolean = false, val videos: Boolean = true, val wifi: Boolean = true,
    /** Folders of the device. Null: those of the camera. */
    val folders: Set<String>? = null,
)
data class BackupStatus(val running: Boolean = false, val left: Int? = null, val sent: Int = 0, val name: String? = null, val error: String? = null, val failed: Int = 0)
data class DeviceFolder(val id: String, val name: String, val camera: Boolean, val count: Int)

/** Copies the photos of this device to the server. */
class Backup(private val context: Context) {
    private val saved = context.getSharedPreferences("backup", Context.MODE_PRIVATE)
    private val chosen = MutableStateFlow(saved.getString("settings", null)?.let { runCatching { json.decodeFromString(BackupSettings.serializer(), it) }.getOrNull() } ?: BackupSettings())
    val settings: StateFlow<BackupSettings> = chosen
    val status = MutableStateFlow(BackupStatus())

    fun set(settings: BackupSettings) {
        chosen.value = settings
        saved.edit { putString("settings", json.encodeToString(BackupSettings.serializer(), settings)) }
        schedule()
    }
    /** Another server has other folders. */
    fun turnOff() = set(BackupSettings())

    /** Now, and from time to time with the app closed. */
    fun schedule() {
        val work = WorkManager.getInstance(context)
        val s = chosen.value
        if (!s.on || s.to == null || !allowed()) {
            work.cancelUniqueWork("backup")
            work.cancelUniqueWork("backup-often")
            return
        }
        val rules = Constraints(requiredNetworkType = if (s.wifi) NetworkType.UNMETERED else NetworkType.CONNECTED, requiresBatteryNotLow = true)
        work.enqueueUniquePeriodicWork("backup-often", ExistingPeriodicWorkPolicy.UPDATE, PeriodicWorkRequestBuilder<BackupWorker>(4, TimeUnit.HOURS).setInitialDelay(1, TimeUnit.HOURS).setConstraints(rules).build())
        work.enqueueUniqueWork("backup", ExistingWorkPolicy.REPLACE, OneTimeWorkRequestBuilder<BackupWorker>().setConstraints(rules).build())
    }

    fun allowed() = permissions().filter { it != Manifest.permission.ACCESS_MEDIA_LOCATION && it != Manifest.permission.POST_NOTIFICATIONS }
        .any { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }

    private fun logFile(server: Server) = File(context.filesDir, "backup-${Integer.toHexString(server.url.hashCode())}.json")

    suspend fun folders(): List<DeviceFolder> = withContext(Dispatchers.IO) {
        val found = LinkedHashMap<String, DeviceFolder>()
        query(null, true) { id, name, path, _ ->
            val old = found[id]
            found[id] = old?.copy(count = old.count + 1) ?: DeviceFolder(id, name, path.startsWith("DCIM/", true) || "/DCIM/" in path, 1)
        }
        found.values.sortedWith(compareByDescending<DeviceFolder> { it.camera }.thenByDescending { it.count })
    }

    /** Oldest first, so that if it is interrupted it is easy to see where it got to. */
    private fun photos(s: BackupSettings): List<LocalPhoto> {
        val list = mutableListOf<LocalPhoto>()
        query(s.folders, s.videos) { _, _, path, photo ->
            if (s.folders != null || path.startsWith("DCIM/", true) || "/DCIM/" in path) list += photo
        }
        return list
    }

    private fun query(folders: Set<String>?, videos: Boolean, each: (String, String, String, LocalPhoto) -> Unit) {
        val files = MediaStore.Files.getContentUri("external")
        val pathColumn = if (Build.VERSION.SDK_INT >= 29) MediaStore.Files.FileColumns.RELATIVE_PATH else @Suppress("DEPRECATION") MediaStore.Files.FileColumns.DATA
        val columns = arrayOf(
            MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.DISPLAY_NAME, MediaStore.Files.FileColumns.SIZE, "datetaken",
            MediaStore.Files.FileColumns.DATE_MODIFIED, MediaStore.Files.FileColumns.MEDIA_TYPE, "bucket_id", "bucket_display_name", pathColumn,
        )
        val types = listOfNotNull(MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE, MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO.takeIf { videos })
        context.contentResolver.query(files, columns, "media_type IN (${types.joinToString()}) AND _size > 0", null, "date_modified ASC")?.use { c ->
            while (c.moveToNext()) {
                val bucket = c.getString(6) ?: ""
                if (folders != null && bucket !in folders) continue
                val id = c.getLong(0)
                val video = c.getInt(5) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
                val modified = c.getLong(4)
                val taken = c.getLong(3).takeIf { it > 0 } ?: (modified * 1000)
                val name = c.getString(1) ?: "$id"
                val size = c.getLong(2)
                val date = Instant.ofEpochMilli(taken)
                each(bucket, c.getString(7) ?: "Others", c.getString(8) ?: "", LocalPhoto("$id", name, size, date, modified) { source(id, video, name, size, date) })
            }
        }
    }

    private fun source(id: Long, video: Boolean, name: String, size: Long, date: Instant): Source {
        var uri = ContentUris.withAppendedId(if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
        // Without this Android removes the place where the photo was taken.
        if (Build.VERSION.SDK_INT >= 29 && ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            uri = MediaStore.setRequireOriginal(uri)
        }
        return Source(name, size, date) { context.contentResolver.openInputStream(uri) ?: throw IOException("The photo can't be read") }
    }

    /** Returns whether the network failed and it is worth trying later. */
    suspend fun run(notice: suspend (String, Int?) -> Unit): Boolean {
        val settings = chosen.value
        val to = settings.to ?: return false
        val server = app.session.server.value?.takeIf { it.token != null } ?: return false
        val store = Store(logFile(server), MapSerializer(String.serializer(), Sent.serializer()), emptyMap())
        val log = withContext(Dispatchers.IO) { store.read().toMutableMap() }
        val uploader = Uploader(app.api)
        val sender = PhotoSender(to, log, object : PhotoServer {
            override suspend fun list(folder: String): List<FileEntry> = app.api.get<FileListing>("/fs/list", "path" to folder).entries
            override suspend fun upload(source: Source, folder: String, name: String, overwrite: Boolean) = uploader.send(source, folder, name, overwrite)
        })
        status.value = BackupStatus(running = true)
        var unsaved = 0
        try {
            val waiting = withContext(Dispatchers.IO) { photos(settings).filter(sender::needs) }
            status.update { it.copy(left = waiting.size) }
            for ((i, photo) in waiting.withIndex()) {
                status.update { it.copy(name = photo.name, left = waiting.size - i) }
                notice("${i + 1} of ${waiting.size}", i * 100 / waiting.size)
                try {
                    if (sender.send(photo) != Outcome.AlreadyThere) status.update { it.copy(sent = it.sent + 1) }
                    if (++unsaved >= 25) {
                        store.write(log.toMap())
                        unsaved = 0
                    }
                } catch (e: ApiException) {
                    status.update { it.copy(error = e.readable()) }
                    if (e.offline) return true
                    // Without session, folder or space the rest would fail too.
                    if (e.status in setOf(401, 403, 404, 507) || e.status >= 500) return false
                    status.update { it.copy(failed = it.failed + 1) }
                } catch (e: IOException) {
                    status.update { it.copy(failed = it.failed + 1, error = "${photo.name} can't be read") }
                } catch (e: SecurityException) {
                    status.update { it.copy(failed = it.failed + 1, error = "${photo.name} can't be read") }
                }
            }
            status.update { it.copy(left = 0) }
            return false
        } finally {
            withContext(NonCancellable) { store.write(log.toMap()) }
            status.update { it.copy(running = false, name = null) }
            if (status.value.sent > 0) app.changed()
        }
    }

    companion object {
        fun permissions(): List<String> = when {
            Build.VERSION.SDK_INT >= 33 -> listOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.ACCESS_MEDIA_LOCATION, Manifest.permission.POST_NOTIFICATIONS)
            Build.VERSION.SDK_INT >= 29 -> listOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.ACCESS_MEDIA_LOCATION)
            else -> listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }
}

class BackupWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        // The one of every few hours may arrive while the other works.
        if (app.backup.status.value.running) return Result.success()
        val again = app.backup.run { text, percent -> runCatching { setForeground(working(applicationContext, 12, "Copying your photos", text, percent)) } }
        return if (again && runAttemptCount < 5) Result.retry() else Result.success()
    }
    override suspend fun getForegroundInfo() = working(applicationContext, 12, "Copying your photos", "", null)
}
