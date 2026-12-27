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
import android.content.Intent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.IntSize
import androidx.core.content.FileProvider
import coil3.compose.AsyncImage
import java.io.File
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import media.streaming.app.offline.Download
import media.streaming.app.offline.Kind
import okhttp3.Request

@Composable
fun PhotoViewer(index: Int, filterText: String) {
    val filter = remember(filterText) { PhotoFilter.read(filterText) }
    val nav = LocalNavigator.current
    DarkBars()
    Theme(isDark = true) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            CompositionLocalProvider(LocalContentColor provides Color.White) {
                val only = filter.only
                if (only != null) Pictures(remember(only) { only.map { PhotoRef(it, false, 0) } }, index, known = false)
                else {
                    val refs = load<List<PhotoRef>>("/photos/ids", *filter.params.toList().toTypedArray())
                    Ready(refs) { Pictures(it, index, known = true) }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Pictures(all: List<PhotoRef>, first: Int, known: Boolean) {
    val nav = LocalNavigator.current
    val context = LocalContext.current
    if (all.isEmpty()) return LaunchedEffect(Unit) { nav.back() }
    val pager = rememberPagerState(first.coerceIn(0, all.lastIndex)) { all.size }
    var shown by rememberSaveable { mutableStateOf(true) }
    var zoomed by remember { mutableStateOf(false) }
    var details by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    val turned = remember { mutableStateMapOf<Long, Int>() }
    val now = all[pager.settledPage.coerceIn(0, all.lastIndex)]
    val detail = load<PhotoDetail>("/photos/${now.id}")
    LaunchedEffect(pager.settledPage) { zoomed = false }

    HorizontalPager(pager, Modifier.fillMaxSize(), userScrollEnabled = !zoomed, beyondViewportPageCount = 1, key = { all[it].id }) { page ->
        val ref = all[page]
        val video = if (known) ref.video else if (page == pager.settledPage) detail.data?.isVideo == true else false
        Zoomable(page == pager.settledPage, { zoomed = it }, { shown = !shown }) {
            val turn = turned[ref.id] ?: ref.rotation
            // The small one, which is probably already here, while the large one arrives.
            AsyncImage(app.api.thumb(ref.id, "sm", turn), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
            AsyncImage(app.api.thumb(ref.id, "lg", turn), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
        }
        if (video) IconButton({ VideoActivity.play(context, ref.id, 0) }, Modifier.wrapContentSize().size(84.dp)) { Icon(Icons.Rounded.PlayCircle, "Play", Modifier.size(76.dp), tint = Color.White.copy(0.92f)) }
    }
    AnimatedVisibility(shown, enter = fadeIn(), exit = fadeOut()) {
        Box(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Black.copy(0.6f), Color.Transparent))).statusBarsPadding().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") }
                Column(Modifier.weight(1f)) {
                    detail.data?.let { d -> Text(if (d.undated) d.name else moment(d.takenAt), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall) }
                }
                IconButton({ details = true }) { Icon(Icons.Rounded.Info, "Details") }
            }
            Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(0.7f)))).navigationBarsPadding().padding(8.dp), Arrangement.SpaceEvenly) {
                IconButton({ share(context, now.id, detail.data?.name ?: "photo.jpg") }) { Icon(Icons.Rounded.Share, "Share") }
                val favorite = detail.data?.favorite == true
                IconButton({ detail.data = detail.data?.copy(favorite = !favorite); act { app.api.tell("POST", "/photos/favorite", body("ids" to listOf(now.id), "favorite" to !favorite)) } }) { Icon(if (favorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, "Favorite", tint = if (favorite) Color(0xFFFF5C7A) else Color.White) }
                IconButton({
                    val to = ((turned[now.id] ?: now.rotation) + 90) % 360
                    // The server makes the thumbnails again before answering.
                    act { app.api.tell("PUT", "/files/${now.id}/rotation", body("rotation" to to), seconds = 60); turned[now.id] = to }
                }) { Icon(Icons.AutoMirrored.Rounded.RotateRight, "Turn") }
                IconButton({ adding = true }) { Icon(Icons.Rounded.AddPhotoAlternate, "Add to an album") }
                IconButton({ detail.data?.let { d -> app.downloads.add(listOf(Download(d.id, Kind.Photo, d.name, size = d.size))); say("It is being downloaded") } }) { Icon(Icons.Rounded.Download, "Download") }
                IconButton({ deleting = true }) { Icon(Icons.Rounded.Delete, "Delete") }
            }
        }
    }
    if (adding) AddToPhotoAlbum(listOf(now.id)) { adding = false }
    if (deleting) Confirm("Delete it?", "It goes to the trash of the server, where it can be recovered for some days.", "Delete", { deleting = false }) { act { remove(listOf(now.id)); if (!known) nav.back() } }
    if (details) ModalBottomSheet({ details = false }) {
        val d = detail.data
        if (d == null) CircularProgressIndicator(Modifier.padding(32.dp)) else Column(Modifier.navigationBarsPadding().padding(horizontal = 24.dp, vertical = 8.dp), Arrangement.spacedBy(12.dp)) {
            Text(d.title ?: d.name, style = MaterialTheme.typography.titleLarge)
            d.description?.let { Text(it) }
            @Composable fun line(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String?) { if (!text.isNullOrBlank()) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { Icon(icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant); Text(text) } }
            line(Icons.Rounded.Event, if (d.undated) "No date" else moment(d.takenAt))
            line(Icons.Rounded.Folder, "${d.dir}/${d.name}")
            line(Icons.Rounded.Image, listOfNotNull("${d.width} × ${d.height}".takeIf { d.width > 0 }, bytes(d.size), clock(d.durationMs).takeIf { d.isVideo }).joinToString(" · "))
            line(Icons.Rounded.PhotoCamera, listOfNotNull(d.camera, d.lens).joinToString(" · "))
            line(Icons.Rounded.Camera, listOfNotNull(d.aperture?.let { "f/$it" }, d.exposure?.let { "$it s" }, d.focalLength?.let { "$it mm" }, d.iso?.let { "ISO $it" }).joinToString(" · "))
            line(Icons.Rounded.PhotoAlbum, d.albums.joinToString { it.name })
            if (d.latitude != null && d.longitude != null) TextButton({
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("geo:${d.latitude},${d.longitude}?q=${d.latitude},${d.longitude}"))) }.onFailure { say("There is no map application") }
            }) { Icon(Icons.Rounded.Place, null); Gap(8.dp); Text("See where it was taken") }
        }
    }
}

/** Two fingers, or two taps, make it larger. */
@Composable
private fun Zoomable(active: Boolean, zoomed: (Boolean) -> Unit, tap: () -> Unit, content: @Composable BoxScope.() -> Unit) {
    val scale = remember { Animatable(1f) }
    var shift by remember { mutableStateOf(Offset.Zero) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    val scope = rememberCoroutineScope()
    fun inside(o: Offset, s: Float) = Offset(o.x.coerceIn(-size.width * (s - 1) / 2, size.width * (s - 1) / 2), o.y.coerceIn(-size.height * (s - 1) / 2, size.height * (s - 1) / 2))
    LaunchedEffect(active) {
        if (!active) {
            scale.snapTo(1f)
            shift = Offset.Zero
        }
    }
    Box(
        Modifier.fillMaxSize().onSizeChanged { size = it }.pointerInput(Unit) {
            detectTapGestures(onTap = { tap() }, onDoubleTap = { at ->
                val to = if (scale.value > 1.05f) 1f else 2.5f
                val from = Offset(size.width / 2f, size.height / 2f)
                shift = if (to == 1f) Offset.Zero else inside((from - at) * (to - 1), to)
                zoomed(to > 1)
                scope.launch { scale.animateTo(to) }
            })
        }.pointerInput(Unit) {
            awaitEachGesture {
                awaitFirstDown(requireUnconsumed = false)
                do {
                    val event = awaitPointerEvent()
                    val fingers = event.changes.count { it.pressed }
                    // With one finger and its normal size, the gesture is for changing photo.
                    if (fingers > 1 || scale.value > 1.01f) {
                        val old = scale.value
                        val new = (old * event.calculateZoom()).coerceIn(1f, 8f)
                        val center = event.calculateCentroid(useCurrent = false)
                        if (center != Offset.Unspecified) {
                            val c = center - Offset(size.width / 2f, size.height / 2f)
                            shift = inside((shift - c) * (new / old) + c + event.calculatePan(), new)
                            scope.launch { scale.snapTo(new) }
                            zoomed(new > 1.01f)
                        }
                        event.changes.forEach { if (it.positionChanged()) it.consume() }
                    }
                } while (event.changes.any { it.pressed })
            }
        }.graphicsLayer {
            scaleX = scale.value
            scaleY = scale.value
            translationX = shift.x
            translationY = shift.y
        }, Alignment.Center, content = content,
    )
}

/** Downloads the original and gives it to another application. */
private fun share(context: android.content.Context, id: Long, name: String) = act {
    val file = app.downloads.local(id) ?: withContext(Dispatchers.IO) {
        val dir = File(context.cacheDir, "shared").apply { deleteRecursively(); mkdirs() }
        File(dir, name.replace('/', '_')).also { out ->
            app.api.http.newCall(Request.Builder().url(app.api.stream(id)).build()).await().use { r ->
                if (!r.isSuccessful) throw IOException("The server answered with an error (${r.code})")
                out.outputStream().use { r.body.byteStream().copyTo(it) }
            }
        }
    }
    val uri = FileProvider.getUriForFile(context, "media.streaming.app.files", file, name)
    val type = context.contentResolver.getType(uri) ?: "image/*"
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null))
}
