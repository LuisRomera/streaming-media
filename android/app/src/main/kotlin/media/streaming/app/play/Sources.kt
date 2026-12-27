package media.streaming.app.play

import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import media.streaming.app.StreamingApp

/** Reads from the server with the session of the app, or from what was downloaded. */
@OptIn(UnstableApi::class)
fun sources(app: StreamingApp): DataSource.Factory {
    val network = OkHttpDataSource.Factory { app.api.http.newCall(it) }.setUserAgent("StreamingMedia Android")
    return ResolvingDataSource.Factory(DefaultDataSource.Factory(app, network)) { spec ->
        val file = spec.uri.takeIf { it.scheme == "library" }?.lastPathSegment?.toLongOrNull() ?: return@Factory spec
        val local = app.downloads.local(file)
        // Android doesn't know WMA, AIFF or APE: the server converts them.
        val address = app.api.stream(file) + if (spec.uri.getQueryParameter("convert") != null) "?compatible=true" else ""
        spec.withUri(if (local != null) Uri.fromFile(local) else Uri.parse(address))
    }
}

/** It doesn't depend on the server, whose address may change while there is a queue. */
fun libraryUri(file: Long, convert: Boolean = false): Uri = Uri.parse("library://file/$file" + if (convert) "?convert=1" else "")
