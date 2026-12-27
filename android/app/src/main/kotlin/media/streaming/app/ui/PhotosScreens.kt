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
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import coil3.compose.AsyncImage
import java.time.LocalDate
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PhotoCell(p: Photo, modifier: Modifier = Modifier, chosen: Boolean? = null, onLong: (() -> Unit)? = null, onClick: () -> Unit) {
    Box(modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh).combinedClickable(onLongClick = onLong, onClick = onClick)) {
        AsyncImage(app.api.thumb(p.id, "sm", p.r), null, Modifier.fillMaxSize().then(if (chosen == true) Modifier.padding(10.dp).clip(RoundedCornerShape(10.dp)) else Modifier), contentScale = ContentScale.Crop)
        if (p.v) Text(if (p.d > 0) clock(p.d) else "▶", Modifier.align(Alignment.BottomEnd).padding(4.dp).clip(RoundedCornerShape(5.dp)).background(Color.Black.copy(0.55f)).padding(horizontal = 4.dp), color = Color.White, style = MaterialTheme.typography.labelSmall)
        if (p.f) Icon(Icons.Rounded.Favorite, "Favorite", Modifier.align(Alignment.BottomStart).padding(5.dp).size(15.dp), tint = Color.White)
        if (chosen != null) Icon(if (chosen) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked, null, Modifier.align(Alignment.TopStart).padding(5.dp), tint = if (chosen) MaterialTheme.colorScheme.primary else Color.White)
    }
}

@Composable
fun PhotosScreen() = PhotoGrid(PhotoFilter(), main = true)

@Composable
fun PhotoGridScreen(title: String, filter: String) = PhotoGrid(remember(filter) { PhotoFilter.read(filter) }.copy(title = title), main = false)

@Composable
private fun PhotoGrid(filter: PhotoFilter, main: Boolean) {
    val nav = LocalNavigator.current
    var columns by rememberSaveable { mutableIntStateOf(0) }
    var months by rememberSaveable { mutableStateOf(false) }
    var chosen by remember { mutableStateOf<Set<Long>?>(null) }
    val buckets = load<List<Bucket>>("/photos/buckets", *filter.params.toList().toTypedArray())
    val album = filter.album
    var renaming by remember { mutableStateOf(false) }
    var deletingAlbum by remember { mutableStateOf(false) }
    androidx.activity.compose.BackHandler(chosen != null) { chosen = null }

    Page(chosen?.let { plural(it.size, "photo") + " chosen" } ?: filter.title, back = !main, actions = {
        val ids = chosen
        if (ids != null) PhotoActions(ids.toList(), album) { chosen = null }
        else {
            if (main) SearchButton()
            MoreMenu(buildList {
                if (main) {
                    add(Choice("Favorites", Icons.Rounded.Favorite) { nav.go("photos/Favorites/${PhotoFilter(favorite = true).encoded}") })
                    add(Choice("Videos", Icons.Rounded.Videocam) { nav.go("photos/Videos/${PhotoFilter(video = true).encoded}") })
                    add(Choice("Albums", Icons.Rounded.PhotoAlbum) { nav.go("photoAlbums") })
                    add(Choice("Folders", Icons.Rounded.Folder) { nav.go("photoFolders/%2F") })
                    add(Choice("Copy the photos of this device", Icons.Rounded.CloudUpload) { nav.go("backup") })
                }
                add(Choice(if (months) "Group by day" else "Group by month", Icons.Rounded.CalendarMonth) { months = !months })
                add(Choice("Larger photos", Icons.Rounded.ZoomIn) { columns-- })
                add(Choice("Smaller photos", Icons.Rounded.ZoomOut) { columns++ })
                if (album != null) {
                    add(Choice("Rename", Icons.Rounded.Edit) { renaming = true })
                    add(Choice("Share with a link", Icons.Rounded.Link) { shareAlbum(album) })
                    add(Choice("Delete album", Icons.Rounded.Delete, true) { deletingAlbum = true })
                }
            })
        }
    }) { pad ->
        Ready(buckets, Modifier.padding(pad)) { days ->
            if (days.isEmpty()) Empty(if (main) "There are no photos yet" else "There is nothing here")
            else Timeline(filter, days, months, columns, main && chosen == null, chosen, { chosen = it })
        }
    }
    if (renaming && album != null) AskText("Rename", "Name", "Save", filter.title, { renaming = false }) { act("Renamed") { app.api.tell("PATCH", "/photos/albums/$album", body("name" to it)); nav.back() } }
    if (deletingAlbum && album != null) Confirm("Delete the album?", "Its photos stay in your library.", "Delete", { deletingAlbum = false }) { act { app.api.tell("DELETE", "/photos/albums/$album"); nav.back() } }
}

private fun shareAlbum(album: Long) = act {
    val s: Share = app.api.send("POST", "/photos/albums/$album/shares", body("days" to 30))
    val url = app.api.absolute("/s/${s.token}")
    val send = android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain").putExtra(android.content.Intent.EXTRA_TEXT, url)
    app.startActivity(android.content.Intent.createChooser(send, "Anyone with the link can see it for 30 days").addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
}

@Composable
private fun PhotoActions(ids: List<Long>, album: Long?, done: () -> Unit) {
    var adding by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    val any = ids.isNotEmpty()
    IconButton({ act("Added to your favorites") { app.api.tell("POST", "/photos/favorite", body("ids" to ids, "favorite" to true)) }; done() }, enabled = any) { Icon(Icons.Rounded.FavoriteBorder, "Add to favorites") }
    IconButton({ adding = true }, enabled = any) { Icon(Icons.Rounded.AddPhotoAlternate, "Add to an album") }
    IconButton({ deleting = true }, enabled = any) { Icon(Icons.Rounded.Delete, "Delete") }
    if (album != null) MoreMenu(listOf(Choice("Remove from this album", Icons.Rounded.RemoveCircleOutline) { act { app.api.tell("DELETE", "/photos/albums/$album/items", body("ids" to ids)) }; done() }))
    IconButton(done) { Icon(Icons.Rounded.Close, "Stop choosing") }
    if (adding) AddToPhotoAlbum(ids) { adding = false; done() }
    if (deleting) Confirm("Delete ${plural(ids.size, "photo")}?", "They go to the trash of the server, where they can be recovered for some days.", "Delete", { deleting = false }) { act { remove(ids) }; done() }
}

@Composable
fun AddToPhotoAlbum(ids: List<Long>, close: () -> Unit) {
    val albums = load<List<PhotoAlbum>>("/photos/albums")
    var new by remember { mutableStateOf(false) }
    if (new) return AskText("New album", "Name", "Create", close = close) { act("Added to “$it”") { app.api.tell("POST", "/photos/albums", body("name" to it, "ids" to ids)) } }
    AlertDialog(close, { TextButton(close) { Text("Cancel") } }, title = { Text("Add to an album") }, text = {
        LazyColumn {
            item { Text("New album…", Modifier.fillMaxWidth().pressed { new = true }.padding(12.dp), color = MaterialTheme.colorScheme.primary) }
            items(albums.data.orEmpty(), { it.id }) { a -> Text(a.name, Modifier.fillMaxWidth().pressed { close(); act("Added to “${a.name}”") { app.api.tell("POST", "/photos/albums/${a.id}/items", body("ids" to ids)) } }.padding(12.dp)) }
        }
    })
}

/** Every photo, from the newest. Only what is near the screen is asked for. */
@Composable
private fun Timeline(filter: PhotoFilter, buckets: List<Bucket>, months: Boolean, zoom: Int, memories: Boolean, chosen: Set<Long>?, choose: (Set<Long>?) -> Unit) = BoxWithConstraints(Modifier.fillMaxSize()) {
    val nav = LocalNavigator.current
    val columns = ((maxWidth / 104.dp).toInt() + zoom).coerceIn(2, 14)
    val chunks = remember(buckets) { media.streaming.app.core.Timeline.chunks(buckets) }
    val rows = remember(buckets, columns, months) { media.streaming.app.core.Timeline.rows(buckets, columns, months) }
    val loaded = remember(buckets, filter) { mutableStateMapOf<Int, List<Photo>>() }
    val list = rememberLazyListState()
    val today = remember { LocalDate.now().toString() }
    val past = if (memories) load<List<Memory>>("/photos/memories", "date" to today).data.orEmpty() else emptyList()
    val head = if (past.isEmpty()) 0 else 1

    // Those of the screen, and one more on each side.
    LaunchedEffect(chunks, rows, list) {
        snapshotFlow { list.layoutInfo.visibleItemsInfo.let { (it.firstOrNull()?.index ?: 0) to (it.lastOrNull()?.index ?: 0) } }.collect { (first, last) ->
            val at = { row: Int -> when (val r = rows.getOrNull((row - head).coerceIn(0, rows.lastIndex))) { is Row.Header -> r.start; is Row.Photos -> r.start; null -> 0 } }
            val from = media.streaming.app.core.Timeline.chunkAt(chunks, at(first)) - 1
            val to = media.streaming.app.core.Timeline.chunkAt(chunks, at(last)) + 1
            for (i in from..to) if (i in chunks.indices && i !in loaded) launch {
                loaded[i] = emptyList()
                val c = chunks[i]
                val params = filter.params + mapOf("from" to c.from, "to" to c.to, "offset" to c.offset, "limit" to c.limit)
                try {
                    loaded[i] = fetch(ListSerializer(Photo.serializer()), "/photos/items", params)
                } catch (e: ApiException) {
                    val kept = app.cache.read(cacheKey("/photos/items", params))
                    if (kept != null) loaded[i] = json.decodeFromString(ListSerializer(Photo.serializer()), kept) else loaded.remove(i)
                }
            }
        }
    }
    fun photo(index: Int): Photo? {
        val c = media.streaming.app.core.Timeline.chunkAt(chunks, index)
        return loaded[c]?.getOrNull(index - chunks[c].start)
    }

    LazyColumn(Modifier.fillMaxSize(), list) {
        if (past.isNotEmpty()) item(key = "memories") {
            LazyRow(contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                items(past, { it.year }) { m ->
                    val years = LocalDate.now().year - m.year
                    val label = if (years == 1) "1 year ago" else "$years years ago"
                    Box(Modifier.size(130.dp, 170.dp).clip(RoundedCornerShape(16.dp)).pressed { nav.go("viewer/0/${PhotoFilter(only = m.items.map { it.id }).encoded}") }) {
                        m.items.firstOrNull()?.let { AsyncImage(app.api.thumb(it.id, "md", it.r), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
                        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(0.75f))))
                        Column(Modifier.align(Alignment.BottomStart).padding(12.dp)) { Text(label, color = Color.White, style = MaterialTheme.typography.titleSmall); Text(plural(m.count, "photo"), color = Color.White.copy(0.8f), style = MaterialTheme.typography.labelSmall) }
                    }
                }
            }
        }
        items(rows.size, contentType = { rows[it] is Row.Header }) { n ->
            when (val row = rows[n]) {
                is Row.Header -> Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 14.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(dayTitle(row.day, months), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                    if (chosen != null) TextButton({
                        val ids = (row.start until row.start + row.count).mapNotNull { photo(it)?.id }.toSet()
                        choose(if (chosen.containsAll(ids)) chosen - ids else chosen + ids)
                    }) { Text("All") }
                }
                is Row.Photos -> Row(Modifier.padding(bottom = 2.dp), Arrangement.spacedBy(2.dp)) {
                    for (i in row.start until row.start + columns) {
                        val m = Modifier.weight(1f).aspectRatio(1f)
                        val p = if (i < row.start + row.count) photo(i) else null
                        when {
                            i >= row.start + row.count -> Spacer(m)
                            p == null -> Box(m.background(MaterialTheme.colorScheme.surfaceContainerHigh))
                            else -> PhotoCell(p, m, chosen?.contains(p.id), { choose((chosen ?: emptySet()) + p.id) }) {
                                if (chosen != null) choose(if (p.id in chosen) chosen - p.id else chosen + p.id) else nav.go("viewer/$i/${filter.encoded}")
                            }
                        }
                    }
                }
            }
        }
    }
    if (rows.size > 40) Scrubber(rows, list, head, months)
}

/** To cross years with a finger. */
@Composable
private fun BoxScope.Scrubber(rows: List<Row>, list: androidx.compose.foundation.lazy.LazyListState, head: Int, months: Boolean) = BoxWithConstraints(Modifier.align(Alignment.CenterEnd).fillMaxHeight().padding(vertical = 12.dp)) {
    val scope = rememberCoroutineScope()
    var held by remember { mutableStateOf<Float?>(null) }
    val shown by remember(rows) { derivedStateOf { held != null || list.isScrollInProgress } }
    val place by remember(rows) { derivedStateOf { held ?: (list.firstVisibleItemIndex.toFloat() / rows.size).coerceIn(0f, 1f) } }
    val room = maxHeight - 48.dp
    val pixels = with(LocalDensity.current) { room.toPx() }
    androidx.compose.animation.AnimatedVisibility(shown, enter = androidx.compose.animation.fadeIn(), exit = androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(600, 900))) {
        Row(Modifier.padding(top = room * place), verticalAlignment = Alignment.CenterVertically) {
            if (held != null) Text(dayTitle(rows[(place * rows.lastIndex).toInt()].day, true), Modifier.padding(end = 10.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer).padding(horizontal = 14.dp, vertical = 8.dp), color = MaterialTheme.colorScheme.onPrimaryContainer)
            Box(Modifier.size(34.dp, 48.dp).clip(RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp)).background(MaterialTheme.colorScheme.surfaceContainerHighest).pointerInput(rows) {
                detectVerticalDragGestures({ held = place }, { held = null }, { held = null }) { _, y ->
                    val to = ((held ?: 0f) + y / pixels).coerceIn(0f, 1f)
                    held = to
                    scope.launch { list.scrollToItem((to * rows.lastIndex).toInt() + head) }
                }
            }, Alignment.Center) { Icon(Icons.Rounded.UnfoldMore, "Move quickly", Modifier.size(20.dp)) }
        }
    }
}

@Composable
fun PhotoAlbumsScreen() {
    val nav = LocalNavigator.current
    var new by remember { mutableStateOf(false) }
    Page("Albums", actions = { IconButton({ new = true }) { Icon(Icons.Rounded.Add, "New album") } }) { pad ->
        Ready(load<List<PhotoAlbum>>("/photos/albums"), Modifier.padding(pad)) { albums ->
            if (albums.isEmpty()) Empty("Hold a photo to choose several and make an album with them.")
            else LazyVerticalGrid(GridCells.Adaptive(150.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                items(albums, { it.id }) { a -> Tile(a.name, plural(a.count, "photo"), a.cover?.let { app.api.thumb(it, "md") }) { nav.go("photos/${android.net.Uri.encode(a.name)}/${PhotoFilter(album = a.id).encoded}") } }
            }
        }
    }
    if (new) AskText("New album", "Name", "Create", close = { new = false }) { act { app.api.tell("POST", "/photos/albums", body("name" to it, "ids" to emptyList<Long>())) } }
}

/** "/" for the first ones. */
@Composable
fun PhotoFoldersScreen(path: String) {
    val nav = LocalNavigator.current
    val inside = path != "/"
    Page(if (inside) path.substringAfterLast('/') else "Folders") { pad ->
        Ready(load<List<Folder>>("/photos/folders", "path" to path.takeIf { inside }), Modifier.padding(pad)) { folders ->
            LazyColumn {
                if (inside) item { ListItem({ Text("See the photos of this folder") }, Modifier.pressed { nav.go("photos/${android.net.Uri.encode(path.substringAfterLast('/'))}/${PhotoFilter(dir = path, recursive = true).encoded}") }, leadingContent = { Icon(Icons.Rounded.PhotoLibrary, null) }) }
                items(folders, { it.path }) { f ->
                    ListItem({ Text(f.name) }, Modifier.pressed { nav.go("photoFolders/${android.net.Uri.encode(f.path)}") }, supportingContent = { Text(plural(f.count, "photo")) }, leadingContent = { Art(f.cover?.let { app.api.thumb(it) }, f.name, Modifier.size(52.dp), icon = Icons.Rounded.Folder) })
                }
            }
        }
    }
}
