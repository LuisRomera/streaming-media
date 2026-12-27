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
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import media.streaming.app.R

const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

/** First the address and then, if the server asks for it, the password. */
@Composable
fun ConnectScreen(known: String?) {
    var address by rememberSaveable { mutableStateOf(known.orEmpty()) }
    var found by rememberSaveable { mutableStateOf(known) }
    var password by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun go() {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                val url = found
                if (url == null) {
                    val new = app.api.find(address)
                    if (app.api.open(new)) app.session.open(Server(new, Session.OPEN)) else found = new
                } else {
                    app.session.open(Server(url, app.api.signIn(url, password)))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = if (e is ApiException) e.readable() else "The server can't be reached"
            } finally {
                busy = false
            }
        }
    }

    // From Android 17, applications have to ask to reach the devices of the same network.
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { go() }
    fun start() = if (Build.VERSION.SDK_INT >= 37) ask.launch(LOCAL_NETWORK) else go()

    Box(Modifier.fillMaxSize().safeDrawingPadding().padding(24.dp), Alignment.Center) {
        Column(Modifier.widthIn(max = 420.dp).fillMaxWidth(), Arrangement.spacedBy(16.dp), Alignment.CenterHorizontally) {
            Image(painterResource(R.drawable.logo), null, Modifier.size(84.dp))
            Text("Streaming Media", style = MaterialTheme.typography.headlineMedium)
            val url = found
            if (url == null) {
                Text("Write the address of your server: the one you open in the browser of a computer.", textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedTextField(
                    address, { address = it }, Modifier.fillMaxWidth(), label = { Text("Address") }, placeholder = { Text("192.168.1.20:8096") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Uri, ImeAction.Go), keyboardActions = KeyboardActions { start() },
                )
            } else {
                Text(url, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedTextField(
                    password, { password = it }, Modifier.fillMaxWidth(), label = { Text("Password") }, singleLine = true, visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go), keyboardActions = KeyboardActions { go() },
                )
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, textAlign = TextAlign.Center) }
            Button(::start, Modifier.fillMaxWidth(), enabled = !busy && (if (url == null) address else password).isNotBlank()) {
                if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) else Text(if (url == null) "Connect" else "Sign in")
            }
            if (url == null) {
                Text("Away from home?", Modifier.padding(top = 24.dp), style = MaterialTheme.typography.titleSmall)
                TailscaleButton()
            }
            if (url != null) TextButton({ found = null; error = null }) { Text("Use another server") }
        }
    }
}
