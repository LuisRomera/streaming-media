package media.streaming.app.play

import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.CommandButton
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.ListenableFuture
import java.io.File
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.guava.future
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import media.streaming.app.app
import media.streaming.app.core.Album
import media.streaming.app.core.AlbumDetail
import media.streaming.app.core.Mix
import media.streaming.app.core.MixDetail
import media.streaming.app.core.MusicHistory
import media.streaming.app.core.Page
import media.streaming.app.core.Playlist
import media.streaming.app.core.PlaylistDetail
import media.streaming.app.core.Radio
import media.streaming.app.core.SearchResults
import media.streaming.app.core.Track
import media.streaming.app.core.fetchOrKept
import media.streaming.app.offline.Kind
import media.streaming.app.offline.Store
import media.streaming.app.ui.MainActivity
import media.streaming.app.widget.MusicWidget

@Serializable data class Left(val tracks: List<Track> = emptyList(), val index: Int = 0, val positionMs: Long = 0)

/** Plays the music with the app closed, in the lock screen, headphones, watches and Android Auto. */
@OptIn(UnstableApi::class)
class MusicService : MediaLibraryService() {
    private lateinit var session: MediaLibrarySession
    private lateinit var player: ExoPlayer
    private val left by lazy { Store(File(filesDir, "queue.json"), Left.serializer(), Left()) }
    private var counting: Job? = null
    private var tries = 0

    override fun onCreate() {
        super.onCreate()
        player = ExoPlayer.Builder(this)
            .setMediaSourceFactory(DefaultMediaSourceFactory(sources(app)))
            .setAudioAttributes(AudioAttributes.Builder().setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).setUsage(C.USAGE_MEDIA).build(), true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        player.addListener(listener)
        val open = PendingIntent.getActivity(
            this, 1, Intent(this, MainActivity::class.java).putExtra(MainActivity.PLAYER, true), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        session = MediaLibrarySession.Builder(this, player, Library()).setSessionActivity(open).setMediaButtonPreferences(listOf(heart())).build()
        app.scope.launch { app.favorites.load(); refresh() }
    }
    override fun onGetSession(info: MediaSession.ControllerInfo) = session

    /** The app was swept away: the music goes on if it was playing. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (!player.playWhenReady || player.mediaItemCount == 0) stopSelf()
    }
    override fun onDestroy() {
        keep()
        session.release()
        player.release()
        super.onDestroy()
    }

    private val listener = object : Player.Listener {
        override fun onMediaItemTransition(item: MediaItem?, reason: Int) {
            tries = 0
            count()
            refresh()
            keep()
        }
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (isPlaying) {
                tries = 0
                count()
            } else keep()
            refresh()
        }
        override fun onPlayerError(error: PlaybackException) {
            val live = player.currentMediaItem?.track?.stream != null
            // In a tunnel: for a station, about a minute.
            if (tries < if (live) 12 else 3) {
                tries++
                app.scope.launch {
                    delay(if (live) 5000 else 1500L * tries)
                    if (!live) app.api.reconnect()
                    if (player.playbackState == Player.STATE_IDLE && player.playWhenReady) player.prepare()
                }
            } else if (!live && player.hasNextMediaItem()) {
                player.seekToNextMediaItem()
                player.prepare()
            }
        }
    }

    /** It counts after 20 seconds, or half of it if it is shorter, as in the web page. */
    private fun count() {
        counting?.cancel()
        val track = player.currentMediaItem?.track?.takeIf { it.stream == null } ?: return
        if (!player.isPlaying) return
        counting = app.scope.launch {
            val enough = minOf(20_000L, maxOf(track.durationMs / 2, 1000))
            while (player.currentPosition < enough) delay(1000)
            if (counted != track.id to player.currentMediaItemIndex) {
                counted = track.id to player.currentMediaItemIndex
                app.plays.add(track.id)
            }
        }
    }
    private var counted: Pair<Long, Int>? = null

    private fun keep() {
        val tracks = List(player.mediaItemCount) { player.getMediaItemAt(it).track }.filterNotNull()
        if (tracks.isEmpty()) return
        val now = Left(tracks.take(2000), player.currentMediaItemIndex, player.currentPosition)
        app.scope.launch { left.write(now) }
    }

    private fun heart(): CommandButton {
        val on = player.currentMediaItem?.track?.id in app.favorites.ids
        return CommandButton.Builder(if (on) CommandButton.ICON_HEART_FILLED else CommandButton.ICON_HEART_UNFILLED)
            .setDisplayName(if (on) "Remove from Favorites" else "Add to Favorites").setSessionCommand(HEART)
            .setEnabled(player.currentMediaItem?.track?.stream == null).build()
    }
    private fun refresh() {
        session.setMediaButtonPreferences(listOf(heart()))
        app.scope.launch { MusicWidget.refresh(this@MusicService, player.currentMediaItem?.track, player.isPlaying) }
    }

    // What Android Auto and the assistant can look through ----------------------

    private inner class Library : MediaLibrarySession.Callback {
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
            val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon().add(HEART).add(LAST).build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session).setAvailableSessionCommands(commands).build()
        }
        override fun onCustomCommand(session: MediaSession, controller: MediaSession.ControllerInfo, command: SessionCommand, args: Bundle): ListenableFuture<SessionResult> {
            if (command == HEART) player.currentMediaItem?.track?.let {
                app.favorites.toggle(it.id)
                refresh()
            }
            if (command == LAST) {
                val last = left.read()
                if (last.tracks.isNotEmpty()) {
                    player.setMediaItems(last.tracks.map(Track::item), last.index.coerceIn(last.tracks.indices), last.positionMs)
                    player.prepare()
                    player.play()
                }
            }
            return app.scope.future { SessionResult(SessionResult.RESULT_SUCCESS) }
        }
        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, params: LibraryParams?) =
            app.scope.future { LibraryResult.ofItem(folder("root", "Streaming Media"), params) }

        override fun onGetChildren(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int, params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> = app.scope.future {
            val items = runCatching { children(parentId) }.getOrDefault(emptyList())
            LibraryResult.ofItemList(items.drop(page * pageSize).take(pageSize), params)
        }
        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String): ListenableFuture<LibraryResult<MediaItem>> =
            app.scope.future { LibraryResult.ofItem(folder(mediaId, ""), null) }

        override fun onSearch(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, params: LibraryParams?): ListenableFuture<LibraryResult<Void>> =
            app.scope.future {
                session.notifySearchResultChanged(browser, query, find(query).size, params)
                LibraryResult.ofVoid()
            }
        override fun onGetSearchResult(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, page: Int, pageSize: Int, params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> =
            app.scope.future { LibraryResult.ofItemList(find(query).drop(page * pageSize).take(pageSize).map(Track::item), params) }

        /** Others only send the identifier of a song, sometimes together with the list it was in. */
        override fun onSetMediaItems(
            session: MediaSession, controller: MediaSession.ControllerInfo, items: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long,
        ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> = app.scope.future {
            val one = items.singleOrNull()
            val spoken = one?.requestMetadata?.searchQuery
            if (spoken != null) {
                val found = runCatching { if (spoken.isBlank()) fetchOrKept<MusicHistory>("/music/history").recent else find(spoken) }.getOrDefault(emptyList())
                return@future MediaSession.MediaItemsWithStartPosition(found.map(Track::item), 0, C.TIME_UNSET)
            }
            if (one != null && one.track == null) {
                val list = shown.firstOrNull { l -> l.any { it.mediaId == one.mediaId } }
                if (list != null) return@future MediaSession.MediaItemsWithStartPosition(list, list.indexOfFirst { it.mediaId == one.mediaId }, C.TIME_UNSET)
            }
            MediaSession.MediaItemsWithStartPosition(items.mapNotNull(::whole), startIndex, startPositionMs)
        }
        override fun onAddMediaItems(session: MediaSession, controller: MediaSession.ControllerInfo, items: MutableList<MediaItem>): ListenableFuture<List<MediaItem>> =
            app.scope.future { items.mapNotNull(::whole) }

        /** The play button of the headphones, with nothing open. */
        override fun onPlaybackResumption(session: MediaSession, controller: MediaSession.ControllerInfo, isForPlayback: Boolean): ListenableFuture<MediaSession.MediaItemsWithStartPosition> =
            app.scope.future {
                val last = left.read()
                MediaSession.MediaItemsWithStartPosition(last.tracks.map(Track::item), last.index.coerceIn(0, maxOf(last.tracks.size - 1, 0)), last.positionMs)
            }
    }

    /** The last lists that were asked for, to play what follows the chosen song too. */
    private val shown = ArrayDeque<List<MediaItem>>()
    /** The address of an item is lost on its way here. */
    private fun whole(item: MediaItem): MediaItem? = item.track?.item() ?: shown.firstNotNullOfOrNull { l -> l.find { it.mediaId == item.mediaId } }

    private suspend fun find(text: String) = app.api.get<SearchResults>("/search", "q" to text).tracks

    private suspend fun children(id: String): List<MediaItem> {
        fun songs(list: List<Track>) = list.map(Track::item).also {
            shown.addFirst(it)
            while (shown.size > 6) shown.removeLast()
        }
        fun albums(list: List<Album>) = list.map { folder("album/${it.id}", it.title, it.artist, it.cover) }
        val rest = id.substringAfter('/', "")
        return when (id.substringBefore('/')) {
            "root" -> listOf(folder("listen", "Listen now"), folder("playlists", "Playlists"), folder("albums", "Albums"), folder("radio", "Radio"), folder("downloads", "Downloads"))
            "listen" -> fetchOrKept<List<Mix>>("/music/mixes").map { folder("mix/${it.id}", it.name, null, it.cover) } + albums(fetchOrKept<MusicHistory>("/music/history").albums)
            "playlists" -> fetchOrKept<List<Playlist>>("/music/playlists").map { folder("playlist/${it.id}", it.name, null, it.cover) }
            "albums" -> albums(app.api.get<Page<Album>>("/music/albums", "sort" to "added", "limit" to 300).items)
            "radio" -> songs(fetchOrKept<List<Radio>>("/music/radios").map(Radio::track))
            "downloads" -> songs(app.downloads.all.value.filter { it.kind == Kind.Song && it.done }.mapNotNull { it.track })
            "mix" -> songs(fetchOrKept<MixDetail>("/music/mixes/$rest").tracks)
            "playlist" -> songs(fetchOrKept<PlaylistDetail>("/music/playlists/$rest").tracks)
            "album" -> songs(fetchOrKept<AlbumDetail>("/music/albums/$rest").tracks)
            else -> emptyList()
        }
    }
    private fun folder(id: String, title: String, detail: String? = null, cover: String? = null): MediaItem = MediaItem.Builder().setMediaId(id).setMediaMetadata(
        MediaMetadata.Builder().setTitle(title).setSubtitle(detail).setIsBrowsable(true).setIsPlayable(false)
            .setMediaType(MediaMetadata.MEDIA_TYPE_FOLDER_MIXED).setArtworkUri(cover?.let(ArtworkProvider::uri)).build(),
    ).build()

    companion object {
        /** Goes on with what was left when the player was closed. */
        val LAST = SessionCommand("media.streaming.app.LAST", Bundle.EMPTY)
        private val HEART = SessionCommand("media.streaming.app.HEART", Bundle.EMPTY)
    }
}
