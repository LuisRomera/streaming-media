package media.streaming.app.core

data class Cue(val start: Long, val end: Long, val text: String)

/** Subtitles in WebVTT, the only format that the server gives. */
object Vtt {
    private val tag = Regex("<[^>]*>")

    fun parse(text: String): List<Cue> {
        val cues = mutableListOf<Cue>()
        for (block in text.replace("\r\n", "\n").split(Regex("\n{2,}"))) {
            val lines = block.trim('\n').lines()
            val at = lines.indexOfFirst { "-->" in it }
            if (at < 0) continue
            val start = time(lines[at].substringBefore("-->")) ?: continue
            val end = time(lines[at].substringAfter("-->").trim().substringBefore(' ')) ?: continue
            val words = lines.drop(at + 1).joinToString("\n").replace(tag, "")
                .replace("&lt;", "<").replace("&gt;", ">").replace("&nbsp;", " ").replace("&lrm;", "").replace("&rlm;", "").replace("&amp;", "&").trim()
            if (words.isNotEmpty() && end > start) cues += Cue(start, end, words)
        }
        return cues.sortedBy { it.start }
    }

    /** `01:02:03.450` or `02:03.450`, in milliseconds. */
    private fun time(text: String): Long? {
        val parts = text.trim().split(':')
        if (parts.size !in 2..3) return null
        val seconds = parts.last().replace(',', '.').toDoubleOrNull() ?: return null
        val minutes = parts[parts.size - 2].toLongOrNull() ?: return null
        val hours = if (parts.size == 3) parts[0].toLongOrNull() ?: return null else 0
        return (hours * 60 + minutes) * 60_000 + Math.round(seconds * 1000)
    }

    /** Several people may talk at once. */
    fun at(cues: List<Cue>, ms: Long): String? = cues.filter { ms >= it.start && ms < it.end }.joinToString("\n") { it.text }.ifEmpty { null }
}
