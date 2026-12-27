package media.streaming.app.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import kotlinx.coroutines.launch
import media.streaming.app.app
import media.streaming.app.core.ExitNode
import media.streaming.app.core.ExitNodes
import media.streaming.app.core.Vpn
import media.streaming.app.core.json
import media.streaming.app.core.load

/** Connects Tailscale and chooses its exit node, without leaving the application. */
@Composable
fun VpnScreen() {
    val context = LocalContext.current
    val vpn = app.vpn
    var installed by remember { mutableStateOf(vpn.installed) }
    // Coming back from the store, or from Tailscale.
    LifecycleResumeEffect(Unit) { installed = vpn.installed; onPauseOrDispose { } }
    val on by vpn.connected.collectAsState(false)
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf(vpn.chosen) }
    var typing by remember { mutableStateOf(false) }
    val seen = load<ExitNodes>(if (app.session.server.collectAsState().value?.token != null) "/vpn" else null).data?.nodes
    var nodes by remember { mutableStateOf(vpn.nodes) }
    LaunchedEffect(seen) { if (!seen.isNullOrEmpty()) { vpn.nodes = seen; nodes = seen } }

    fun open() { context.packageManager.getLaunchIntentForPackage(Vpn.PACKAGE)?.let(context::startActivity) }
    fun ask(work: suspend () -> Boolean) {
        busy = true
        scope.launch {
            if (!work()) { say("Tailscale didn't do it. Sign in there and accept its VPN"); open() }
            busy = false
        }
    }
    fun choose(node: String?) = ask { vpn.use(node).also { if (it) chosen = node } }

    Page("VPN") { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState())) {
            if (!installed) {
                Text("Tailscale puts your server and your devices in the same private network wherever they are.", Modifier.padding(16.dp))
                TailscaleButton()
                return@Column
            }
            ListItem(
                { Text("Tailscale") }, if (busy) Modifier else Modifier.pressed { ask { vpn.connect(!on) } },
                supportingContent = { Text(if (busy) "One moment…" else if (on) "Connected" else "Disconnected") },
                leadingContent = { Icon(Icons.Rounded.VpnLock, null, tint = MaterialTheme.colorScheme.primary) },
                trailingContent = { if (busy) CircularProgressIndicator(Modifier.size(28.dp)) else Switch(on, { want -> ask { vpn.connect(want) } }) },
            )
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            Text("Exit node", Modifier.padding(horizontal = 16.dp, vertical = 8.dp), style = MaterialTheme.typography.titleMedium)
            Text("Everything in this device goes out to the Internet through that computer. Your server doesn't need it.", Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            @Composable
            fun Row(name: String?, title: String, detail: String? = null) = ListItem(
                { Text(title) }, if (busy) Modifier else Modifier.pressed { choose(name) }, supportingContent = detail?.let { { Text(it) } },
                leadingContent = { RadioButton(chosen == name, null) },
            )
            Row(null, "None")
            val other = chosen?.takeIf { c -> nodes.none { it.name == c } }
            for (n in nodes + listOfNotNull(other?.let { ExitNode(it) })) Row(n.name, n.name, if (n.online) null else "It was off")
            ListItem({ Text("Another…") }, if (busy) Modifier else Modifier.pressed { typing = true }, leadingContent = { Box(Modifier.size(24.dp), Alignment.Center) { Icon(Icons.Rounded.Add, null) } })
            Text("It shows what was chosen here: Tailscale doesn't tell if it was changed there.", Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(::open, Modifier.padding(horizontal = 8.dp)) { Text("Open Tailscale") }
        }
    }
    if (typing) AskText("Exit node", "Its name in Tailscale", "Use", close = { typing = false }) { choose(it) }
}

/** The same one for televisions, whose interface is a web page. */
class VpnActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // The page has its own session, so it brings the list.
        intent.getStringExtra(NODES)?.let { text -> runCatching { json.decodeFromString<List<ExitNode>>(text) }.getOrNull()?.takeIf { it.isNotEmpty() }?.let { app.vpn.nodes = it } }
        setContent {
            Theme {
                val snack = remember { SnackbarHostState() }
                LaunchedEffect(Unit) { messages.collect { snack.showSnackbar(it) } }
                CompositionLocalProvider(LocalNavigator provides Navigator({}, ::finish, {})) {
                    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                        Box { VpnScreen(); SnackbarHost(snack, Modifier.align(Alignment.BottomCenter)) }
                    }
                }
            }
        }
    }
    companion object {
        private const val NODES = "nodes"
        fun intent(from: android.content.Context, nodes: String?) = Intent(from, VpnActivity::class.java).putExtra(NODES, nodes)
    }
}
