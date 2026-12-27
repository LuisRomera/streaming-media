package media.streaming.app.core

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import androidx.core.content.edit
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import java.net.InetAddress

@Serializable data class ExitNode(val name: String, val online: Boolean = true)
/** What the server sees. Only the list matters here: the rest is about the server itself. */
@Serializable data class ExitNodes(val nodes: List<ExitNode> = emptyList())

/**
 * The application of Tailscale, which makes the connection and has the account. It takes these orders from
 * any other, but doesn't answer: what it couldn't do, it says in a notification.
 */
class Vpn(private val context: Context) {
    private val saved = context.getSharedPreferences("vpn", Context.MODE_PRIVATE)

    val installed get() = context.packageManager.getLaunchIntentForPackage(PACKAGE) != null

    /** Whether it is connected now, and each change. */
    val connected: Flow<Boolean> = callbackFlow {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val on = mutableSetOf<Network>()
        val watcher = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
                if (link.linkAddresses.any { isTailscale(it.address) }) on += network else on -= network
                trySend(on.isNotEmpty())
            }
            override fun onLost(network: Network) { on -= network; trySend(on.isNotEmpty()) }
        }
        trySend(false)
        manager.registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_VPN).removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_TRUSTED).removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED).build(), watcher,
        )
        awaitClose { manager.unregisterNetworkCallback(watcher) }
    }.distinctUntilChanged()

    /** Returns whether it did. The first time it can't: Tailscale has to be opened to sign in and accept the VPN. */
    suspend fun connect(on: Boolean): Boolean {
        order(if (on) "CONNECT_VPN" else "DISCONNECT_VPN")
        return withTimeoutOrNull(8_000) { connected.first { it == on } } != null
    }

    /** Null to go out to the Internet directly. */
    suspend fun use(node: String?): Boolean {
        if (node != null && withTimeoutOrNull(1000) { connected.first { it } } == null && !connect(true)) return false
        // The rest of the house can still be reached.
        order("USE_EXIT_NODE") { putExtra("exitNode", node.orEmpty()).putExtra("allowLanAccess", true) }
        saved.edit { putString("chosen", node) }
        return true
    }
    /** The last one chosen here. In Tailscale it may have been changed since. */
    val chosen: String? get() = saved.getString("chosen", null)

    /** Kept, to choose one when the server can't be reached, which is when it is needed. */
    var nodes: List<ExitNode>
        get() = saved.getString("nodes", null)?.let { runCatching { json.decodeFromString<List<ExitNode>>(it) }.getOrNull() }.orEmpty()
        set(value) = saved.edit { putString("nodes", json.encodeToString(value)) }

    private fun order(action: String, more: Intent.() -> Unit = {}) =
        context.sendBroadcast(Intent("$PACKAGE.$action").setClassName(PACKAGE, "$PACKAGE.IPNReceiver").apply(more))

    companion object {
        const val PACKAGE = "com.tailscale.ipn"

        /** Its range: 100.64.0.0/10. */
        fun isTailscale(address: InetAddress): Boolean {
            val b = address.address
            return b.size == 4 && b[0].toInt() == 100 && (b[1].toInt() and 0xC0) == 0x40
        }
    }
}
