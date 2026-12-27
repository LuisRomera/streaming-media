package media.streaming.app.tv

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.KeyEvent
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.window.OnBackInvokedDispatcher
import media.streaming.app.ui.LOCAL_NETWORK
import media.streaming.app.ui.VpnActivity

/**
 * On televisions it is the same interface as in those of LG and Samsung, which the server gives in `/tv/`.
 * This screen only shows it, and the one that asks for the address, which is in the application.
 */
class TvActivity : Activity() {
    private lateinit var web: WebView

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        web = WebView(this).apply {
            setBackgroundColor(Color.BLACK)
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.mediaPlaybackRequiresUserGesture = false
            settings.allowContentAccess = false
            // The page is drawn for 1920 points, whatever the density of the television is.
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            isVerticalScrollBarEnabled = false
            isHorizontalScrollBarEnabled = false
            // All that the page can ask of the application: to close, and to show the VPN.
            addJavascriptInterface(object {
                @JavascriptInterface fun close() = runOnUiThread { finish() }
                @JavascriptInterface fun vpn(nodes: String?) = runOnUiThread { startActivity(VpnActivity.intent(this@TvActivity, nodes)) }
            }, "television")
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = request.url.scheme !in setOf("http", "https", "file")
                /** A page can't close a window that it didn't open. */
                override fun onPageFinished(view: WebView, url: String) = view.evaluateJavascript("window.close=function(){television.close()}", null)
                /** The server went away: back to the screen of the address, which tries again. */
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: android.webkit.WebResourceError) {
                    if (request.isForMainFrame && request.url.scheme != "file") view.loadUrl(LAUNCHER)
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) { press(BACK) }
        setContentView(FrameLayout(this).apply { addView(web, -1, -1) })
        web.requestFocus()
        if (Build.VERSION.SDK_INT >= 37) requestPermissions(arrayOf(LOCAL_NETWORK), 1)
        if (savedInstanceState == null || web.restoreState(savedInstanceState) == null) web.loadUrl(LAUNCHER)
    }

    /** The page knows the keys by the numbers of the web (`tv/src/platform.ts`). */
    @SuppressLint("GestureBackNavigation")
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_DPAD_CENTER) {
            return super.dispatchKeyEvent(KeyEvent(event.downTime, event.eventTime, event.action, KeyEvent.KEYCODE_ENTER, event.repeatCount))
        }
        val code = when (event.keyCode) {
            // Since Android 13 the system calls the callback instead.
            KeyEvent.KEYCODE_BACK -> if (Build.VERSION.SDK_INT >= 33) return super.dispatchKeyEvent(event) else BACK
            KeyEvent.KEYCODE_ESCAPE -> BACK
            KeyEvent.KEYCODE_MEDIA_PLAY -> 415
            KeyEvent.KEYCODE_MEDIA_PAUSE -> 19
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> 179
            KeyEvent.KEYCODE_MEDIA_STOP -> 413
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> 417
            KeyEvent.KEYCODE_MEDIA_REWIND -> 412
            KeyEvent.KEYCODE_MEDIA_NEXT -> 176
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> 177
            else -> return super.dispatchKeyEvent(event)
        }
        if (event.action == KeyEvent.ACTION_DOWN) press(code, event.repeatCount > 0)
        return true
    }
    private fun press(code: Int, again: Boolean = false) {
        if (code == BACK && web.url?.startsWith("file:") != false) finish()
        else web.evaluateJavascript(
            "(document.activeElement||document.body).dispatchEvent(new KeyboardEvent('keydown',{keyCode:$code,which:$code,repeat:$again,bubbles:true,cancelable:true}))", null,
        )
    }
    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        web.saveState(outState)
    }
    override fun onPause() {
        super.onPause()
        web.onPause()
    }
    override fun onResume() {
        super.onResume()
        web.onResume()
    }
    override fun onDestroy() {
        web.destroy()
        super.onDestroy()
    }
    private companion object {
        const val BACK = 27
        const val LAUNCHER = "file:///android_asset/index.html"
    }
}
