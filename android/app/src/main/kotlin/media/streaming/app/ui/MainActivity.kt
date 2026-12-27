package media.streaming.app.ui

import android.app.SearchManager
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.Menu
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffoldDefaults
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteType
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavGraphBuilder
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import media.streaming.app.app
import kotlinx.coroutines.launch
import media.streaming.app.core.Category
import media.streaming.app.core.MusicHistory
import media.streaming.app.core.SearchResults
import media.streaming.app.core.SystemInfo

class MainActivity : ComponentActivity() {
    private var wantsPlayer by mutableStateOf(false)
    /** Files that another application shares with this one. */
    private var shared by mutableStateOf<List<Uri>>(emptyList())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) take(intent)
        setContent {
            Theme {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    val server by app.session.server.collectAsState()
                    if (server?.token == null) ConnectScreen(server?.url)
                    else Shell(wantsPlayer, { wantsPlayer = false }, shared, { shared = emptyList() })
                }
            }
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        take(intent)
    }
    private fun take(intent: Intent) {
        wantsPlayer = intent.getBooleanExtra(PLAYER, false)
        if (intent.action == MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH) {
            val text = intent.getStringExtra(SearchManager.QUERY).orEmpty()
            act {
                val found = if (text.isBlank()) app.api.get<MusicHistory>("/music/history").recent else app.api.get<SearchResults>("/search", "q" to text).tracks
                if (found.isEmpty()) say("There is no music called “$text”") else app.music.play(found)
            }
        }
        shared = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(androidx.core.content.IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> androidx.core.content.IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
    }
    companion object {
        const val PLAYER = "player"
    }
}

private enum class Tab(val route: String, val label: String, val icon: ImageVector) {
    Home("home", "Home", Icons.Rounded.Home), Videos("videos", "Videos", Icons.Rounded.Movie),
    Music("music", "Music", Icons.Rounded.MusicNote), Photos("photos", "Photos", Icons.Rounded.PhotoLibrary), More("more", "More", Icons.Rounded.Menu),
}

@Composable
private fun Shell(wantsPlayer: Boolean, playerShown: () -> Unit, shared: List<Uri>, sharedTaken: () -> Unit) {
    val controller = rememberNavController()
    val entry by controller.currentBackStackEntryAsState()
    var player by rememberSaveable { mutableStateOf(false) }
    var tab by rememberSaveable { mutableStateOf(Tab.Home) }
    val snack = remember { SnackbarHostState() }
    val nav = remember(controller) { Navigator({ controller.navigate(it) }, { controller.popBackStack() }, { player = true }) }

    LaunchedEffect(Unit) { messages.collect { snack.currentSnackbarData?.dismiss(); snack.showSnackbar(it) } }
    LaunchedEffect(Unit) {
        launch {
            // The server knows its address in Tailscale: nobody has to write it.
            val remote = runCatching { app.api.get<SystemInfo>("/system").remoteUrl }.getOrNull()
            if (remote != null && app.session.server.value?.away == null) app.session.setAway(remote)
        }
        app.favorites.load()
        runCatching { app.music.connect() }
    }
    LifecycleResumeEffect(Unit) {
        app.progress.send()
        app.plays.send()
        app.backup.schedule()
        onPauseOrDispose { }
    }
    LaunchedEffect(wantsPlayer) { if (wantsPlayer) { player = true; playerShown() } }
    LaunchedEffect(shared) {
        if (shared.isNotEmpty()) {
            Uploads.chosen = shared
            sharedTaken()
            controller.navigate("upload")
        }
    }

    CompositionLocalProvider(LocalNavigator provides nav) {
        Box {
            // Photos and videos want the whole screen.
            val route = entry?.destination?.route.orEmpty()
            val full = route.startsWith("viewer")
            val host: @Composable () -> Unit = {
                NavHost(controller, Tab.Home.route, enterTransition = { fadeIn() }, exitTransition = { fadeOut() }) { screens() }
            }
            NavigationSuiteScaffold(
                layoutType = if (full) NavigationSuiteType.None else NavigationSuiteScaffoldDefaults.navigationSuiteType(currentWindowAdaptiveInfo()),
                navigationSuiteItems = {
                    for (t in Tab.entries) item(
                        selected = tab == t, icon = { Icon(t.icon, null) }, label = { Text(t.label) },
                        onClick = {
                            if (tab == t) controller.popBackStack(t.route, false)
                            else controller.navigate(t.route) {
                                popUpTo(controller.graph.findStartDestination().id) { saveState = true }
                                launchSingleTop = true
                                restoreState = true
                            }
                            tab = t
                        },
                    )
                },
            ) {
                LaunchedEffect(route) { Tab.entries.find { it.route == route }?.let { tab = it } }
                Column(Modifier.fillMaxSize()) {
                    Box(Modifier.weight(1f).then(if (!full && app.music.track != null) Modifier.consumeWindowInsets(WindowInsets.navigationBars) else Modifier)) {
                        host()
                        SnackbarHost(snack, Modifier.align(Alignment.BottomCenter))
                    }
                    if (!full) MiniPlayer { player = true }
                }
            }
            AnimatedVisibility(player && app.music.track != null, enter = slideInVertically { it }, exit = slideOutVertically { it }) {
                BackHandler { player = false }
                NowPlaying { player = false }
            }
            if (player) SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).padding(bottom = 32.dp))
        }
    }
}

private fun NavGraphBuilder.screens() {
    // The values come already decoded.
    fun screen(route: String, content: @Composable ((String) -> String) -> Unit) = composable(route) { e -> content { e.arguments?.getString(it).orEmpty() } }
    screen("home") { HomeScreen() }
    screen("search") { SearchScreen() }
    screen("videos") { VideosScreen(Category.Movies) }
    screen("videos/{category}") { a -> VideosScreen(Category.entries.first { it.key == a("category") }) }
    screen("title/{id}") { TitleScreen(it("id").toLong()) }
    screen("music") { MusicScreen() }
    screen("albums/{genre}") { AlbumsScreen(it("genre")) }
    screen("album/{id}") { AlbumScreen(it("id").toLong()) }
    screen("artist/{id}") { ArtistScreen(it("id").toLong()) }
    screen("playlist/{id}") { PlaylistScreen(it("id").toLong()) }
    screen("mix/{id}") { MixScreen(it("id")) }
    screen("radio") { RadioScreen() }
    screen("photos") { PhotosScreen() }
    screen("photos/{title}/{filter}") { PhotoGridScreen(it("title"), it("filter")) }
    screen("photoAlbums") { PhotoAlbumsScreen() }
    screen("photoFolders/{path}") { PhotoFoldersScreen(it("path")) }
    screen("viewer/{index}/{filter}") { PhotoViewer(it("index").toInt(), it("filter")) }
    screen("more") { MoreScreen() }
    screen("downloads") { DownloadsScreen() }
    screen("backup") { BackupScreen() }
    screen("upload") { UploadScreen() }
    screen("trash") { TrashScreen() }
    screen("vpn") { VpnScreen() }
}
