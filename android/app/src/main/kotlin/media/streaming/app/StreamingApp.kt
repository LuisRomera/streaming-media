package media.streaming.app

import android.app.Application
import android.net.ConnectivityManager
import android.net.Network
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.disk.DiskCache
import coil3.memory.MemoryCache
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.crossfade
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import media.streaming.app.core.Vpn
import media.streaming.app.core.Api
import media.streaming.app.core.Cache
import media.streaming.app.core.Session
import media.streaming.app.offline.Backup
import media.streaming.app.offline.Downloads
import media.streaming.app.offline.Progress
import media.streaming.app.play.Favorites
import media.streaming.app.play.Music
import media.streaming.app.play.Plays
import okio.Path.Companion.toOkioPath

/** There is one while the process lives, so what the whole app shares hangs from it. */
lateinit var app: StreamingApp
    private set

class StreamingApp : Application(), SingletonImageLoader.Factory {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    lateinit var session: Session private set
    lateinit var api: Api private set
    lateinit var cache: Cache private set
    lateinit var downloads: Downloads private set
    lateinit var progress: Progress private set
    lateinit var plays: Plays private set
    lateinit var backup: Backup private set
    val music by lazy { Music(this) }
    val favorites by lazy { Favorites() }
    val vpn by lazy { Vpn(this) }

    /** Grows with each change made from here, so that the screens ask again. */
    val changes = MutableStateFlow(0)
    fun changed() = changes.update { it + 1 }

    override fun onCreate() {
        super.onCreate()
        app = this
        session = Session(this)
        api = Api(session)
        cache = Cache(File(cacheDir, "answers"))
        downloads = Downloads(this)
        progress = Progress(File(filesDir, "progress.json"))
        plays = Plays(File(filesDir, "plays.json"))
        backup = Backup(this)
        scope.launch { cache.trim() }
        // Leaving home, or coming back.
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { scope.launch { api.reconnect() } }
        })
    }

    /** Leaves nothing of the server in the phone, except what was downloaded. */
    fun signOut() {
        val token = session.server.value?.token
        music.stop()
        scope.launch {
            if (!token.isNullOrEmpty()) runCatching { api.tell("POST", "/auth/logout") }
            session.close()
            backup.turnOff()
            cache.clear()
            favorites.clear()
            SingletonImageLoader.get(this@StreamingApp).run {
                memoryCache?.clear()
                diskCache?.clear()
            }
        }
    }

    override fun newImageLoader(context: PlatformContext): ImageLoader = ImageLoader.Builder(context)
        .components { add(OkHttpNetworkFetcherFactory(callFactory = { api.http })) }
        .memoryCache { MemoryCache.Builder().maxSizePercent(context, 0.25).build() }
        .diskCache { DiskCache.Builder().directory(File(cacheDir, "images").toOkioPath()).maxSizeBytes(512L shl 20).build() }
        .crossfade(150)
        .build()
}
