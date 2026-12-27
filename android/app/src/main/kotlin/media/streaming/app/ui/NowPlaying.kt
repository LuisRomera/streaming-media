package media.streaming.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import media.streaming.app.app
import media.streaming.app.core.*
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.ui.draw.blur
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.media3.common.Player
import coil3.compose.AsyncImage
import kotlinx.coroutines.delay

@Composable
fun MiniPlayer(open: () -> Unit) {
    val music = app.music
    val t = music.track ?: return
    Surface(color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(Modifier.fillMaxWidth().clickable(onClickLabel = "Open the player", onClick = open).padding(horizontal = 10.dp, vertical = 6.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            Art(app.api.artwork(t.cover), t.album, Modifier.size(44.dp), RoundedCornerShape(8.dp), Icons.Rounded.MusicNote)
            Column(Modifier.weight(1f)) {
                Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                Text(music.onAir ?: t.artist, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Heart(t)
            PlayButton(28)
            IconButton({ music.forward() }) { Icon(Icons.Rounded.SkipNext, "Next") }
        }
    }
}
@Composable
private fun PlayButton(size: Int) = IconButton({ app.music.toggle() }, Modifier.size((size * 1.6).dp)) {
    if (app.music.loading) CircularProgressIndicator(Modifier.size(size.dp), strokeWidth = 3.dp, color = LocalContentColor.current)
    else Icon(if (app.music.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (app.music.playing) "Pause" else "Play", Modifier.size(size.dp))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NowPlaying(close: () -> Unit) {
    val music = app.music
    val t = music.track ?: return
    val nav = LocalNavigator.current
    var queue by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    var sleeping by remember { mutableStateOf(false) }
    var pulled by remember { mutableFloatStateOf(0f) }
    val cover = app.api.artwork(t.cover)
    DarkBars()
    Theme(isDark = true) {
        Surface(Modifier.fillMaxSize().pointerInput(Unit) {
            detectVerticalDragGestures(onDragStart = { pulled = 0f }, onDragEnd = { if (pulled > 160) close() }) { _, y -> pulled += y }
        }) {
            if (cover != null) AsyncImage(cover, null, Modifier.fillMaxSize().blur(60.dp), contentScale = ContentScale.Crop, alpha = 0.45f)
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color.Black.copy(0.2f), Color.Black.copy(0.75f)))))
            CompositionLocalProvider(LocalContentColor provides Color.White) {
                Column(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 24.dp)) {
                    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                        IconButton(close) { Icon(Icons.Rounded.KeyboardArrowDown, "Close", Modifier.size(32.dp)) }
                        Text(if (t.stream != null) "Radio" else t.album, Modifier.weight(1f), textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelLarge)
                        if (t.stream == null) MoreMenu(songChoices(listOf(t), Navigator({ close(); nav.go(it) }, nav.back, nav.openPlayer)) { adding = true }.drop(2)) else Gap(48.dp)
                    }
                    BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
                        // Lying down, or in a tablet, the cover goes to the left.
                        if (maxWidth > maxHeight) Row(Modifier.fillMaxSize(), Arrangement.spacedBy(32.dp), Alignment.CenterVertically) {
                            Box(Modifier.weight(1f), Alignment.Center) { Art(cover, t.album, Modifier.aspectRatio(1f, true), RoundedCornerShape(20.dp), Icons.Rounded.MusicNote) }
                            Column(Modifier.weight(1f)) { Panel(t, { queue = true }, { sleeping = true }) }
                        } else Column(Modifier.fillMaxSize(), Arrangement.Center) {
                            Box(Modifier.weight(1f, false).fillMaxWidth(), Alignment.Center) { Art(cover, t.album, Modifier.widthIn(max = 420.dp).aspectRatio(1f), RoundedCornerShape(20.dp), Icons.Rounded.MusicNote) }
                            Gap(24.dp)
                            Panel(t, { queue = true }, { sleeping = true })
                        }
                    }
                }
            }
        }
        if (queue) Queue { queue = false }
        if (adding) AddToPlaylist(listOf(t.id)) { adding = false }
        if (sleeping) AlertDialog({ sleeping = false }, { TextButton({ sleeping = false }) { Text("Cancel") } }, title = { Text("Stop the music in") }, text = {
            Column {
                for (m in listOf(15, 30, 45, 60, 90)) Text("$m minutes", Modifier.fillMaxWidth().pressed { music.sleep(m); sleeping = false; say("The music will stop in $m minutes") }.padding(12.dp))
                if (music.sleepAt != null) Text("Don't stop", Modifier.fillMaxWidth().pressed { music.sleep(null); sleeping = false }.padding(12.dp), color = MaterialTheme.colorScheme.primary)
            }
        })
    }
}

@Composable
private fun Panel(t: Track, queue: () -> Unit, sleep: () -> Unit) {
    val music = app.music
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(t.title, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(music.onAir ?: t.artist, color = Color.White.copy(0.75f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Heart(t)
    }
    if (t.stream == null) {
        var at by remember(t.id) { mutableLongStateOf(music.position()) }
        var dragging by remember { mutableStateOf<Float?>(null) }
        LaunchedEffect(t.id, music.playing) {
            while (true) {
                at = music.position()
                delay(500)
            }
        }
        val whole = music.duration()
        Slider(
            dragging ?: if (whole > 0) (at.toFloat() / whole).coerceIn(0f, 1f) else 0f, { dragging = it },
            onValueChangeFinished = { dragging?.let { at = (it * whole).toLong(); music.seek(at) }; dragging = null }, colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White, inactiveTrackColor = Color.White.copy(0.25f)),
        )
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            Text(clock(dragging?.let { (it * whole).toLong() } ?: at), style = MaterialTheme.typography.labelMedium)
            Text(clock(whole), style = MaterialTheme.typography.labelMedium)
        }
    } else Text("LIVE", Modifier.padding(vertical = 16.dp).clip(RoundedCornerShape(6.dp)).background(Color(0xFFE5484D)).padding(horizontal = 8.dp, vertical = 2.dp), style = MaterialTheme.typography.labelMedium)
    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        IconButton({ music.shuffle(!music.shuffle) }) { Icon(Icons.Rounded.Shuffle, "Shuffle", tint = if (music.shuffle) MaterialTheme.colorScheme.primary else Color.White) }
        IconButton({ music.back() }, Modifier.size(60.dp)) { Icon(Icons.Rounded.SkipPrevious, "Previous", Modifier.size(42.dp)) }
        PlayButton(56)
        IconButton({ music.forward() }, Modifier.size(60.dp)) { Icon(Icons.Rounded.SkipNext, "Next", Modifier.size(42.dp)) }
        IconButton({ music.cycleRepeat() }) { Icon(if (music.repeat == Player.REPEAT_MODE_ONE) Icons.Rounded.RepeatOne else Icons.Rounded.Repeat, "Repeat", tint = if (music.repeat != Player.REPEAT_MODE_OFF) MaterialTheme.colorScheme.primary else Color.White) }
    }
    Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), Arrangement.SpaceBetween) {
        IconButton(sleep) { Icon(Icons.Rounded.Bedtime, "Stop later", tint = if (music.sleepAt != null) MaterialTheme.colorScheme.primary else Color.White) }
        IconButton(queue) { Icon(Icons.AutoMirrored.Rounded.QueueMusic, "Queue") }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Queue(close: () -> Unit) {
    val music = app.music
    ModalBottomSheet(close) {
        Heading("Queue")
        val state = androidx.compose.foundation.lazy.rememberLazyListState(maxOf(music.index - 1, 0))
        LazyColumn(state = state) {
            itemsIndexed(music.queue) { i, t ->
                Row(Modifier.fillMaxWidth().clickable { music.jump(i) }.padding(start = 16.dp, top = 4.dp, bottom = 4.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Art(app.api.artwork(t.cover), t.album, Modifier.size(42.dp), RoundedCornerShape(8.dp), Icons.Rounded.MusicNote)
                    Column(Modifier.weight(1f)) {
                        Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis, color = if (i == music.index) MaterialTheme.colorScheme.primary else Color.Unspecified)
                        Text(t.artist, maxLines = 1, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    MoreMenu(buildList {
                        if (i > 0) add(Choice("Move up", Icons.Rounded.ArrowUpward) { music.move(i, i - 1) })
                        if (i < music.queue.lastIndex) add(Choice("Move down", Icons.Rounded.ArrowDownward) { music.move(i, i + 1) })
                        add(Choice("Remove", Icons.Rounded.Close) { music.remove(i) })
                    })
                }
            }
        }
    }
}
