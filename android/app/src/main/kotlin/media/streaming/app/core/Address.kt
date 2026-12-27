package media.streaming.app.core

import java.net.URI

/** Turns what people type ("192.168.1.50", "nas.local:8096/", "media.example.com") into addresses. */
object Address {
    const val PORT = 8096

    /** Those to try, the most likely first. None if it isn't an address. */
    fun candidates(input: String): List<String> {
        var text = input.trim()
        if (text.isEmpty() || text.any { it.isWhitespace() } || '@' in text) return emptyList()
        val scheme = text.substringBefore("://", "").lowercase()
        if (scheme.isNotEmpty() && scheme != "http" && scheme != "https") return emptyList()
        if (scheme.isNotEmpty()) text = text.substringAfter("://")
        val end = text.indexOfFirst { it in "/?#" }
        val authority = (if (end < 0) text else text.take(end)).lowercase()
        // Behind a proxy it may be in a folder. People also paste the address of a page.
        var path = (if (end < 0) "" else text.drop(end)).substringBefore('?').substringBefore('#').trimEnd('/')
        if (path in setOf("/api", "/login", "/tv")) path = ""
        val uri = runCatching { URI("http://$authority") }.getOrNull() ?: return emptyList()
        val host = uri.host ?: return emptyList()
        val port = uri.port
        if (port > 65535 || port == 0 || authority.endsWith(':')) return emptyList()
        val local = isLocal(host)
        val base = { s: String, p: Int -> "$s://$host${if (p > 0) ":$p" else ""}$path" }
        return when {
            scheme.isNotEmpty() -> listOf(base(scheme, port))
            port > 0 -> if (local) listOf(base("http", port), base("https", port)) else listOf(base("https", port), base("http", port))
            local -> listOf(base("http", PORT), base("http", -1), base("https", -1))
            else -> listOf(base("https", -1), base("http", PORT))
        }
    }

    /** Names that Tailscale gives. */
    private fun tailscale(host: String) = host.endsWith(".ts.net")

    /** At home, or in a private network such as Tailscale. */
    fun isLocal(host: String): Boolean {
        if (host.startsWith("[") || '.' !in host || host.endsWith(".local") || host.endsWith(".lan") || host.endsWith(".home") || tailscale(host)) return true
        val n = host.split('.').map { it.toIntOrNull() ?: return false }
        if (n.size != 4) return false
        return n[0] == 10 || n[0] == 127 || (n[0] == 192 && n[1] == 168) || (n[0] == 172 && n[1] in 16..31) ||
            (n[0] == 169 && n[1] == 254) || (n[0] == 100 && n[1] in 64..127)
    }
}
