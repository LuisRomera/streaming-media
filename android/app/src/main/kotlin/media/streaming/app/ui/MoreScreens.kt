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
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardOptions
import androidx.core.content.edit
import androidx.lifecycle.compose.LifecycleResumeEffect
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.encodeToJsonElement
import media.streaming.app.BuildConfig
import media.streaming.app.core.Vpn
import media.streaming.app.offline.Backup
import media.streaming.app.offline.Destination
import media.streaming.app.offline.DeviceFolder
import media.streaming.app.offline.Kind
import media.streaming.app.offline.Source
import media.streaming.app.offline.Uploader
import media.streaming.app.offline.sourceOf

@Composable
private fun Line(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, detail: String? = null, danger: Boolean = false, run: () -> Unit) {
    val color = if (danger) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
    ListItem({ Text(title, color = color) }, Modifier.pressed(run), supportingContent = detail?.let { { Text(it) } }, leadingContent = { Icon(icon, null, tint = if (danger) color else MaterialTheme.colorScheme.primary) })
}
@Composable
private fun Switched(title: String, detail: String?, on: Boolean, enabled: Boolean = true, set: (Boolean) -> Unit) = ListItem(
    { Text(title) }, if (enabled) Modifier.pressed { set(!on) } else Modifier, supportingContent = detail?.let { { Text(it) } }, trailingContent = { Switch(on, set, enabled = enabled) },
)

@Composable
fun MoreScreen() {
    val nav = LocalNavigator.current
    val context = LocalContext.current
    val server by app.session.server.collectAsState()
    val system = load<SystemInfo>("/system")
    var leaving by remember { mutableStateOf(false) }
    var changing by remember { mutableStateOf(false) }
    Page("More", back = false) { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState())) {
            Line("Upload files", Icons.Rounded.Upload, "Photos, videos, music, movies and shows") { nav.go("upload") }
            Line("Photo backup", Icons.Rounded.CloudUpload, "Copies the photos of this device to your server") { nav.go("backup") }
            Line("Downloads", Icons.Rounded.Download, "To watch and listen without a connection") { nav.go("downloads") }
            Line("Trash", Icons.Rounded.Delete, "What was deleted in the last days") { nav.go("trash") }
            Line("Open the web page", Icons.Rounded.Language, "Libraries, files, duplicates, map and settings") {
                runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, Uri.parse(app.session.using))) }.onFailure { say("There is no browser") }
            }
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            ListItem({ Text(server?.url?.substringAfter("://").orEmpty()) }, supportingContent = {
                Text(listOfNotNull(system.data?.version?.takeIf { it.isNotEmpty() }?.let { "Server $it" }, "app ${BuildConfig.VERSION_NAME}").joinToString(" · ").replaceFirstChar { it.uppercase() })
            }, leadingContent = { Icon(Icons.Rounded.Dns, null, tint = MaterialTheme.colorScheme.primary) })
            Line("Away from home", Icons.Rounded.VpnLock, server?.away?.let { if (app.session.using == it) "$it · in use now" else it } ?: "Add its Tailscale address to use it anywhere") { changing = true }
            Line("VPN", Icons.Rounded.Shield, "Connect Tailscale and choose an exit node") { nav.go("vpn") }
            Line("Sign out", Icons.AutoMirrored.Rounded.Logout, danger = true) { leaving = true }
        }
    }
    if (changing) AwayDialog(server?.away ?: system.data?.remoteUrl.orEmpty(), server?.away != null) { changing = false }
    if (leaving) Confirm("Sign out?", "Your downloads stay in this device. The photo backup stops.", "Sign out", { leaving = false }) { app.signOut() }
}

/** To connect it, also before there is a server. Its application signs in with Google, Apple, Microsoft or GitHub. */
@Composable
fun TailscaleButton() {
    val context = LocalContext.current
    var inside by remember { mutableStateOf(app.vpn.installed) }
    LifecycleResumeEffect(Unit) { inside = app.vpn.installed; onPauseOrDispose { } }
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        OutlinedButton({
            fun open(address: String) = context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, Uri.parse(address)))
            runCatching { if (inside) context.startActivity(VpnActivity.intent(context, null)) else open("market://details?id=${Vpn.PACKAGE}") }
                .recoverCatching { open("https://tailscale.com/download") }.onFailure { say("There is no browser") }
        }) { Text(if (inside) "Connect Tailscale" else "Get Tailscale") }
        Text("Sign in there with Google, Apple, Microsoft or GitHub, with the same account as in the server", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}

/** The other address of the server. It is checked before keeping it, though it may only work from outside. */
@Composable
private fun AwayDialog(first: String, saved: Boolean, close: () -> Unit) {
    var text by remember { mutableStateOf(first) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    AlertDialog(close, {
        TextButton({
            busy = true
            scope.launch {
                try {
                    app.session.setAway(app.api.find(text))
                    say("This device will use it when it isn't at home")
                    close()
                } catch (e: ApiException) {
                    error = e.readable()
                }
                busy = false
            }
        }, enabled = text.isNotBlank() && !busy) { Text(if (busy) "Checking…" else "Save") }
    }, dismissButton = {
        if (saved) TextButton({ app.session.setAway(null); close() }) { Text("Remove") }
        TextButton(close) { Text("Cancel") }
    }, title = { Text("Away from home") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("With Tailscale in the server and in this device, both signed in to the same account, they are in the same network wherever you are. Write the address that Tailscale gives to the server.")
            TailscaleButton()
            OutlinedTextField(text, { text = it; error = null }, Modifier.fillMaxWidth(), label = { Text("Address") }, placeholder = { Text("100.101.102.103") }, singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri))
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    })
}

@Composable
fun DownloadsScreen() {
    val context = LocalContext.current
    val all by app.downloads.all.collectAsState()
    val settings = remember { context.getSharedPreferences("settings", Context.MODE_PRIVATE) }
    var wifi by remember { mutableStateOf(settings.getBoolean("downloads_wifi", false)) }
    var clearing by remember { mutableStateOf(false) }
    val songs = all.filter { it.kind == Kind.Song && it.done }.mapNotNull { it.track }
    Page("Downloads", actions = {
        MoreMenu(listOf(
            Choice(if (wifi) "Use mobile data too" else "Only with Wi-Fi", Icons.Rounded.Wifi) { wifi = !wifi; settings.edit { putBoolean("downloads_wifi", wifi) }; if (all.any { !it.done }) app.downloads.start() },
            Choice("Remove all", Icons.Rounded.Delete, true) { clearing = true },
        ))
    }) { pad ->
        if (all.isEmpty()) return@Page Empty("Movies, episodes, songs and photos that you download appear here, and can be opened without a connection.", Modifier.padding(pad))
        LazyColumn(Modifier.padding(pad)) {
            item { Text("${bytes(all.sumOf { if (it.done) it.size else it.got })} in this device", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (all.any { it.error != null }) item { Button({ app.downloads.retry() }, Modifier.padding(horizontal = 16.dp)) { Text("Try again those that failed") } }
            items(all.asReversed(), { it.id }) { d ->
                ListItem(
                    { Text(d.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    Modifier.pressed {
                        if (d.done) when (d.kind) {
                            Kind.Video -> VideoActivity.play(context, d.id)
                            Kind.Song -> app.music.play(songs, songs.indexOfFirst { it.id == d.id }.coerceAtLeast(0))
                            Kind.Photo -> openFile(context, d.id, d.name)
                        }
                    },
                    supportingContent = {
                        if (!d.done && d.error == null && d.size > 0 && d.got > 0) LinearProgressIndicator({ d.got.toFloat() / d.size }, Modifier.fillMaxWidth().padding(vertical = 6.dp))
                        Text(d.error ?: listOf(d.detail, if (d.done) bytes(d.size) else if (d.got > 0) "${bytes(d.got)} of ${bytes(d.size)}" else "Waiting").filter { it.isNotEmpty() }.joinToString(" · "), color = if (d.error != null) MaterialTheme.colorScheme.error else Color.Unspecified)
                    },
                    leadingContent = { Art(app.api.artwork(d.image) ?: if (d.kind != Kind.Song) app.api.thumb(d.id) else null, d.name, Modifier.size(48.dp)) },
                    trailingContent = { IconButton({ app.downloads.remove(listOf(d.id)) }) { Icon(Icons.Rounded.Close, "Remove") } },
                )
            }
        }
    }
    if (clearing) Confirm("Remove all the downloads?", "Only from this device: they stay on the server.", "Remove", { clearing = false }) { app.downloads.remove(all.map { it.id }) }
}
private fun openFile(context: Context, id: Long, name: String) {
    val file = app.downloads.local(id) ?: return
    val uri = androidx.core.content.FileProvider.getUriForFile(context, "media.streaming.app.files", file, name)
    val type = android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.').lowercase()) ?: "image/*"
    runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)) }
        .onFailure { say("There is no application to open it") }
}

@Composable
fun TrashScreen() {
    val state = load<Trash>("/trash")
    var chosen by remember { mutableStateOf<TrashItem?>(null) }
    var erasing by remember { mutableStateOf<List<TrashItem>?>(null) }
    fun send(what: String, items: List<TrashItem>, done: String) = act(done) {
        val r = app.api.send<kotlinx.serialization.json.JsonObject>("POST", "/trash/$what", body("ids" to items.map { it.id }), seconds = 600)
        val failed = r["failed"] as? JsonArray
        if (!failed.isNullOrEmpty()) throw ApiException(-1, json.decodeFromJsonElement(Failed.serializer(), failed.first()).error)
    }
    Page("Trash", actions = { state.data?.items?.takeIf { it.isNotEmpty() }?.let { all -> TextButton({ erasing = all }) { Text("Empty") } } }) { pad ->
        Ready(state, Modifier.padding(pad)) { t ->
            if (t.items.isEmpty()) Empty("The trash is empty") else LazyColumn {
                item { Text("${bytes(t.size)}. Everything is erased for good after ${t.days} days.", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                items(t.items, { it.id }) { i ->
                    ListItem({ Text(i.name, maxLines = 1, overflow = TextOverflow.Ellipsis) }, Modifier.pressed { chosen = i }, supportingContent = { Text("${bytes(i.size)} · ${i.dir}", maxLines = 1, overflow = TextOverflow.StartEllipsis) }, trailingContent = {
                        MoreMenu(listOf(Choice("Restore", Icons.Rounded.RestoreFromTrash) { send("restore", listOf(i), "Restored") }, Choice("Erase for good", Icons.Rounded.DeleteForever, true) { erasing = listOf(i) }))
                    })
                }
            }
        }
    }
    chosen?.let { i -> AlertDialog({ chosen = null }, { TextButton({ chosen = null; send("restore", listOf(i), "Restored") }) { Text("Restore") } }, dismissButton = { TextButton({ chosen = null }) { Text("Close") } }, title = { Text(i.name) }, text = { Text("It was in ${i.dir}\nDeleted on ${moment(i.deletedAt)}") }) }
    erasing?.let { list -> Confirm("Erase ${plural(list.size, "file")} for good?", "They can't be recovered.", "Erase", { erasing = null }) { send("erase", list, "Erased") } }
}

// Folders of the server ------------------------------------------------------

@Composable
fun FolderPicker(close: () -> Unit, choose: (String) -> Unit) {
    val roots = load<List<FileRoot>>("/fs/roots")
    var path by remember { mutableStateOf<String?>(null) }
    val listing = load<FileListing>(path?.let { "/fs/list" }, "path" to path)
    var new by remember { mutableStateOf(false) }
    if (new) return AskText("New folder", "Name", "Create", close = { new = false }) { name -> act { app.api.tell("POST", "/fs/mkdir", body("dir" to path, "name" to name)); path = "${path!!.trimEnd('/')}/$name" } }
    AlertDialog(
        close, { TextButton({ path?.let(choose) }, enabled = path != null && listing.data?.writable == true) { Text("Use this folder") } }, dismissButton = { TextButton(close) { Text("Cancel") } },
        title = { Text(path?.substringAfterLast('/') ?: "Folder of the server") },
        text = {
            LazyColumn(Modifier.heightIn(min = 200.dp)) {
                val p = path
                if (p == null) {
                    if (roots.error != null) item { Text(roots.error!!, color = MaterialTheme.colorScheme.error) }
                    items(roots.data.orEmpty(), { it.path }) { r -> FolderLine(r.name, if (r.writable) r.free?.let { "${bytes(it)} free" } else "Read only") { path = r.path } }
                } else {
                    item { FolderLine("Back", null, Icons.AutoMirrored.Rounded.ArrowBack) { path = if (roots.data.orEmpty().any { it.path == p }) null else listing.data?.parent } }
                    if (listing.data?.writable == false) item { Text("Nothing can be written here", Modifier.padding(12.dp), color = MaterialTheme.colorScheme.error) }
                    listing.error?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
                    items(listing.data?.entries.orEmpty().filter { it.isDir }, { it.path }) { d -> FolderLine(d.name, null) { path = d.path } }
                    if (listing.data?.writable == true) item { FolderLine("New folder…", null, Icons.Rounded.CreateNewFolder) { new = true } }
                }
            }
        },
    )
}
@Composable
private fun FolderLine(name: String, detail: String?, icon: androidx.compose.ui.graphics.vector.ImageVector = Icons.Rounded.Folder, open: () -> Unit) =
    Row(Modifier.fillMaxWidth().pressed(open).padding(12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
        Column { Text(name); detail?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) } }
    }

// Photo backup ---------------------------------------------------------------

@Composable
fun BackupScreen() {
    val s by app.backup.settings.collectAsState()
    val status by app.backup.status.collectAsState()
    var picking by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf(false) }
    var folders by remember { mutableStateOf<List<DeviceFolder>?>(null) }
    val scope = rememberCoroutineScope()
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (app.backup.allowed()) app.backup.set(app.backup.settings.value.copy(on = true)) else say("Allow the photos in the settings of Android")
    }
    fun change(to: (Destination) -> Destination) { s.to?.let { app.backup.set(s.copy(to = to(it))) } }
    Page("Photo backup") { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState())) {
            Switched("Copy the photos of this device", if (s.to == null) "First choose where they go" else "Also with the application closed", s.on, s.to != null) { on -> if (on) ask.launch(Backup.permissions().toTypedArray()) else app.backup.set(s.copy(on = false)) }
            if (s.on) Column(Modifier.padding(16.dp), Arrangement.spacedBy(8.dp)) {
                val left = status.left
                Text(when {
                    status.running && left != null -> "${plural(left, "photo")} left" + (status.name?.let { " · $it" } ?: "")
                    status.running -> "Looking for new photos…"
                    left == 0 && status.failed == 0 -> "Everything is copied"
                    left == null -> if (s.wifi) "Waiting for Wi-Fi" else "Waiting for a connection"
                    else -> "It will go on later"
                })
                if (status.running) LinearProgressIndicator(Modifier.fillMaxWidth())
                status.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                if (!status.running) OutlinedButton({ app.backup.schedule() }) { Text("Copy now") }
            }
            HorizontalDivider()
            ListItem({ Text("Folder of the server") }, Modifier.pressed { picking = true }, supportingContent = { Text(s.to?.folder ?: "Choose…") }, leadingContent = { Icon(Icons.Rounded.Folder, null) })
            s.to?.let { to ->
                ListItem({ Text("Folder inside it") }, Modifier.pressed { naming = true }, supportingContent = { Text(to.subfolder.ifEmpty { "None" }) }, leadingContent = { Icon(Icons.Rounded.CreateNewFolder, null) })
                Switched("By year and month", "Folders such as 2026/12", to.byMonth) { on -> change { it.copy(byMonth = on) } }
                Switched("Replace those that exist", if (to.replaces) "Files with the same name are written again" else "Those already there are skipped", to.replaces) { on -> change { it.copy(replaces = on) } }
            }
            Switched("Videos too", null, s.videos) { app.backup.set(s.copy(videos = it)) }
            Switched("Only with Wi-Fi", null, s.wifi) { app.backup.set(s.copy(wifi = it)) }
            ListItem({ Text("What to copy") }, Modifier.pressed {
                if (app.backup.allowed()) scope.launch { folders = app.backup.folders() } else say("Turn it on first, to allow the photos")
            }, supportingContent = { Text(s.folders?.let { plural(it.size, "folder") } ?: "The photos of the camera") }, leadingContent = { Icon(Icons.Rounded.PhotoLibrary, null) })
            Text("Nothing is ever deleted: neither here, nor on the server. What you delete on the server isn't copied again.", Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (picking) FolderPicker({ picking = false }) { path -> picking = false; app.backup.set(s.copy(to = (s.to ?: Destination(path, android.os.Build.MODEL)).copy(folder = path))) }
    if (naming) AskText("Folder inside it", "Name", "Save", s.to?.subfolder.orEmpty(), { naming = false }) { name -> change { it.copy(subfolder = name) } }
    folders?.let { list ->
        var on by remember { mutableStateOf(s.folders ?: list.filter { it.camera }.map { it.id }.toSet()) }
        AlertDialog({ folders = null }, { TextButton({ folders = null; app.backup.set(s.copy(folders = on)) }, enabled = on.isNotEmpty()) { Text("Save") } }, dismissButton = { TextButton({ folders = null }) { Text("Cancel") } }, title = { Text("What to copy") }, text = {
            LazyColumn {
                items(list, { it.id }) { f ->
                    Row(Modifier.fillMaxWidth().pressed { on = if (f.id in on) on - f.id else on + f.id }, verticalAlignment = Alignment.CenterVertically) { Checkbox(f.id in on, null, Modifier.padding(12.dp)); Text(f.name, Modifier.weight(1f)); Text("${f.count}", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
            }
        })
    }
}

// Upload by hand -------------------------------------------------------------

class Sending(val source: Source) {
    var plan by mutableStateOf<UploadPlan?>(null)
    var details by mutableStateOf<UploadDetails?>(null)
    var sent by mutableLongStateOf(0)
    var done by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
}

/** It goes on if its screen is closed, while the application lives. */
object Uploads {
    /** Files that came from another application. */
    var chosen: List<Uri> = emptyList()
    var list by mutableStateOf<List<Sending>>(emptyList())
    var place by mutableStateOf<UploadPlace?>(null)
    var running by mutableStateOf(false)
    private var job: Job? = null

    suspend fun plan() {
        val p = place ?: return
        val waiting = list.filter { !it.done }
        if (waiting.isEmpty()) return
        val files = JsonArray(waiting.map { json.encodeToJsonElement(UploadCandidate(it.source.name, it.source.size, it.details)) })
        val plans = app.api.send<UploadPlans>("POST", "/uploads/plan", body("library_id" to p.libraryId, "folder" to p.folder, "sub" to "", "files" to files)).files
        waiting.zip(plans).forEach { (s, plan) -> s.plan = plan }
    }
    fun start() {
        val p = place ?: return
        if (running) return
        running = true
        job = app.scope.launch {
            try {
                for (s in list) {
                    val path = s.plan?.path ?: continue
                    if (s.done || s.plan?.exists == true) continue
                    s.error = null
                    try {
                        Uploader(app.api).send(s.source, p.folder, path) { s.sent = it }
                        s.done = true
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        s.error = e.readable()
                        if ((e as? ApiException)?.offline == true) break
                    }
                }
                val n = list.count { it.done }
                if (n > 0) {
                    say("${plural(n, "file")} uploaded. They appear in a moment.")
                    app.changed()
                }
            } finally {
                running = false
            }
        }
    }
    fun cancel() { job?.cancel() }
}

@Composable
fun UploadScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val places = load<List<UploadPlace>>("/uploads/places")
    var problem by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf<Sending?>(null) }
    fun plan() = scope.launch { try { problem = null; Uploads.plan() } catch (e: ApiException) { problem = e.readable() } }
    fun add(uris: List<Uri>) {
        if (uris.isEmpty()) return
        scope.launch {
            val new = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { uris.mapNotNull { runCatching { sourceOf(context, it) }.getOrNull() } }
            if (new.size < uris.size) say("${uris.size - new.size} can't be read")
            Uploads.list = Uploads.list.filter { !it.done } + new.map(::Sending)
            plan()
        }
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { add(it) }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { add(it) }
    LaunchedEffect(Unit) { Uploads.chosen.let { Uploads.chosen = emptyList(); add(it) } }
    LaunchedEffect(places.data) {
        val list = places.data.orEmpty().filter { it.writable }
        if (Uploads.place == null) Uploads.place = list.firstOrNull { it.kind == "photos" } ?: list.firstOrNull()
        plan()
    }

    Page("Upload files") { pad ->
        Ready(places, Modifier.padding(pad)) { all ->
            val writable = all.filter { it.writable }
            if (writable.isEmpty()) return@Ready Empty(if (all.isEmpty()) "Add a library first, from the web page of your server." else "The server can't write in the folders of your libraries. See “Uploading files” in its README.")
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                item {
                    Heading("Where")
                    FlowRow(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp)) { for (p in writable) FilterChip(Uploads.place?.folder == p.folder && Uploads.place?.libraryId == p.libraryId, { Uploads.place = p; plan() }, { Text(p.label) }, enabled = !Uploads.running) }
                    Heading("What")
                    Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(10.dp)) {
                        OutlinedButton({ photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) }, enabled = !Uploads.running) { Icon(Icons.Rounded.PhotoLibrary, null); Gap(6.dp); Text("Photos") }
                        OutlinedButton({ files.launch(arrayOf("*/*")) }, enabled = !Uploads.running) { Icon(Icons.Rounded.Folder, null); Gap(6.dp); Text("Files") }
                    }
                    problem?.let { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error) }
                }
                items(Uploads.list) { s ->
                    val plan = s.plan
                    ListItem({ Text(s.source.name, maxLines = 1, overflow = TextOverflow.Ellipsis) }, supportingContent = {
                        Column {
                            val text = s.error ?: when {
                                s.done -> "Uploaded"
                                plan == null -> "…"
                                plan.error != null -> plan.error
                                plan.exists -> "It is already there"
                                else -> plan.path.orEmpty()
                            }
                            Text(text, color = if (s.error != null || plan?.error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                            plan?.note?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                            if (!s.done && s.sent > 0) LinearProgressIndicator({ s.sent.toFloat() / maxOf(s.source.size, 1) }, Modifier.fillMaxWidth().padding(top = 6.dp))
                        }
                    }, trailingContent = {
                        if (s.done) Icon(Icons.Rounded.CheckCircle, "Uploaded", tint = MaterialTheme.colorScheme.primary)
                        else if (!Uploads.running) Row {
                            if (plan?.media == "video" && Uploads.place?.kind != "photos") IconButton({ editing = s }) { Icon(Icons.Rounded.Edit, "Correct its name") }
                            IconButton({ Uploads.list -= s; plan() }) { Icon(Icons.Rounded.Close, "Remove") }
                        }
                    })
                }
                val ready = Uploads.list.filter { !it.done && it.plan?.path != null && it.plan?.exists != true }
                if (Uploads.running) item { OutlinedButton({ Uploads.cancel() }, Modifier.padding(16.dp)) { Text("Stop") } }
                else if (ready.isNotEmpty()) item { Button({ Uploads.start() }, Modifier.fillMaxWidth().padding(16.dp)) { Text("Upload ${plural(ready.size, "file")} (${bytes(ready.sumOf { it.source.size })})") } }
            }
        }
    }
    editing?.let { s ->
        val p = s.plan!!
        var title by remember { mutableStateOf(p.title) }
        var year by remember { mutableStateOf(p.year?.toString().orEmpty()) }
        var season by remember { mutableStateOf(p.season?.toString().orEmpty()) }
        var episode by remember { mutableStateOf(p.episode.orEmpty()) }
        val number = KeyboardOptions(keyboardType = KeyboardType.Number)
        AlertDialog({ editing = null }, { TextButton({ s.details = UploadDetails(title.trim(), year.toIntOrNull(), season.toIntOrNull(), episode.trim().ifEmpty { null }); editing = null; plan() }, enabled = title.isNotBlank()) { Text("Save") } }, dismissButton = { TextButton({ editing = null }) { Text("Cancel") } }, title = { Text("What is it?") }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(title, { title = it }, label = { Text("Title") }, singleLine = true)
                OutlinedTextField(year, { year = it }, label = { Text("Year") }, singleLine = true, keyboardOptions = number)
                if (p.episodic) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(season, { season = it }, Modifier.weight(1f), label = { Text("Season") }, singleLine = true, keyboardOptions = number)
                    OutlinedTextField(episode, { episode = it }, Modifier.weight(1f), label = { Text("Episode") }, singleLine = true)
                }
            }
        })
    }
}
