package media.streaming.app.play

import android.content.ContentProvider
import android.content.ContentValues
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException
import media.streaming.app.app
import okhttp3.Request

/** Gives the covers to the lock screen and to Android Auto, which can't enter the server. */
class ArtworkProvider : ContentProvider() {
    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        // Only names such as the server makes them: with this it can't leave its folder.
        val name = uri.lastPathSegment?.takeIf { Regex("[A-Za-z0-9_-]+(\\.[A-Za-z0-9]+)?").matches(it) } ?: throw FileNotFoundException()
        val dir = File(context!!.cacheDir, "covers").apply { mkdirs() }
        val file = File(dir, name)
        if (!file.exists()) {
            val part = File.createTempFile("cover", null, dir)
            try {
                app.api.http.newCall(Request.Builder().url(app.api.artwork(name)!!).build()).execute().use { r ->
                    if (!r.isSuccessful) throw FileNotFoundException()
                    part.outputStream().use { r.body.byteStream().copyTo(it) }
                }
                part.renameTo(file)
            } catch (e: Exception) {
                part.delete()
                throw FileNotFoundException(e.message)
            }
            dir.listFiles().orEmpty().sortedByDescending { it.lastModified() }.drop(300).forEach { it.delete() }
        }
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }
    override fun getType(uri: Uri) = "image/*"
    override fun query(uri: Uri, p: Array<out String>?, s: String?, a: Array<out String>?, o: String?) = null
    override fun insert(uri: Uri, values: ContentValues?) = null
    override fun delete(uri: Uri, s: String?, a: Array<out String>?) = 0
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<out String>?) = 0

    companion object {
        fun uri(name: String): Uri = Uri.parse("content://media.streaming.app.artwork/$name")
    }
}
