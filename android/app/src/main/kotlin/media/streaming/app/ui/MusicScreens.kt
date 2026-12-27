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
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState

@Composable
fun AlbumTile(a: Album, modifier: Modifier = Modifier) {
    val nav = LocalNavigator.current
    Tile(a.title, a.artist, app.api.artwork(a.cover), modifier) { nav.go("album/${a.id}") }
}
@Composable
fun ArtistTile(a: Artist, modifier: Modifier = Modifier) {
    val nav = LocalNavigator.current
    Tile(a.name, if (a.albums > 0) plural(a.albums, "album") else null, app.api.artwork(a.image ?: a.cover), modifier, circle = true) { nav.go("artist/${a.id}") }
}

@Composable
fun Heart(track: Track) {
    if (track.stream != null) return
    val on = track.id in app.favorites.ids
    IconButton({ app.favorites.toggle(track.id) }) {
        Icon(if (on) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder, if (on) "Remove from Favorites" else "Add to Favorites", tint = if (on) Color(0xFFFF5C7A) else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

fun songChoices(tracks: List<Track>, nav: Navigator, addTo: () -> Unit): List<Choice> = buildList {
    add(Choice("Play next", Icons.AutoMirrored.Rounded.PlaylistPlay) { app.music.next(tracks) })
    add(Choice("Add to the queue", Icons.AutoMirrored.Rounded.QueueMusic) { app.music.last(tracks) })
    add(Choice("Add to a playlist", Icons.AutoMirrored.Rounded.PlaylistAdd, run = addTo))
    add(Choice("Download", Icons.Rounded.Download) { app.downloads.addSongs(tracks); say("It is being downloaded") })
    tracks.singleOrNull()?.let { t ->
        if (t.albumId > 0) add(Choice("Go to the album", Icons.Rounded.Album) { nav.go("album/${t.albumId}") })
        if (t.artistId > 0) add(Choice("Go to the artist", Icons.Rounded.Person) { nav.go("artist/${t.artistId}") })
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun TrackRow(t: Track, list: List<Track>, at: Int, number: Int? = null, extra: List<Choice> = emptyList()) {
    val nav = LocalNavigator.current
    var adding by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    val now = app.music.track?.id == t.id
    val downloads by app.downloads.all.collectAsState()
    Row(
        Modifier.fillMaxWidth().combinedClickable(onLongClick = { menu = true }) { app.music.play(list, at) }.padding(start = 16.dp, top = 6.dp, bottom = 6.dp, end = 4.dp),
        Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        if (number != null) Text(if (number > 0) "$number" else "", Modifier.width(24.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        else Art(app.api.artwork(t.cover), t.album, Modifier.size(46.dp), RoundedCornerShape(8.dp), Icons.Rounded.MusicNote)
        Column(Modifier.weight(1f)) {
            Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis, color = if (now) MaterialTheme.colorScheme.primary else Color.Unspecified)
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (downloads.any { it.id == t.id && it.done }) Icon(Icons.Rounded.DownloadDone, "Downloaded", Modifier.size(15.dp).padding(end = 3.dp), tint = MaterialTheme.colorScheme.primary)
                Text(listOf(t.artist, clock(t.durationMs)).filter { it.isNotEmpty() }.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Heart(t)
        Box {
            IconButton({ menu = true }, Modifier.width(36.dp)) { Icon(Icons.Rounded.MoreVert, "More") }
            Choices(menu, songChoices(listOf(t), nav) { adding = true } + extra + Choice("Delete", Icons.Rounded.Delete, true) { deleting = true }) { menu = false }
        }
    }
    if (adding) AddToPlaylist(listOf(t.id)) { adding = false }
    if (deleting) Confirm("Delete “${t.title}”?", "The file goes to the trash of the server.", "Delete", { deleting = false }) { act { remove(listOf(t.id)) } }
}

@Composable
fun AddToPlaylist(tracks: List<Long>, close: () -> Unit) {
    val lists = load<List<Playlist>>("/music/playlists")
    var new by remember { mutableStateOf(false) }
    if (new) return AskText("New playlist", "Name", "Create", close = close) { name ->
        act("Added to “$name”") {
            val id = app.api.send<Created>("POST", "/music/playlists", body("name" to name)).id
            app.api.tell("POST", "/music/playlists/$id/items", body("tracks" to tracks))
        }
    }
    AlertDialog(close, { TextButton(close) { Text("Cancel") } }, title = { Text("Add to a playlist") }, text = {
        LazyColumn {
            item { ListItem({ Text("New playlist…") }, Modifier.pressed { new = true }, leadingContent = { Icon(Icons.Rounded.Add, null) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent)) }
            items(lists.data.orEmpty(), { it.id }) { p ->
                ListItem({ Text(p.name) }, Modifier.pressed {
                    close()
                    act("Added to “${p.name}”") { app.api.tell("POST", "/music/playlists/${p.id}/items", body("tracks" to tracks)) }
                }, supportingContent = { Text(plural(p.tracks, "song")) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
        }
    })
}

private enum class Part(val label: String) { Listen("Listen now"), Playlists("Playlists"), Albums("Albums"), Artists("Artists"), Songs("Songs"), Genres("Genres"), Radio("Radio") }

@Composable
fun MusicScreen() {
    var part by rememberSaveable { mutableStateOf(Part.Listen) }
    Page("Music", back = false, actions = { SearchButton() }) { pad ->
        Column(Modifier.padding(pad)) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) {
                for (p in Part.entries) FilterChip(p == part, { part = p }, { Text(p.label) })
            }
            when (part) {
                Part.Listen -> ListenNow()
                Part.Playlists -> Playlists()
                Part.Albums -> Albums(null)
                Part.Artists -> Ready(load<Page<Artist>>("/music/artists", "limit" to 100)) { first ->
                    val pages = paged(first)
                    if (pages.items.isEmpty()) Empty("There is no music yet")
                    else LazyVerticalGrid(GridCells.Adaptive(108.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(pages.items, { it.id }) { ArtistTile(it) }
                        if (pages.next != null) item(span = { GridItemSpan(maxLineSpan) }) { More { pages.more("/music/artists", "limit" to 100) } }
                    }
                }
                Part.Songs -> Ready(load<Page<Track>>("/music/tracks", "limit" to 200)) { first ->
                    val pages = paged(first)
                    if (pages.items.isEmpty()) Empty("There is no music yet")
                    else LazyColumn(contentPadding = PaddingValues(vertical = 8.dp)) {
                        itemsIndexed(pages.items, { _, t -> t.id }) { i, t -> TrackRow(t, pages.items, i) }
                        if (pages.next != null) item { More { pages.more("/music/tracks", "limit" to 200) } }
                    }
                }
                Part.Genres -> Ready(load<List<Genre>>("/music/genres")) { genres ->
                    val nav = LocalNavigator.current
                    if (genres.isEmpty()) Empty("Your songs don't say their genre")
                    else LazyColumn { items(genres, { it.name }) { g -> ListItem({ Text(g.name) }, Modifier.pressed { nav.go("albums/${android.net.Uri.encode(g.name)}") }, supportingContent = { Text(plural(g.tracks, "song")) }) } }
                }
                Part.Radio -> Stations()
            }
        }
    }
}

@Composable
private fun ListenNow() {
    val nav = LocalNavigator.current
    val history = load<MusicHistory>("/music/history")
    val mixes = load<List<Mix>>("/music/mixes")
    val added = load<Page<Album>>("/music/albums", "sort" to "added", "limit" to 30)
    Ready(history) { h ->
        LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
            item { Shelf("Made for you", mixes.data.orEmpty(), 140.dp, { it.id }) { m, mod -> Tile(m.name, plural(m.tracks, "song"), app.api.artwork(m.cover), mod) { nav.go("mix/${m.id}") } } }
            item { Shelf("Recently played", h.recent, 120.dp, { it.id }) { t, m -> Tile(t.title, t.artist, app.api.artwork(t.cover), m) { app.music.play(h.recent, h.recent.indexOf(t)) } } }
            item { Shelf("Albums you listen to", h.albums, 140.dp, { it.id }) { a, m -> AlbumTile(a, m) } }
            item { Shelf("Recently added", added.data?.items.orEmpty(), 140.dp, { it.id }) { a, m -> AlbumTile(a, m) } }
            if (h.top.isNotEmpty()) {
                item { Heading("Most played", Modifier.padding(top = 12.dp)) }
                itemsIndexed(h.top.take(20), { _, t -> t.id }) { i, t -> TrackRow(t, h.top, i) }
            }
            if (added.data?.items?.isEmpty() == true) item { Empty("There is no music yet", Modifier.height(300.dp)) }
        }
    }
}

@Composable
private fun Playlists() {
    val nav = LocalNavigator.current
    var new by remember { mutableStateOf(false) }
    Ready(load<List<Playlist>>("/music/playlists")) { lists ->
        LazyVerticalGrid(GridCells.Adaptive(140.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            item { Column(Modifier.pressed { new = true }) { Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), Alignment.Center) { Icon(Icons.Rounded.Add, null, Modifier.size(40.dp)) }; Text("New playlist", Modifier.padding(6.dp)) } }
            items(lists, { it.id }) { p -> Tile(p.name, plural(p.tracks, "song"), app.api.artwork(p.cover), badge = { if (p.favorites) Icon(Icons.Rounded.Favorite, null, Modifier.align(Alignment.BottomEnd).padding(8.dp), tint = Color(0xFFFF5C7A)) }) { nav.go("playlist/${p.id}") } }
        }
    }
    if (new) AskText("New playlist", "Name", "Create", close = { new = false }) { act { app.api.tell("POST", "/music/playlists", body("name" to it)) } }
}

@Composable
fun AlbumsScreen(genre: String) = Page(genre) { pad -> Box(Modifier.padding(pad)) { Albums(genre) } }

@Composable
private fun Albums(genre: String?) {
    val params = arrayOf<Pair<String, Any?>>("sort" to "title", "genre" to genre, "limit" to 60)
    Ready(load<Page<Album>>("/music/albums", *params)) { first ->
        val pages = paged(first)
        if (pages.items.isEmpty()) Empty("There is no music yet")
        else LazyVerticalGrid(GridCells.Adaptive(140.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(pages.items, { it.id }) { AlbumTile(it) }
            if (pages.next != null) item(span = { GridItemSpan(maxLineSpan) }) { More { pages.more("/music/albums", *params) } }
        }
    }
}

/** Cover, name and buttons at the top of an album, an artist or a list. */
@Composable
private fun Front(title: String, detail: String, image: String?, tracks: List<Track>, circle: Boolean = false) {
    var adding by remember { mutableStateOf(false) }
    val nav = LocalNavigator.current
    Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
        Art(image, title, Modifier.size(200.dp), if (circle) CircleShape else RoundedCornerShape(16.dp))
        Text(title, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        if (detail.isNotEmpty()) Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        if (tracks.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Button({ app.music.play(tracks) }) { Icon(Icons.Rounded.PlayArrow, null); Gap(4.dp); Text("Play") }
            FilledTonalButton({ app.music.play(tracks, shuffled = true) }) { Icon(Icons.Rounded.Shuffle, null); Gap(4.dp); Text("Shuffle") }
            MoreMenu(songChoices(tracks, nav) { adding = true }.take(4))
        }
    }
    if (adding) AddToPlaylist(tracks.map { it.id }) { adding = false }
}

@Composable
fun AlbumScreen(id: Long) {
    val nav = LocalNavigator.current
    val state = load<AlbumDetail>("/music/albums/$id")
    Page(state.data?.title.orEmpty()) { pad ->
        Ready(state, Modifier.padding(pad)) { a ->
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Front(a.title, listOfNotNull(a.year.takeIf { it > 0 }?.toString(), a.genre, plural(a.tracks.size, "song"), length(a.tracks.sumOf { it.durationMs })).joinToString(" · "), app.api.artwork(a.cover), a.tracks) }
                item { TextButton({ nav.go("artist/${a.artistId}") }, Modifier.padding(horizontal = 8.dp)) { Text(a.artist) } }
                val discs = a.tracks.map { it.discNo }.distinct().size > 1
                itemsIndexed(a.tracks, { _, t -> t.id }) { i, t ->
                    if (discs && (i == 0 || a.tracks[i - 1].discNo != t.discNo)) Heading("Disc ${t.discNo}")
                    TrackRow(t, a.tracks, i, t.trackNo)
                }
            }
        }
    }
}

@Composable
fun ArtistScreen(id: Long) {
    val state = load<ArtistDetail>("/music/artists/$id")
    Page(state.data?.name.orEmpty()) { pad ->
        Ready(state, Modifier.padding(pad)) { a ->
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Front(a.name, plural(a.albums.size, "album"), app.api.artwork(a.image ?: a.albums.firstOrNull()?.cover), a.tracks, circle = true) }
                item { Shelf("Albums", a.albums, 140.dp, { it.id }) { x, m -> AlbumTile(x.copy(artist = if (x.year > 0) "${x.year}" else ""), m) } }
                a.bio?.takeIf { it.isNotBlank() }?.let { text -> item { var whole by remember { mutableStateOf(false) }; Text(text, Modifier.pressed { whole = !whole }.padding(16.dp), maxLines = if (whole) Int.MAX_VALUE else 4, overflow = TextOverflow.Ellipsis) } }
                item { Heading("Songs") }
                itemsIndexed(a.tracks, { _, t -> t.id }) { i, t -> TrackRow(t, a.tracks, i) }
            }
        }
    }
}

@Composable
fun MixScreen(id: String) {
    val state = load<MixDetail>("/music/mixes/${android.net.Uri.encode(id)}")
    Page(state.data?.name.orEmpty()) { pad ->
        Ready(state, Modifier.padding(pad)) { m ->
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Front(m.name, plural(m.tracks.size, "song"), app.api.artwork(m.tracks.firstOrNull { it.cover != null }?.cover), m.tracks) }
                itemsIndexed(m.tracks, { _, t -> t.id }) { i, t -> TrackRow(t, m.tracks, i) }
            }
        }
    }
}

@Composable
fun PlaylistScreen(id: Long) {
    val nav = LocalNavigator.current
    val state = load<PlaylistDetail>("/music/playlists/$id")
    val own = load<List<Playlist>>("/music/playlists").data?.find { it.id == id }?.favorites != true
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    Page(state.data?.name.orEmpty(), actions = {
        // The one of favorites is made by the server.
        if (own) MoreMenu(listOf(Choice("Rename", Icons.Rounded.Edit) { renaming = true }, Choice("Delete playlist", Icons.Rounded.Delete, true) { deleting = true }))
    }) { pad ->
        Ready(state, Modifier.padding(pad)) { p ->
            fun set(tracks: List<Track>) {
                state.data = p.copy(tracks = tracks)
                act { app.api.tell("PUT", "/music/playlists/$id/items", body("tracks" to tracks.map { it.id })) }
            }
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Front(p.name, listOf(plural(p.tracks.size, "song"), length(p.tracks.sumOf { it.durationMs })).joinToString(" · "), app.api.artwork(p.tracks.firstOrNull { it.cover != null }?.cover), p.tracks) }
                if (p.tracks.isEmpty()) item { Empty("Add songs with the menu of each one", Modifier.height(200.dp)) }
                itemsIndexed(p.tracks) { i, t ->
                    TrackRow(t, p.tracks, i, extra = buildList {
                        if (i > 0) add(Choice("Move up", Icons.Rounded.ArrowUpward) { set(p.tracks.toMutableList().apply { add(i - 1, removeAt(i)) }) })
                        if (i < p.tracks.lastIndex) add(Choice("Move down", Icons.Rounded.ArrowDownward) { set(p.tracks.toMutableList().apply { add(i + 1, removeAt(i)) }) })
                        add(Choice("Remove from the playlist", Icons.Rounded.PlaylistRemove) { set(p.tracks.filterIndexed { n, _ -> n != i }) })
                    })
                }
            }
        }
    }
    if (renaming) AskText("Rename", "Name", "Save", state.data?.name.orEmpty(), { renaming = false }) { act { app.api.tell("PATCH", "/music/playlists/$id", body("name" to it)) } }
    if (deleting) Confirm("Delete the playlist?", "Its songs stay in your library.", "Delete", { deleting = false }) { act { app.api.tell("DELETE", "/music/playlists/$id"); nav.back() } }
}

@Composable
fun RadioScreen() = Page("Radio") { pad -> Box(Modifier.padding(pad)) { Stations() } }

@Composable
private fun Stations() {
    var editing by remember { mutableStateOf<Radio?>(null) }
    var deleting by remember { mutableStateOf<Radio?>(null) }
    Ready(load<List<Radio>>("/music/radios")) { radios ->
        LazyVerticalGrid(GridCells.Adaptive(108.dp), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(radios, { it.id }) { r ->
                var menu by remember { mutableStateOf(false) }
                val on = app.music.track?.id == -r.id
                Tile(r.name, if (on) "On air" else r.genre, app.api.artwork(r.image), onLong = { menu = true }, badge = {
                    if (on && app.music.playing) Icon(Icons.Rounded.GraphicEq, "Playing", Modifier.align(Alignment.Center).size(48.dp), tint = Color.White)
                    Choices(menu, listOf(Choice("Edit", Icons.Rounded.Edit) { editing = r }, Choice("Remove", Icons.Rounded.Delete, true) { deleting = r })) { menu = false }
                }) { if (on) app.music.toggle() else app.music.play(radios.map(Radio::track), radios.indexOf(r)) }
            }
            item { Column(Modifier.pressed { editing = Radio() }) { Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), Alignment.Center) { Icon(Icons.Rounded.Add, null, Modifier.size(36.dp)) }; Text("Add a station", Modifier.padding(6.dp), style = MaterialTheme.typography.bodyMedium) } }
        }
    }
    editing?.let { r ->
        var name by remember { mutableStateOf(r.name) }
        var url by remember { mutableStateOf(r.url) }
        var genre by remember { mutableStateOf(r.genre.orEmpty()) }
        AlertDialog({ editing = null }, {
            TextButton({
                editing = null
                val b = body("name" to name.trim(), "url" to url.trim(), "genre" to genre.trim().ifEmpty { null })
                act { if (r.id == 0L) app.api.tell("POST", "/music/radios", b) else app.api.tell("PUT", "/music/radios/${r.id}", b) }
            }, enabled = name.isNotBlank() && url.isNotBlank()) { Text("Save") }
        }, dismissButton = { TextButton({ editing = null }) { Text("Cancel") } }, title = { Text(if (r.id == 0L) "Add a station" else "Edit the station") }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true)
                OutlinedTextField(url, { url = it }, label = { Text("Address of the stream") }, singleLine = true)
                OutlinedTextField(genre, { genre = it }, label = { Text("Genre") }, singleLine = true)
            }
        })
    }
    deleting?.let { r -> Confirm("Remove ${r.name}?", "You can add it again with its address.", "Remove", { deleting = null }) { act { app.api.tell("DELETE", "/music/radios/${r.id}") } } }
}
