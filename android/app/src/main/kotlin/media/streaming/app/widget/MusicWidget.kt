package media.streaming.app.widget

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.KeyEvent
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.action.actionStartActivity
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.background
import androidx.glance.currentState
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.ContentScale
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import media.streaming.app.R
import media.streaming.app.app
import media.streaming.app.core.Track
import media.streaming.app.ui.MainActivity

private val TITLE = stringPreferencesKey("title")
private val ARTIST = stringPreferencesKey("artist")
private val COVER = stringPreferencesKey("cover")
private val PLAYING = booleanPreferencesKey("playing")

/** What is playing, with its buttons, in the home screen. */
class MusicWidget : GlanceAppWidget() {
    override val sizeMode = SizeMode.Responsive(setOf(DpSize(150.dp, 60.dp), DpSize(270.dp, 60.dp), DpSize(150.dp, 150.dp), DpSize(270.dp, 150.dp)))

    override suspend fun provideGlance(context: Context, id: GlanceId) = provideContent {
        val state = currentState<androidx.datastore.preferences.core.Preferences>()
        Player(state[TITLE], state[ARTIST], state[COVER]?.let { BitmapFactory.decodeFile(it) }, state[PLAYING] == true)
    }

    @Composable
    private fun Player(title: String?, artist: String?, cover: Bitmap?, playing: Boolean) {
        val size = LocalSize.current
        val tall = size.height >= 140.dp
        val box = GlanceModifier.fillMaxSize().background(Color(0xFF16181E)).cornerRadius(24.dp).padding(12.dp).clickable(actionStartActivity<MainActivity>())
        @Composable fun picture(side: Int) = Image(
            if (cover != null) ImageProvider(cover) else ImageProvider(R.drawable.logo), null, GlanceModifier.size(side.dp).cornerRadius(12.dp), ContentScale.Crop,
        )
        @Composable fun words() {
            Text(title ?: "Streaming Media", style = TextStyle(ColorProvider(Color.White), 15.sp, FontWeight.Bold), maxLines = 1)
            Text(artist ?: "Nothing playing", style = TextStyle(ColorProvider(Color(0xFFB9BDC7)), 13.sp), maxLines = 1)
        }
        @Composable fun buttons() = Row(verticalAlignment = Alignment.CenterVertically) {
            if (size.width > 200.dp || tall) Button(R.drawable.ic_previous, "Previous", KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            Button(if (playing) R.drawable.ic_pause else R.drawable.ic_play, if (playing) "Pause" else "Play", KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            Button(R.drawable.ic_next, "Next", KeyEvent.KEYCODE_MEDIA_NEXT)
        }
        if (tall) Column(box, Alignment.CenterVertically, Alignment.CenterHorizontally) {
            Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                picture(if (size.width > 200.dp) 76 else 48)
                Spacer(GlanceModifier.width(12.dp))
                Column(GlanceModifier.defaultWeight()) { words() }
            }
            buttons()
        } else Row(box, verticalAlignment = Alignment.CenterVertically) {
            picture(44)
            Spacer(GlanceModifier.width(10.dp))
            Column(GlanceModifier.defaultWeight()) { words() }
            buttons()
        }
    }
    @Composable
    private fun Button(icon: Int, label: String, key: Int) = Image(
        ImageProvider(icon), label, GlanceModifier.size(44.dp).padding(8.dp).cornerRadius(22.dp).clickable(press(key)), colorFilter = ColorFilter.tint(ColorProvider(Color.White)),
    )
    private fun press(key: Int): Action = actionRunCallback<Press>(actionParametersOf(KEY to key))

    companion object {
        val KEY = ActionParameters.Key<Int>("key")
        private var last: String? = null

        /** Called by the music when something changes. */
        suspend fun refresh(context: Context, track: Track?, playing: Boolean) {
            val ids = GlanceAppWidgetManager(context).getGlanceIds(MusicWidget::class.java)
            if (ids.isEmpty()) return
            val now = "${track?.id} $playing ${ids.size}"
            if (now == last) return
            last = now
            val cover = track?.cover?.let { runCatching { small(context, it) }.getOrNull() }
            for (id in ids) {
                updateAppWidgetState(context, id) {
                    if (track == null) it.clear() else {
                        it[TITLE] = track.title
                        it[ARTIST] = track.artist
                        it[PLAYING] = playing
                        if (cover != null) it[COVER] = cover else it.remove(COVER)
                    }
                }
                MusicWidget().update(context, id)
            }
        }
        /** Widgets can only hold small pictures. */
        private suspend fun small(context: Context, name: String): String = withContext(Dispatchers.IO) {
            val file = File(File(context.cacheDir, "widget").apply { mkdirs() }, "$name.jpg")
            if (!file.exists()) {
                file.parentFile?.listFiles()?.forEach { it.delete() }
                val whole = context.contentResolver.openInputStream(media.streaming.app.play.ArtworkProvider.uri(name))!!.use(BitmapFactory::decodeStream)
                val side = minOf(whole.width, whole.height)
                val square = Bitmap.createBitmap(whole, (whole.width - side) / 2, (whole.height - side) / 2, side, side)
                file.outputStream().use { Bitmap.createScaledBitmap(square, 240, 240, true).compress(Bitmap.CompressFormat.JPEG, 85, it) }
            }
            file.path
        }
    }
}

class Press : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) = withContext(Dispatchers.Main) {
        when (parameters[MusicWidget.KEY]) {
            KeyEvent.KEYCODE_MEDIA_NEXT -> app.music.forward()
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> app.music.back()
            else -> app.music.resume()
        }.join()
    }
}

class MusicWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = MusicWidget()
}
