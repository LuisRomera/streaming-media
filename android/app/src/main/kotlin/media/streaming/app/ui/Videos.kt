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
import androidx.compose.ui.focus.focusRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.FlowRow
import coil3.compose.AsyncImage
import androidx.compose.ui.layout.ContentScale

@Composable
fun SearchButton() {
    val nav = LocalNavigator.current
    IconButton({ nav.go("search") }) { Icon(Icons.Rounded.Search, "Search") }
}

@Composable
fun Poster(c: Card, modifier: Modifier = Modifier) {
    val nav = LocalNavigator.current
    Tile(
        c.title, if (c.year > 0) "${c.year}" else null, app.api.artwork(c.poster) ?: c.thumbFile?.let { app.api.thumb(it, "md") }, modifier, ratio = 2f / 3,
        badge = {
            if (c.total > 0 && c.watched >= c.total) Icon(Icons.Rounded.CheckCircle, "Watched", Modifier.align(Alignment.TopEnd).padding(6.dp).size(20.dp), tint = Color.White)
            else if (c.kind == "show" && c.total > 0) Text("${c.total - c.watched}", Modifier.align(Alignment.TopEnd).padding(6.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primary).padding(horizontal = 7.dp, vertical = 1.dp), color = MaterialTheme.colorScheme.onPrimary, style = MaterialTheme.typography.labelSmall)
        },
    ) { nav.go("title/${c.id}") }
}

@Composable
fun HomeScreen() {
    val nav = LocalNavigator.current
    val context = LocalContext.current
    val home = load<Home>("/home")
    val downloads by app.downloads.all.collectAsState()
    Page("Home", back = false, actions = { SearchButton() }) { pad ->
        // Away from home, what was downloaded is still here.
        if (home.data == null && home.error != null && downloads.any { it.done }) Empty(home.error!!, Modifier.padding(pad)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Button({ nav.go("downloads") }) { Text("See downloads") }
                OutlinedButton(home::reload) { Text("Try again") }
            }
        } else Ready(home, Modifier.padding(pad)) { h ->
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                h.featured.firstOrNull()?.let { f -> item(key = "featured") { Feature(f) } }
                item { Shelf("Continue watching", h.resume, 230.dp, { it.fileId }) { p, m -> PlayableTile(p, m) { VideoActivity.play(context, p.fileId) } } }
                item { Shelf("Next up", h.nextUp, 230.dp, { it.fileId }) { p, m -> PlayableTile(p, m) { VideoActivity.play(context, p.fileId) } } }
                item { Shelf("My List", h.watchlist, 118.dp, { it.id }) { c, m -> Poster(c, m) } }
                item { Shelf("Movies", h.movies, 118.dp, { it.id }, { nav.go("videos/movies") }) { c, m -> Poster(c, m) } }
                item { Shelf("TV Shows", h.shows, 118.dp, { it.id }, { nav.go("videos/shows") }) { c, m -> Poster(c, m) } }
                item { Shelf("Documentaries", h.documentaries, 118.dp, { it.id }, { nav.go("videos/documentaries") }) { c, m -> Poster(c, m) } }
                item { Shelf("New music", h.albums, 140.dp, { it.id }) { a, m -> AlbumTile(a, m) } }
                item {
                    Shelf("Recent photos", h.photos, 110.dp, { it.id }, { nav.go("photos") }) { p, m ->
                        PhotoCell(p, m.aspectRatio(1f).clip(RoundedCornerShape(10.dp))) { nav.go("viewer/${h.photos.indexOf(p)}/${PhotoFilter().encoded}") }
                    }
                }
                if (h == Home()) item { Empty("Your library is empty. Add folders from the web page of your server.", Modifier.height(400.dp)) }
            }
        }
    }
}

@Composable
private fun Feature(f: Featured) {
    val nav = LocalNavigator.current
    val context = LocalContext.current
    Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp).clip(RoundedCornerShape(20.dp)).heightIn(max = 380.dp).aspectRatio(1.6f, matchHeightConstraintsFirst = false).pressed { nav.go("title/${f.id}") }) {
        AsyncImage(app.api.artwork(f.backdrop), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.3f to Color.Transparent, 1f to Color.Black.copy(0.85f))))
        Column(Modifier.align(Alignment.BottomStart).padding(16.dp)) {
            Text(f.title, color = Color.White, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(listOfNotNull(f.year.takeIf { it > 0 }?.toString(), f.runtime?.let { length(it * 60_000L) }, f.genres.take(2).joinToString().ifEmpty { null }).joinToString(" · "), color = Color.White.copy(0.8f), style = MaterialTheme.typography.bodySmall)
            f.fileId?.let { id -> Button({ VideoActivity.play(context, id) }, Modifier.padding(top = 8.dp)) { Icon(Icons.Rounded.PlayArrow, null); Text("Play") } }
        }
    }
}

@Composable
private fun PlayableTile(p: Playable, modifier: Modifier, play: () -> Unit) {
    val nav = LocalNavigator.current
    val detail = if (p.season != null && p.number != null) listOfNotNull(episodeCode(p.season, p.number), p.episode).joinToString(" · ") else null
    Tile(
        p.title, detail, app.api.artwork(p.still ?: p.backdrop) ?: app.api.thumb(p.fileId, "md"), modifier, ratio = 16f / 9,
        progress = if (p.positionMs > 0 && p.durationMs > 0) p.positionMs.toFloat() / p.durationMs else null, onLong = { nav.go("title/${p.titleId}") },
        badge = { Icon(Icons.Rounded.PlayCircle, null, Modifier.align(Alignment.Center).size(44.dp), tint = Color.White.copy(0.9f)) }, onClick = play,
    )
}

/** Asks for the following page when the end gets near. */
class Pages<T> { var items by mutableStateOf<List<T>>(emptyList()); var next by mutableStateOf<String?>(null); var asking = false }

@Composable
fun <T> paged(first: Page<T>): Pages<T> {
    val pages = remember(first) { Pages<T>().apply { items = first.items; next = first.next } }
    return pages
}
/** To be called from the last item. */
suspend inline fun <reified T> Pages<T>.more(path: String, vararg params: Pair<String, Any?>) {
    val cursor = next ?: return
    if (asking) return
    asking = true
    try {
        val page = app.api.get<Page<T>>(path, *params, "cursor" to cursor)
        items = items + page.items
        next = page.next
    } catch (e: ApiException) {
        say(e.readable())
    } finally {
        asking = false
    }
}

private val sorts = listOf("title" to "Title", "added" to "Recently added", "year" to "Year", "rating" to "Rating")

@Composable
fun VideosScreen(first: Category) {
    var category by rememberSaveable { mutableStateOf(first) }
    var sort by rememberSaveable { mutableStateOf("title") }
    var genre by rememberSaveable(category) { mutableStateOf<String?>(null) }
    var unwatched by rememberSaveable { mutableStateOf(false) }
    var list by rememberSaveable { mutableStateOf(false) }
    val genres = load<List<String>>("/titles/genres", "category" to category.key)
    Page("Videos", back = false, actions = {
        SearchButton()
        MoreMenu(sorts.map { (key, label) -> Choice(label, if (sort == key) Icons.Rounded.Check else null) { sort = key } }, Icons.AutoMirrored.Rounded.Sort, "Sort")
    }) { pad ->
        Column(Modifier.padding(pad)) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                for (c in Category.entries) FilterChip(!list && c == category, { category = c; list = false }, { Text(c.label) })
                FilterChip(list, { list = true }, { Text("My List") })
            }
            if (list) {
                Ready(load<List<Card>>("/watchlist")) { cards ->
                    if (cards.isEmpty()) Empty("Movies and shows that you add to your list appear here.")
                    else LazyVerticalGrid(GridCells.Adaptive(108.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) { items(cards, { it.id }) { Poster(it) } }
                }
                return@Column
            }
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                FilterChip(unwatched, { unwatched = !unwatched }, { Text("Unwatched") })
                for (g in genres.data.orEmpty()) FilterChip(genre == g, { genre = if (genre == g) null else g }, { Text(g) })
            }
            val params = arrayOf("category" to category.key, "sort" to sort, "genre" to genre, "unwatched" to unwatched.takeIf { it }, "limit" to 60)
            Ready(load<Page<Card>>("/titles", *params)) { page ->
                val pages = paged(page)
                if (pages.items.isEmpty()) Empty(if (genre != null || unwatched) "Nothing with these filters" else "There are no ${category.label.lowercase()} yet")
                else LazyVerticalGrid(GridCells.Adaptive(108.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(pages.items, { it.id }) { Poster(it) }
                    if (pages.next != null) item(span = { GridItemSpan(maxLineSpan) }) { More { pages.more("/titles", *params) } }
                }
            }
        }
    }
}
@Composable
fun More(ask: suspend () -> Unit) {
    LaunchedEffect(Unit) { ask() }
    Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) { CircularProgressIndicator() }
}

@Composable
fun TitleScreen(id: Long) {
    val state = load<Title>("/titles/$id")
    val nav = LocalNavigator.current
    Page(state.data?.title.orEmpty()) { pad -> Ready(state, Modifier.padding(pad)) { TitleContent(it) } }
}

@Composable
private fun TitleContent(t: Title) {
    val context = LocalContext.current
    val nav = LocalNavigator.current
    val downloads by app.downloads.all.collectAsState()
    val show = t.kind == "show"
    val seasons = remember(t) { t.episodes.map { it.season }.distinct().sortedBy { if (it == 0) Int.MAX_VALUE else it } }
    val byEpisode = remember(t) { t.files.filter { it.error == null && it.episodeId != null }.groupBy { it.episodeId } }
    // Where the show goes on: what was left half way, or the first one not seen.
    val following = remember(t) {
        val list = t.episodes.filter { it.season != 0 }.ifEmpty { t.episodes }.mapNotNull { e -> byEpisode[e.id]?.firstOrNull()?.let { e to it } }
        list.lastOrNull { it.second.positionMs > 0 && !it.second.watched } ?: list.firstOrNull { !it.second.watched } ?: list.firstOrNull()
    }
    var season by rememberSaveable(t.id) { mutableIntStateOf(following?.first?.season ?: seasons.firstOrNull() ?: 1) }
    val files = t.files.filter { it.error == null }
    var deleting by remember { mutableStateOf<List<Long>?>(null) }
    val watched = files.isNotEmpty() && files.all { it.watched }

    LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
        item {
            Box(Modifier.fillMaxWidth().heightIn(max = 340.dp).aspectRatio(16f / 9)) {
                AsyncImage(app.api.artwork(t.backdrop ?: t.poster) ?: files.firstOrNull()?.let { app.api.thumb(it.id, "lg") }, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.4f to Color.Transparent, 1f to MaterialTheme.colorScheme.background)))
            }
            Column(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(10.dp)) {
                Text(t.title, style = MaterialTheme.typography.headlineMedium)
                val facts = listOfNotNull(
                    t.year.takeIf { it > 0 }?.toString(), (t.runtime?.let { it * 60_000L } ?: files.firstOrNull()?.durationMs?.takeIf { !show && it > 0 })?.let(::length),
                    t.certification, "★ %.1f".format(t.rating).takeIf { t.rating > 0 }, files.firstOrNull()?.quality.takeIf { !show },
                )
                Text(facts.joinToString(" · "), color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (t.genres.isNotEmpty()) Text(t.genres.joinToString(), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                val file = if (show) following?.second else files.firstOrNull()
                if (file != null) {
                    val label = when {
                        show && following != null -> (if (file.positionMs > 0 && !file.watched) "Continue " else "Play ") + episodeCode(following.first.season, following.first.number)
                        file.positionMs > 0 && !file.watched -> "Continue at ${clock(file.positionMs)}"
                        else -> "Play"
                    }
                    Button({ VideoActivity.play(context, file.id) }, Modifier.fillMaxWidth().widthIn(max = 420.dp)) { Icon(Icons.Rounded.PlayArrow, null); Gap(6.dp); Text(label) }
                } else Text("There is no file that can be played", color = MaterialTheme.colorScheme.error)
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    var listed by remember(t) { mutableStateOf(t.watchlist) }
                    IconToggleButton(listed, { on -> listed = on; act(if (on) "Added to My List" else "Removed from My List") { app.api.tell("PUT", "/titles/${t.id}/watchlist", body("listed" to on)) } }) {
                        Icon(if (listed) Icons.Rounded.BookmarkAdded else Icons.Rounded.BookmarkAdd, "My List")
                    }
                    IconToggleButton(watched, { on -> act(if (on) "Marked as watched" else "Marked as not watched") { app.api.tell("POST", "/titles/${t.id}/watched", body("watched" to on)) } }) { Icon(if (watched) Icons.Rounded.CheckCircle else Icons.Rounded.CheckCircleOutline, "Watched") }
                    if (!show && file != null) DownloadButton(file.id, downloads.find { it.id == file.id })
                    val choices = buildList {
                        if (!show && file != null && file.positionMs > 0) add(Choice("Play from the beginning", Icons.Rounded.Replay) { VideoActivity.play(context, file.id, 0) })
                        if (!show && files.size > 1) for (f in files) add(Choice("Play ${f.quality ?: f.path.substringAfterLast('/')} (${bytes(f.size)})", Icons.Rounded.PlayArrow) { VideoActivity.play(context, f.id) })
                        if (files.isNotEmpty()) add(Choice("Delete", Icons.Rounded.Delete, true) { deleting = files.map { it.id } })
                    }
                    MoreMenu(choices)
                }
                t.tagline?.takeIf { it.isNotBlank() }?.let { Text(it, style = MaterialTheme.typography.titleMedium) }
                t.overview?.takeIf { it.isNotBlank() }?.let { text ->
                    var whole by remember { mutableStateOf(false) }
                    Text(text, Modifier.pressed { whole = !whole }, maxLines = if (whole) Int.MAX_VALUE else 5, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        if (show) {
            if (seasons.size > 1) item {
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp), Arrangement.spacedBy(8.dp)) {
                    for (n in seasons) FilterChip(n == season, { season = n }, { Text(t.seasons.find { it.number == n }?.name ?: if (n == 0) "Specials" else "Season $n") })
                }
            }
            val episodes = t.episodes.filter { it.season == season }
            item {
                val ids = episodes.mapNotNull { byEpisode[it.id]?.firstOrNull() }
                val seen = ids.isNotEmpty() && ids.all { it.watched }
                Row(Modifier.padding(horizontal = 8.dp)) {
                    TextButton({ act { app.api.tell("POST", "/titles/${t.id}/watched", body("watched" to !seen, "season" to season)) } }) { Text(if (seen) "Mark season as not watched" else "Mark season as watched") }
                    TextButton({ act("Downloading the season") { ids.forEach { app.downloads.addVideo(it.id) } } }) { Text("Download season") }
                }
            }
            items(episodes, { it.id }) { e ->
                val f = byEpisode[e.id]?.firstOrNull()
                Row(Modifier.fillMaxWidth().then(if (f != null) Modifier.pressed { VideoActivity.play(context, f.id) } else Modifier).padding(horizontal = 16.dp, vertical = 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Box(Modifier.width(132.dp).aspectRatio(16f / 9)) {
                        Art(app.api.artwork(e.still) ?: f?.let { app.api.thumb(it.id, "md") }, e.name ?: "${e.number}", Modifier.fillMaxSize())
                        if (f != null && f.watched) Icon(Icons.Rounded.CheckCircle, "Watched", Modifier.align(Alignment.TopEnd).padding(4.dp).size(18.dp), tint = Color.White)
                        else if (f != null && f.positionMs > 0 && f.durationMs > 0) LinearProgressIndicator({ f.positionMs.toFloat() / f.durationMs }, Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(6.dp))
                    }
                    Column(Modifier.weight(1f)) {
                        Text("${e.number}. ${e.name ?: "Episode ${e.number}"}", style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Text(if (f == null) "Not in your library" else length(f.durationMs), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        e.overview?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis) }
                    }
                    if (f != null) MoreMenu(listOf(
                        Choice("Play from the beginning", Icons.Rounded.Replay) { VideoActivity.play(context, f.id, 0) },
                        Choice(if (f.watched) "Mark as not watched" else "Mark as watched", Icons.Rounded.CheckCircle) { act { app.api.tell("POST", "/titles/${t.id}/watched", body("watched" to !f.watched, "episode_id" to e.id)) } },
                        downloads.find { it.id == f.id }.let { d -> Choice(if (d == null) "Download" else "Remove download", Icons.Rounded.Download) { if (d == null) act { app.downloads.addVideo(f.id) } else app.downloads.remove(listOf(f.id)) } },
                        Choice("Delete", Icons.Rounded.Delete, true) { deleting = byEpisode[e.id].orEmpty().map { it.id } },
                    ))
                }
            }
        }
        if (t.cast.isNotEmpty()) item {
            Shelf("Cast", t.cast, 96.dp, { it }) { p, m -> Tile(p.name, p.role, app.api.artwork(p.photo), m, circle = true) { nav.go("search") } }
        }
    }
    deleting?.let { ids ->
        Confirm("Delete ${plural(ids.size, "file")}?", "They go to the trash of the server, where they can be recovered for some days.", "Delete", { deleting = null }) {
            act { remove(ids); if (ids.size == files.size) nav.back() }
        }
    }
}

/** Moves files to the trash of the server. */
suspend fun remove(ids: List<Long>) {
    val r: Deletion = app.api.send("POST", "/files/delete", body("ids" to ids), seconds = 600)
    app.downloads.remove(r.deleted)
    if (r.failed.isNotEmpty()) throw ApiException(-1, if (r.deleted.isEmpty()) r.failed.first().error else "${r.failed.size} couldn't be deleted: ${r.failed.first().error}")
    say(if (r.deleted.size == 1) "Moved to the trash" else "${r.deleted.size} moved to the trash")
}

@Composable
fun DownloadButton(file: Long, d: media.streaming.app.offline.Download?) {
    IconButton({ if (d == null) act("It is being downloaded") { app.downloads.addVideo(file) } else app.downloads.remove(listOf(file)).also { say("Removed from this device") } }) {
        if (d != null && !d.done && d.error == null) CircularProgressIndicator({ if (d.size > 0) d.got.toFloat() / d.size else 0f }, Modifier.size(22.dp), strokeWidth = 3.dp)
        else Icon(if (d?.done == true) Icons.Rounded.DownloadDone else Icons.Rounded.Download, if (d == null) "Download" else "Remove download")
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SearchScreen() {
    val nav = LocalNavigator.current
    var text by rememberSaveable { mutableStateOf("") }
    var asked by rememberSaveable { mutableStateOf("") }
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    LaunchedEffect(Unit) { if (text.isEmpty()) focus.requestFocus() }
    LaunchedEffect(text) {
        kotlinx.coroutines.delay(250)
        asked = text.trim()
    }
    Scaffold(topBar = {
        TopAppBar(
            title = {
                TextField(
                    text, { text = it }, Modifier.fillMaxWidth().focusRequester(focus), placeholder = { Text("Movies, music, photos…") }, singleLine = true,
                    colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent, focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
                    trailingIcon = { if (text.isNotEmpty()) IconButton({ text = "" }) { Icon(Icons.Rounded.Close, "Clear") } },
                )
            },
            navigationIcon = { IconButton(nav.back) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, "Back") } },
        )
    }) { pad ->
        if (asked.isEmpty()) return@Scaffold Empty("Search in everything you have", Modifier.padding(pad))
        val state = load<SearchResults>("/search", "q" to asked)
        Ready(state, Modifier.padding(pad)) { r ->
            if (r.isEmpty) Empty("Nothing found for “$asked”") else LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Shelf("Movies and shows", r.titles, 118.dp, { it.id }) { c, m -> Poster(c, m) } }
                item { Shelf("Artists", r.artists, 104.dp, { it.id }) { a, m -> ArtistTile(a, m) } }
                item { Shelf("Albums", r.albums, 130.dp, { it.id }) { a, m -> AlbumTile(a, m) } }
                item { Shelf("Photos", r.photos, 110.dp, { it.id }) { p, m -> PhotoCell(p, m.aspectRatio(1f).clip(RoundedCornerShape(10.dp))) { nav.go("viewer/0/${PhotoFilter(only = r.photos.map { it.id }.let { ids -> listOf(p.id) + (ids - p.id) }).encoded}") } } }
                if (r.tracks.isNotEmpty()) {
                    item { Heading("Songs") }
                    itemsIndexed(r.tracks, { _, t -> t.id }) { i, t -> TrackRow(t, r.tracks, i) }
                }
            }
        }
    }
}
