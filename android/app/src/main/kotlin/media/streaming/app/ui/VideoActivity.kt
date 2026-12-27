package media.streaming.app.ui

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon as SystemIcon
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.TextureView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PictureInPictureAlt
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.session.MediaSession
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import media.streaming.app.app
import media.streaming.app.core.Playback
import media.streaming.app.core.Vtt
import media.streaming.app.core.clock
import media.streaming.app.core.episodeCode
import media.streaming.app.core.readable
import media.streaming.app.core.trackLabel
import media.streaming.app.play.VideoSession

/** Plays one video, and then the next episodes. It can go on in a small window. */
class VideoActivity : ComponentActivity() {
    private var session by mutableStateOf<VideoSession?>(null)
    private var media: MediaSession? = null
    private var error by mutableStateOf<String?>(null)
    private var small by mutableStateOf(false)
    private var file = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.getInsetsController(window, window.decorView).run {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        ContextCompat.registerReceiver(this, toggles, IntentFilter(TOGGLE), ContextCompat.RECEIVER_NOT_EXPORTED)
        setContent {
            Theme(isDark = true) {
                Box(Modifier.fillMaxSize().background(Color.Black)) {
                    val s = session
                    when {
                        s != null -> Player(s, small, ::finish, { open(it, null) }, ::shrink.takeIf { canShrink() })
                        error != null -> CompositionLocalProvider(LocalContentColor provides Color.White) { Failure(error!!) { open(file, null) } }
                        else -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                    }
                    if (s == null) IconButton(::finish, Modifier.safeDrawingPadding()) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back", tint = Color.White) }
                }
            }
        }
        val at = savedInstanceState?.getLong(START, -1) ?: intent.getLongExtra(START, -1)
        open(savedInstanceState?.getLong(FILE) ?: intent.getLongExtra(FILE, 0), at.takeIf { it >= 0 })
    }
    /** Another video was chosen while this one was in the small window. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        open(intent.getLongExtra(FILE, 0), intent.getLongExtra(START, -1).takeIf { it >= 0 })
    }
    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putLong(FILE, file)
        outState.putLong(START, session?.position ?: -1)
    }

    private fun open(id: Long, start: Long?) {
        closeSession()
        file = id
        error = null
        app.music.pause()
        lifecycleScope.launch {
            try {
                val kept = app.downloads.all.value.find { it.id == id && it.done }?.playback
                val info = try {
                    app.api.get<Playback>("/files/$id/playback")
                } catch (e: media.streaming.app.core.ApiException) {
                    // Downloaded: the server isn't needed.
                    kept ?: throw e
                }
                if (id != file) return@launch
                val left = app.progress.pending(id) ?: info.positionMs
                val s = VideoSession(this@VideoActivity, info, start ?: if (info.watched) 0 else left, lifecycleScope)
                s.turn(info.rotation)
                session = s
                media = MediaSession.Builder(this@VideoActivity, s.player).setId("video").build()
                updateSmall()
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                error = e.readable()
            }
        }
    }
    private fun closeSession() {
        media?.release()
        media = null
        session?.close()
        session = null
    }

    override fun onStop() {
        super.onStop()
        session?.report()
        session?.player?.pause()
        // Its small window was closed.
        if (small) finish()
    }
    override fun onDestroy() {
        unregisterReceiver(toggles)
        closeSession()
        if (isFinishing) app.changed()
        super.onDestroy()
    }

    // Small window --------------------------------------------------------------

    private val toggles = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { session?.toggle(); updateSmall() }
    }
    private fun canShrink() = packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    private fun params(): PictureInPictureParams {
        val s = session
        val playing = s?.player?.playWhenReady == true
        val action = RemoteAction(
            SystemIcon.createWithResource(this, if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play), if (playing) "Pause" else "Play", if (playing) "Pause" else "Play",
            PendingIntent.getBroadcast(this, 0, Intent(TOGGLE).setPackage(packageName), PendingIntent.FLAG_IMMUTABLE),
        )
        // Android doesn't admit longer ones.
        val ratio = (if (s != null && s.turned % 180 != 0) 1 / s.ratio else s?.ratio ?: 1.77f).coerceIn(0.42f, 2.39f)
        return PictureInPictureParams.Builder().setAspectRatio(Rational((ratio * 1000).toInt(), 1000)).setActions(listOf(action))
            .apply { if (Build.VERSION.SDK_INT >= 31) setAutoEnterEnabled(playing) }.build()
    }
    fun updateSmall() { if (canShrink()) runCatching { setPictureInPictureParams(params()) } }
    private fun shrink() { runCatching { enterPictureInPictureMode(params()) } }
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT < 31 && canShrink() && session?.player?.isPlaying == true) shrink()
    }
    override fun onPictureInPictureModeChanged(isIn: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isIn, newConfig)
        small = isIn
    }

    companion object {
        private const val FILE = "file"
        private const val START = "start"
        private const val TOGGLE = "media.streaming.app.TOGGLE"
        /** Without `start` it goes on from where it was left. */
        fun play(context: Context, file: Long, start: Long? = null) =
            context.startActivity(Intent(context, VideoActivity::class.java).putExtra(FILE, file).putExtra(START, start ?: -1))
    }
}

@Composable
private fun Player(s: VideoSession, small: Boolean, close: () -> Unit, open: (Long) -> Unit, shrink: (() -> Unit)?) {
    val activity = androidx.activity.compose.LocalActivity.current as VideoActivity
    var shown by remember(s) { mutableStateOf(true) }
    var touched by remember { mutableIntStateOf(0) }
    var dragging by remember(s) { mutableStateOf<Long?>(null) }
    var options by remember { mutableStateOf(false) }
    var skipped by remember { mutableLongStateOf(0) }
    val snack = remember { SnackbarHostState() }
    LaunchedEffect(Unit) { messages.collect { snack.showSnackbar(it) } }
    LaunchedEffect(s) {
        while (true) {
            s.tick()
            delay(200)
        }
    }
    LaunchedEffect(shown, touched, s.playing, dragging) {
        if (shown && s.playing && dragging == null) {
            delay(3500)
            shown = false
        }
    }
    LaunchedEffect(s.playing, s.ratio) { activity.updateSmall() }
    LaunchedEffect(skipped) {
        delay(600)
        skipped = 0
    }

    Box(Modifier.fillMaxSize()) {
        Picture(s)
        Caption(s, raised = shown && !small)
        if (small) return@Box
        Box(Modifier.fillMaxSize().pointerInput(s) {
            detectTapGestures(
                onTap = { shown = !shown },
                onDoubleTap = {
                    val third = size.width / 3
                    if (it.x < third) { s.jump(-10_000); skipped = -10 } else if (it.x > third * 2) { s.jump(10_000); skipped = 10 } else s.toggle()
                },
            )
        })
        if (skipped != 0L) Text(
            if (skipped > 0) "+10 s" else "−10 s", color = Color.White, style = MaterialTheme.typography.titleLarge,
            modifier = Modifier.align(if (skipped > 0) Alignment.CenterEnd else Alignment.CenterStart).padding(60.dp),
        )
        if (s.waiting && s.failure == null) CircularProgressIndicator(Modifier.align(Alignment.Center).size(64.dp), color = Color.White)

        AnimatedVisibility(shown || s.ended || s.failure != null, enter = fadeIn(), exit = fadeOut()) {
            CompositionLocalProvider(LocalContentColor provides Color.White) {
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to Color.Black.copy(0.7f), 0.3f to Color.Transparent, 0.6f to Color.Transparent, 1f to Color.Black.copy(0.8f))).safeDrawingPadding()) {
                    Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        IconButton(close) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") }
                        Column(Modifier.weight(1f)) {
                            val t = s.info.title
                            Text(t?.title ?: s.info.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (t?.season != null && t.number != null) Text(listOfNotNull(episodeCode(t.season, t.number), t.episode).joinToString(" · "), style = MaterialTheme.typography.bodySmall, maxLines = 1)
                        }
                        IconButton({
                            activity.requestedOrientation = if (activity.resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE else ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                        }) { Icon(Icons.Rounded.ScreenRotation, "Turn the screen") }
                        if (shrink != null) IconButton(shrink) { Icon(Icons.Rounded.PictureInPictureAlt, "Small window") }
                        IconButton({ options = true }) { Icon(Icons.Rounded.Tune, "Audio, subtitles and quality") }
                    }
                    if (s.failure == null && !s.ended && !s.waiting) Row(Modifier.align(Alignment.Center), Arrangement.spacedBy(28.dp), Alignment.CenterVertically) {
                        IconButton({ s.jump(-10_000); touched++ }, Modifier.size(56.dp)) { Icon(Icons.Rounded.Replay10, "Back 10 seconds", Modifier.size(38.dp)) }
                        IconButton({ s.toggle(); touched++ }, Modifier.size(76.dp)) { Icon(if (s.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (s.playing) "Pause" else "Play", Modifier.size(60.dp)) }
                        IconButton({ s.jump(10_000); touched++ }, Modifier.size(56.dp)) { Icon(Icons.Rounded.Forward10, "Forward 10 seconds", Modifier.size(38.dp)) }
                    }
                    s.failure?.let {
                        Column(Modifier.align(Alignment.Center).padding(32.dp), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
                            Text(it, textAlign = TextAlign.Center)
                            Button(s::retry) { Text("Try again") }
                        }
                    }
                    if (s.ended) Ended(s, close, open, Modifier.align(Alignment.Center))
                    Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
                        val at = dragging ?: s.position
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(clock(at), style = MaterialTheme.typography.labelMedium)
                            Slider(
                                value = if (s.duration > 0) (at.toFloat() / s.duration).coerceIn(0f, 1f) else 0f, modifier = Modifier.weight(1f).padding(horizontal = 12.dp),
                                onValueChange = { dragging = (it * s.duration).toLong() },
                                onValueChangeFinished = { dragging?.let(s::seek); dragging = null; touched++ },
                            )
                            Text(clock(s.duration), style = MaterialTheme.typography.labelMedium)
                            s.info.next?.let { next -> IconButton({ open(next) }) { Icon(Icons.Rounded.SkipNext, "Next episode") } }
                        }
                    }
                }
            }
        }
        if (s.inIntro && !s.ended) Button(s::skipIntro, Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(end = 24.dp, bottom = 72.dp)) { Text("Skip intro") }
        SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).safeDrawingPadding())
    }
    if (options) Options(s) { options = false; touched++ }
}

/** The video, turned as it was saved. */
@Composable
private fun Picture(s: VideoSession) = BoxWithConstraints(Modifier.fillMaxSize(), Alignment.Center) {
    val sideways = s.turned % 180 != 0
    val seen = if (sideways) 1 / s.ratio else s.ratio
    val width = min(maxWidth, maxHeight * seen)
    val height = width / seen
    // A TextureView, because the others can't be turned.
    AndroidView(
        { TextureView(it) }, Modifier.requiredSize(if (sideways) height else width, if (sideways) width else height).rotate(s.turned.toFloat()),
        update = { s.player.setVideoTextureView(it) },
    )
}

@Composable
private fun Caption(s: VideoSession, raised: Boolean) {
    val text = Vtt.at(s.cues, s.position) ?: return
    BoxWithConstraints(Modifier.fillMaxSize().navigationBarsPadding(), Alignment.BottomCenter) {
        val size = (maxWidth.value * 0.026f).coerceIn(9f, 30f)
        Text(
            text, Modifier.padding(horizontal = 24.dp).padding(bottom = if (raised) 64.dp else 16.dp), textAlign = TextAlign.Center,
            style = TextStyle(Color.White, size.sp, FontWeight.SemiBold, lineHeight = (size * 1.3f).sp, shadow = Shadow(Color.Black, blurRadius = 8f)),
        )
    }
}

@Composable
private fun Ended(s: VideoSession, close: () -> Unit, open: (Long) -> Unit, modifier: Modifier) {
    val next = s.info.next
    var left by remember(s) { mutableIntStateOf(10) }
    LaunchedEffect(s) {
        if (next == null) return@LaunchedEffect
        while (left > 0) {
            delay(1000)
            left--
        }
        open(next)
    }
    Column(modifier, Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
        if (next != null) Text("Next episode in $left", style = MaterialTheme.typography.titleLarge)
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (next != null) Button({ open(next) }) { Text("Play now") }
            OutlinedButton({ s.seek(0) }) { Text("Watch again", color = Color.White) }
            OutlinedButton(close) { Text("Close", color = Color.White) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Options(s: VideoSession, close: () -> Unit) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(bottom = 16.dp)) {
            if (s.info.audio.size > 1) {
                Heading("Audio")
                s.info.audio.forEachIndexed { i, a -> Pick(trackLabel(a, i), a.index == s.audio) { s.setAudio(a.index); close() } }
            }
            Heading("Subtitles")
            Pick("Off", s.subtitle == null) { s.select(null); close() }
            s.subtitles.forEachIndexed { i, t -> Pick(trackLabel(t, i), t.track == s.subtitle?.track) { s.select(t); close() } }
            Heading("Quality")
            Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                FilterChip(s.height == null, { s.setQuality(null); close() }, { Text("Original") })
                for (h in listOf(2160, 1080, 720, 480)) if (h < (s.info.video?.height ?: 0)) FilterChip(s.height == h, { s.setQuality(h); close() }, { Text("${h}p") })
            }
            Heading("Speed")
            Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                for (x in listOf(0.75f, 1f, 1.25f, 1.5f, 2f)) FilterChip(s.speed == x, { s.setPace(x) }, { Text("$x×".replace(".0×", "×")) })
            }
            Heading("Turn")
            Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                for (r in listOf(0, 90, 180, 270)) FilterChip(s.turned == r, {
                    s.turn(r)
                    // The server keeps it, so that it is seen the same everywhere.
                    act { app.api.tell("PUT", "/files/${s.info.id}/rotation", media.streaming.app.core.body("rotation" to r), seconds = 60) }
                }, { Text("$r°") })
            }
        }
    }
}
@Composable
private fun Pick(text: String, on: Boolean, choose: () -> Unit) = ListItem(
    { Text(text) }, Modifier.fillMaxWidth().pressed(choose), trailingContent = { if (on) Icon(Icons.Rounded.Check, "Chosen", tint = MaterialTheme.colorScheme.primary) },
    colors = ListItemDefaults.colors(containerColor = Color.Transparent),
)
