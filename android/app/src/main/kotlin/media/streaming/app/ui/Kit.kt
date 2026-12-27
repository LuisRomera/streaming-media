package media.streaming.app.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import kotlin.math.absoluteValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import media.streaming.app.app
import media.streaming.app.core.Loaded
import media.streaming.app.core.readable

/** Moves between screens. */
class Navigator(val go: (String) -> Unit, val back: () -> Unit, val openPlayer: () -> Unit)
val LocalNavigator = compositionLocalOf<Navigator> { error("No navigator") }

val messages = MutableSharedFlow<String>(extraBufferCapacity = 5, onBufferOverflow = BufferOverflow.DROP_OLDEST)
/** A short message at the bottom of any screen. */
fun say(text: String) { messages.tryEmit(text) }

/** Runs something started by a button, even if its screen closes, and says it if it goes wrong. */
fun act(done: String? = null, work: suspend () -> Unit) {
    app.scope.launch {
        try {
            work()
            app.changed()
            done?.let(::say)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            say(e.readable())
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Page(title: String, back: Boolean = true, actions: @Composable RowScope.() -> Unit = {}, content: @Composable (PaddingValues) -> Unit) {
    val nav = LocalNavigator.current
    val scroll = TopAppBarDefaults.pinnedScrollBehavior()
    Scaffold(
        modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
        topBar = {
            TopAppBar(
                title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { if (back) IconButton(onClick = nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") } },
                actions = actions, scrollBehavior = scroll,
            )
        },
        content = content,
    )
}

/** Waits, says what went wrong, or shows it. Pulling down asks again. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun <T : Any> Ready(state: Loaded<T>, modifier: Modifier = Modifier, content: @Composable (T) -> Unit) {
    var pulled by remember { mutableStateOf(false) }
    LaunchedEffect(state.busy) { if (!state.busy) pulled = false }
    val data = state.data
    when {
        data != null -> PullToRefreshBox(pulled && state.busy, { pulled = true; state.reload() }, modifier.fillMaxSize()) { content(data) }
        state.error != null -> Failure(state.error!!, modifier, state::reload)
        else -> Box(modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
    }
}
@Composable
fun Failure(text: String, modifier: Modifier = Modifier, retry: () -> Unit) = Empty(text, modifier) { Button(retry) { Text("Try again") } }

@Composable
fun Empty(text: String, modifier: Modifier = Modifier, more: @Composable () -> Unit = {}) {
    Column(modifier.fillMaxSize().padding(32.dp), Arrangement.spacedBy(16.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        more()
    }
}

/** A picture of the server, or a sign with the name when there is none. */
@Composable
fun Art(url: String?, name: String, modifier: Modifier = Modifier, shape: Shape = RoundedCornerShape(10.dp), icon: ImageVector? = null) {
    var failed by remember(url) { mutableStateOf(url == null) }
    Box(modifier.clip(shape).background(MaterialTheme.colorScheme.surfaceContainerHigh), Alignment.Center) {
        if (failed) {
            val hue = (name.hashCode().absoluteValue % 360).toFloat()
            Box(Modifier.fillMaxSize().background(Brush.linearGradient(listOf(Color.hsl(hue, 0.35f, 0.34f), Color.hsl((hue + 40) % 360, 0.4f, 0.18f)))), Alignment.Center) {
                if (icon != null) Icon(icon, null, tint = Color.White.copy(0.8f))
                else Text(name.trim().take(1).uppercase(), color = Color.White.copy(0.85f), style = MaterialTheme.typography.titleLarge)
            }
        } else AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, onError = { failed = true })
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Tile(
    title: String, detail: String?, image: String?, modifier: Modifier = Modifier, ratio: Float = 1f, circle: Boolean = false, progress: Float? = null,
    onLong: (() -> Unit)? = null, badge: @Composable BoxScope.() -> Unit = {}, onClick: () -> Unit,
) {
    val shape = if (circle) CircleShape else RoundedCornerShape(12.dp)
    Column(modifier.clip(RoundedCornerShape(12.dp)).combinedClickable(onLongClick = onLong, onClick = onClick)) {
        Box(Modifier.fillMaxWidth().aspectRatio(ratio)) {
            Art(image, title, Modifier.fillMaxSize(), shape)
            badge()
            if (progress != null) LinearProgressIndicator({ progress }, Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(8.dp).height(4.dp), trackColor = Color.Black.copy(0.5f))
        }
        Column(Modifier.padding(horizontal = 2.dp, vertical = 6.dp), horizontalAlignment = if (circle) Alignment.CenterHorizontally else Alignment.Start) {
            Text(title, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!detail.isNullOrEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
fun Heading(text: String, modifier: Modifier = Modifier, more: (() -> Unit)? = null) {
    Row(modifier.fillMaxWidth().then(if (more != null) Modifier.clip(RoundedCornerShape(8.dp)).combinedClickable(onClick = more) else Modifier).padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = MaterialTheme.typography.titleLarge)
        if (more != null) Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A row that slides. Nothing at all if it is empty. */
@Composable
fun <T> Shelf(title: String, list: List<T>, width: Dp, key: (T) -> Any, more: (() -> Unit)? = null, item: @Composable (T, Modifier) -> Unit) {
    if (list.isEmpty()) return
    Column(Modifier.padding(top = 12.dp)) {
        Heading(title, more = more)
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(list, key = key) { item(it, Modifier.width(width)) }
        }
    }
}

class Choice(val label: String, val icon: ImageVector? = null, val danger: Boolean = false, val run: () -> Unit)

@Composable
fun MoreMenu(choices: List<Choice>, icon: ImageVector = Icons.Rounded.MoreVert, label: String = "More") {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }) { Icon(icon, label) }
        Choices(open, choices) { open = false }
    }
}
@Composable
fun Choices(open: Boolean, choices: List<Choice>, close: () -> Unit) {
    DropdownMenu(open, close) {
        for (c in choices) {
            val color = if (c.danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
            DropdownMenuItem({ Text(c.label, color = color) }, { close(); c.run() }, leadingIcon = c.icon?.let { { Icon(it, null, tint = color) } })
        }
    }
}

@Composable
fun Confirm(title: String, text: String, action: String, close: () -> Unit, run: () -> Unit) = AlertDialog(
    onDismissRequest = close, title = { Text(title) }, text = { Text(text) },
    confirmButton = { TextButton({ close(); run() }) { Text(action, color = MaterialTheme.colorScheme.error) } },
    dismissButton = { TextButton(close) { Text("Cancel") } },
)
@Composable
fun AskText(title: String, label: String, action: String, first: String = "", close: () -> Unit, run: (String) -> Unit) {
    var text by remember { mutableStateOf(first) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    AlertDialog(
        onDismissRequest = close, title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().focusRequester(focus), label = { Text(label) }, singleLine = true) },
        confirmButton = { TextButton({ close(); run(text.trim()) }, enabled = text.isNotBlank()) { Text(action) } },
        dismissButton = { TextButton(close) { Text("Cancel") } },
    )
}
@Composable
fun Gap(size: Dp) = Spacer(Modifier.size(size))

fun Modifier.pressed(run: () -> Unit) = clip(RoundedCornerShape(8.dp)).clickable(onClick = run)
