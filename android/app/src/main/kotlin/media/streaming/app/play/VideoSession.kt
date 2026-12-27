package media.streaming.app.play

import android.content.Context
import android.net.Uri
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.encodeToJsonElement
import media.streaming.app.app
import media.streaming.app.core.ApiException
import media.streaming.app.core.AutoSubtitle
import media.streaming.app.core.Cue
import media.streaming.app.core.HlsRequest
import media.streaming.app.core.HlsSession
import media.streaming.app.core.Playback
import media.streaming.app.core.SubtitleTrack
import media.streaming.app.core.Vtt
import media.streaming.app.core.episodeCode
import media.streaming.app.core.json
import media.streaming.app.core.language
import media.streaming.app.core.readable
import media.streaming.app.ui.say

/** The original file; the server only repackaging it, or changing the audio; or everything converted. */
enum class Way { Direct, Hls, Transcode }

/** A video being played, with everything its screen needs. */
@OptIn(UnstableApi::class)
class VideoSession(private val context: Context, val info: Playback, start: Long, private val scope: CoroutineScope) {
    private val saved = context.getSharedPreferences("player", Context.MODE_PRIVATE)
    private val local = app.downloads.local(info.id) != null

    val player: ExoPlayer = ExoPlayer.Builder(context, DefaultRenderersFactory(context).setEnableDecoderFallback(true))
        .setMediaSourceFactory(DefaultMediaSourceFactory(sources(app)))
        .setAudioAttributes(AudioAttributes.Builder().setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).setUsage(C.USAGE_MEDIA).build(), true)
        .setHandleAudioBecomingNoisy(true)
        .setSeekBackIncrementMs(10_000).setSeekForwardIncrementMs(10_000)
        .build()

    var way by mutableStateOf(Way.Direct); private set
    var audio: Int? by mutableStateOf((info.audio.find { it.language != null && it.language == saved.getString("audio", null) } ?: info.audio.find { it.default } ?: info.audio.firstOrNull())?.index); private set
    var height: Int? by mutableStateOf(null); private set
    var subtitles by mutableStateOf(info.subtitles); private set
    var subtitle: SubtitleTrack? by mutableStateOf(null); private set
    var cues: List<Cue> by mutableStateOf(emptyList()); private set
    var speed by mutableFloatStateOf(1f); private set

    var playing by mutableStateOf(false); private set
    var waiting by mutableStateOf(true); private set
    var failure: String? by mutableStateOf(null); private set
    var ended by mutableStateOf(false); private set
    /** Width divided by height, as it is seen before turning it. */
    var ratio by mutableFloatStateOf(16f / 9); private set
    var turned by mutableIntStateOf(0); private set
    /** Position in the file: conversions start anywhere. */
    var position by mutableLongStateOf(start); private set
    val duration get() = info.durationMs.takeIf { it > 0 } ?: player.duration.takeIf { it > 0 } ?: 0

    private var base = 0L
    private var furthest = 0L
    private var hls: HlsSession? = null
    private var turn = 0
    private var retries = 0
    private var pinging: Job? = null
    private var reading: Job? = null
    private var lastReport = 0L

    init {
        player.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                playing = player.playWhenReady && !ended
                if (!isPlaying) report()
            }
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) { playing = playWhenReady && !ended }
            override fun onPlaybackStateChanged(state: Int) {
                waiting = state == Player.STATE_BUFFERING
                if (state == Player.STATE_READY) retries = 0
                if (state == Player.STATE_ENDED) {
                    position = duration
                    ended = true
                    playing = false
                    report()
                }
            }
            override fun onVideoSizeChanged(size: VideoSize) {
                if (size.width > 0 && size.height > 0) ratio = size.width * size.pixelWidthHeightRatio / size.height
            }
            override fun onTracksChanged(tracks: Tracks) = checkTracks(tracks)
            override fun onPlayerError(error: PlaybackException) = failed(error)
        })
        val wanted = saved.getString("subtitle", null)
        subtitle = if (wanted != null && wanted != "off") subtitles.find { same(it.language ?: it.title, wanted) && !it.burn } else null
        // Only the default audio can be told apart before opening the file; the rest is chosen among its tracks.
        open(start)
        readSubtitle()
        if (info.subtitleSearch?.auto == true && !local) scope.launch {
            val track = runCatching { app.api.send<AutoSubtitle>("POST", "/files/${info.id}/subtitles/auto", seconds = 90).track }.getOrNull() ?: return@launch
            subtitles = subtitles.filter { it.track != track.track } + track
            if (subtitle == null && same(track.language, wanted)) select(track, remember = false)
            else say("Subtitles in ${language(track.language) ?: "your language"} are now available")
        }
    }
    private fun same(a: String?, b: String?) = a != null && b != null && (a.equals(b, true) || language(a).equals(language(b), true))

    // Loading -------------------------------------------------------------------

    private fun open(at: Long, play: Boolean = true) {
        val mine = ++turn
        closeHls()
        position = at
        furthest = 0
        failure = null
        ended = false
        waiting = true
        val metadata = MediaMetadata.Builder().setTitle(info.title?.title ?: info.name)
            .setSubtitle(info.title?.let { t -> if (t.season != null && t.number != null) episodeCode(t.season, t.number) else null })
            .setArtworkUri(info.title?.poster?.let(ArtworkProvider::uri)).build()
        player.playWhenReady = play
        if (way == Way.Direct) {
            base = 0
            player.setMediaItem(MediaItem.Builder().setUri(libraryUri(info.id)).setMediaMetadata(metadata).build(), at)
            player.prepare()
            return
        }
        player.stop()
        scope.launch {
            try {
                val request = HlsRequest(at / 1000.0, audio, height, subtitle?.takeIf { it.burn }?.stream, forceTranscode = way == Way.Transcode, player = PLAYER, order = ++orders)
                val s = app.api.send<HlsSession>("POST", "/files/${info.id}/hls", json.encodeToJsonElement(request), seconds = 60)
                if (mine != turn) return@launch end(s)
                hls = s
                base = (s.start * 1000).toLong()
                player.setMediaItem(MediaItem.Builder().setUri(app.api.absolute(s.url)).setMimeType("application/x-mpegURL").setMediaMetadata(metadata).build(), maxOf(at - base, 0))
                player.prepare()
                pinging = scope.launch {
                    while (isActive) {
                        delay(25_000)
                        runCatching { app.api.tell("POST", "/hls/${s.id}") }
                    }
                }
            } catch (e: ApiException) {
                if (mine == turn) {
                    waiting = false
                    failure = e.readable()
                }
            }
        }
    }
    private fun closeHls() {
        pinging?.cancel()
        hls?.let(::end)
        hls = null
    }
    private fun end(s: HlsSession) { app.scope.launch { runCatching { app.api.tell("DELETE", "/hls/${s.id}") } } }

    /** The file opened, but this device may not know how to show or hear part of it. */
    private fun checkTracks(tracks: Tracks) {
        if (way != Way.Direct || tracks.isEmpty) return
        val videos = tracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
        val sounds = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        if (videos.isNotEmpty() && videos.none { it.isSupported }) return change(Way.Hls)
        // Not all the tracks may appear in the file: then their numbers wouldn't match.
        val place = info.audio.indexOfFirst { it.index == audio }
        if (place < 0) return
        if (sounds.size != info.audio.size) {
            if (sounds.isEmpty() || info.audio.size > 1) change(Way.Hls)
            return
        }
        val group = sounds[place]
        if (!group.isTrackSupported(0)) return change(Way.Hls)
        if (!group.isSelected) player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, 0)).build()
    }
    private fun change(to: Way) {
        if (local && app.session.server.value?.token == null) {
            failure = "This device can't play this video without the server"
            return
        }
        way = to
        open(position, player.playWhenReady)
    }

    private fun failed(error: PlaybackException) {
        val network = error.errorCode in 2000..2999 && error.errorCode != PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS
        when {
            network && retries < 4 -> {
                retries++
                val mine = turn
                waiting = true
                scope.launch {
                    delay(1500L * retries)
                    app.api.reconnect()
                    if (mine == turn) if (way == Way.Direct) player.prepare() else open(position, player.playWhenReady)
                }
            }
            // The conversion ended because it was paused for long.
            error.errorCode == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS && way != Way.Direct && retries < 2 -> {
                retries++
                open(position, player.playWhenReady)
            }
            network || error.errorCode == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> {
                waiting = false
                failure = if (network) "The connection with the server was lost" else "The server can't give this video"
            }
            way == Way.Direct -> change(Way.Hls)
            way == Way.Hls -> change(Way.Transcode)
            else -> {
                waiting = false
                failure = "This video can't be played"
            }
        }
    }
    fun retry() {
        retries = 0
        open(position)
    }

    // Controls ------------------------------------------------------------------

    fun toggle() {
        if (ended) return seek(0)
        if (player.playWhenReady) player.pause() else player.play()
    }
    fun seek(to: Long) {
        val at = to.coerceIn(0, maxOf(duration - 1000, 0))
        position = at
        ended = false
        val here = at - base
        if (way == Way.Direct) {
            player.setSeekParameters(if (duration > 0) SeekParameters.CLOSEST_SYNC else SeekParameters.DEFAULT)
            player.seekTo(at)
            player.play()
        // The server keeps about two minutes behind the furthest point.
        } else if (hls != null && here >= 0 && here < maxOf(player.duration, 0) && here > furthest - 90_000) {
            player.seekTo(here)
            player.play()
        } else open(at)
    }
    fun jump(ms: Long) = seek(position + ms)
    fun skipIntro() { info.intro?.let { seek(it.endMs) } }
    val inIntro get() = info.intro?.let { position >= it.startMs && position < it.endMs - 1000 } == true

    fun setAudio(index: Int) {
        if (index == audio) return
        audio = index
        saved.edit { putString("audio", info.audio.find { it.index == index }?.language) }
        if (way == Way.Direct) checkTracks(player.currentTracks) else open(position)
    }
    fun setQuality(h: Int?) {
        if (h == height) return
        height = h
        way = if (h == null && subtitle?.burn != true) Way.Direct else Way.Hls
        open(position)
    }
    fun select(track: SubtitleTrack?, remember: Boolean = true) {
        val burned = subtitle?.burn == true
        subtitle = track
        if (remember) saved.edit { putString("subtitle", if (track == null) "off" else track.language ?: track.title) }
        readSubtitle()
        // Those that are images are drawn by the server.
        if (track?.burn == true || burned) {
            way = if (track?.burn == true || height != null) Way.Hls else Way.Direct
            open(position)
        }
    }
    private fun readSubtitle() {
        reading?.cancel()
        cues = emptyList()
        val track = subtitle?.takeIf { !it.burn } ?: return
        reading = scope.launch {
            try {
                // Extracting them from a large file takes the server some time.
                cues = Vtt.parse(app.api.text("GET", "/files/${info.id}/subtitles/${track.track}", seconds = 120))
            } catch (e: ApiException) {
                say("The subtitles couldn't be loaded")
            }
        }
    }
    fun setPace(x: Float) {
        speed = x
        player.setPlaybackSpeed(x)
    }
    fun turn(degrees: Int) { turned = degrees }

    /** Called by the screen several times a second. */
    fun tick() {
        if (ended || waiting || player.playbackState != Player.STATE_READY) return
        val here = player.currentPosition
        furthest = maxOf(furthest, here)
        position = base + here
        val now = System.currentTimeMillis()
        if (player.isPlaying && now - lastReport > 10_000) report()
    }
    fun report() {
        lastReport = System.currentTimeMillis()
        app.progress.report(info.id, position, duration)
    }
    fun close() {
        report()
        turn++
        closeHls()
        player.release()
    }

    private companion object {
        /** Lets the server replace this player's conversion when seeking starts another one. */
        val PLAYER = UUID.randomUUID().toString()
        var orders = 0L
    }
}
