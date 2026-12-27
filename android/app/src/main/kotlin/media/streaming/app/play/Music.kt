package media.streaming.app.play

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Bundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.guava.await
import kotlinx.coroutines.launch
import media.streaming.app.StreamingApp
import media.streaming.app.app
import media.streaming.app.core.Track
import media.streaming.app.core.json
import media.streaming.app.ui.say

private const val TRACK = "track"
/** What Android plays without help. The rest is converted by the server. */
private val KNOWN = setOf("mp3", "m4a", "m4b", "mp4", "aac", "flac", "wav", "ogg", "oga", "opus", "mka")

fun Track.item(): MediaItem {
    val metadata = MediaMetadata.Builder()
        .setTitle(title).setArtist(artist).setAlbumTitle(album)
        .setTrackNumber(trackNo.takeIf { it > 0 })
        .setArtworkUri(cover?.let(ArtworkProvider::uri))
        .setMediaType(if (stream != null) MediaMetadata.MEDIA_TYPE_RADIO_STATION else MediaMetadata.MEDIA_TYPE_MUSIC)
        .setIsPlayable(true).setIsBrowsable(false)
        .setExtras(Bundle().apply { putString(TRACK, json.encodeToString(Track.serializer(), this@item)) })
        .build()
    return MediaItem.Builder().setMediaId("track/$id").setMediaMetadata(metadata)
        .setUri(stream?.let(Uri::parse) ?: libraryUri(id, ext != null && ext.lowercase() !in KNOWN)).build()
}
val MediaItem.track: Track? get() = mediaMetadata.extras?.getString(TRACK)?.let { runCatching { json.decodeFromString(Track.serializer(), it) }.getOrNull() }

/** What the screens see of the music, which plays in [MusicService] and goes on without them. */
class Music(private val context: StreamingApp) {
    var track: Track? by mutableStateOf(null); private set
    var queue: List<Track> by mutableStateOf(emptyList()); private set
    var index by mutableIntStateOf(0); private set
    var playing by mutableStateOf(false); private set
    var loading by mutableStateOf(false); private set
    var shuffle by mutableStateOf(false); private set
    var repeat by mutableIntStateOf(Player.REPEAT_MODE_OFF); private set
    /** Song that a radio station says it is playing. */
    var onAir: String? by mutableStateOf(null); private set
    /** When it will stop, in milliseconds since 1970. */
    var sleepAt: Long? by mutableStateOf(null); private set

    private var controller: CompletableDeferred<MediaController>? = null

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = read(player)
        override fun onPlayerError(error: PlaybackException) {
            say(if (track?.stream != null) "The station can't be heard now" else "This song can't be played")
        }
    }

    private fun read(p: Player) {
        val item = p.currentMediaItem
        track = item?.track
        index = p.currentMediaItemIndex
        playing = p.isPlaying || (p.playWhenReady && p.playbackState == Player.STATE_BUFFERING)
        loading = p.playbackState == Player.STATE_BUFFERING
        shuffle = p.shuffleModeEnabled
        repeat = p.repeatMode
        if (queue.size != p.mediaItemCount || queue.indices.any { queue[it].id != idOf(p.getMediaItemAt(it)) }) {
            queue = List(p.mediaItemCount) { p.getMediaItemAt(it).track }.filterNotNull()
        }
        val said = p.mediaMetadata.title?.toString()
        onAir = said?.takeIf { track?.stream != null && it.isNotBlank() && it != track?.title }
    }
    private fun idOf(item: MediaItem) = item.mediaId.substringAfterLast('/').toLongOrNull()

    /** Connects with the service, which starts then. */
    suspend fun connect(): MediaController {
        controller?.let { c ->
            if (!c.isCompleted || c.await().isConnected) return c.await()
        }
        val mine = CompletableDeferred<MediaController>()
        controller = mine
        val token = SessionToken(context, ComponentName(context, MusicService::class.java))
        val c = MediaController.Builder(context, token).buildAsync().await()
        c.addListener(listener)
        read(c)
        mine.complete(c)
        return c
    }
    private fun run(work: (MediaController) -> Unit) = context.scope.launch { work(connect()) }

    fun play(tracks: List<Track>, at: Int = 0, shuffled: Boolean = false) {
        if (tracks.isEmpty()) return
        run {
            it.shuffleModeEnabled = shuffled
            it.setMediaItems(tracks.map(Track::item), if (shuffled) tracks.indices.random() else at, C.TIME_UNSET)
            it.prepare()
            it.play()
        }
    }
    fun next(tracks: List<Track>) = run {
        if (it.mediaItemCount == 0 || track?.stream != null) return@run play(tracks)
        it.addMediaItems(it.currentMediaItemIndex + 1, tracks.map(Track::item))
        say("It plays next")
    }
    fun last(tracks: List<Track>) = run {
        if (it.mediaItemCount == 0 || track?.stream != null) return@run play(tracks)
        it.addMediaItems(tracks.map(Track::item))
        say("Added to the queue")
    }
    fun toggle() = run {
        if (it.isPlaying) it.pause()
        else {
            // A station goes on where it is by then, not where it was left.
            if (track?.stream != null) it.seekToDefaultPosition()
            if (it.playbackState == Player.STATE_IDLE || it.playbackState == Player.STATE_ENDED) it.prepare()
            it.play()
        }
    }
    /** From the widget, where there may be nothing in the player: then it goes on with the last thing. */
    fun resume() = run {
        if (it.mediaItemCount > 0) toggle() else it.sendCustomCommand(MusicService.LAST, Bundle.EMPTY)
    }
    fun pause() { if (playing) run { it.pause() } }
    fun forward() = run { it.seekToNext() }
    fun back() = run { it.seekToPrevious() }
    fun seek(ms: Long) = run { it.seekTo(ms) }
    fun jump(to: Int) = run {
        it.seekToDefaultPosition(to)
        it.prepare()
        it.play()
    }
    fun remove(at: Int) = run { it.removeMediaItem(at) }
    fun move(from: Int, to: Int) = run { it.moveMediaItem(from, to) }
    fun shuffle(on: Boolean) = run { it.shuffleModeEnabled = on }
    fun cycleRepeat() = run {
        it.repeatMode = when (it.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
    }
    fun stop() {
        if (track != null) run {
            it.stop()
            it.clearMediaItems()
        }
    }
    fun sleep(minutes: Int?) {
        sleepAt = minutes?.let { System.currentTimeMillis() + it * 60_000L }
        val at = sleepAt ?: return
        context.scope.launch {
            kotlinx.coroutines.delay(at - System.currentTimeMillis())
            if (sleepAt == at) {
                sleepAt = null
                connect().pause()
            }
        }
    }

    /** Read by who draws the time, not kept as state: it would redraw everything each second. */
    fun position(): Long = connected?.currentPosition ?: 0
    fun duration(): Long = connected?.duration?.takeIf { it > 0 } ?: track?.durationMs ?: 0
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    private val connected get() = controller?.takeIf { it.isCompleted }?.getCompleted()
}
