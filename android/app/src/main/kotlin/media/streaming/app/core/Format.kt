package media.streaming.app.core

import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/** 1:02:03 */
fun clock(ms: Long): String {
    val s = maxOf(ms, 0) / 1000
    return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
}
/** 1 h 40 min */
fun length(ms: Long): String {
    val m = (ms + 30_000) / 60_000
    return if (m >= 60) "${m / 60} h ${m % 60} min" else "$m min"
}
fun bytes(n: Long): String {
    var value = n.toDouble()
    val units = listOf("B", "KB", "MB", "GB", "TB")
    var i = 0
    while (value >= 1000 && i < units.lastIndex) {
        value /= 1000
        i++
    }
    return if (i == 0 || value >= 100) "%.0f %s".format(value, units[i]) else "%.1f %s".format(value, units[i])
}
fun plural(n: Number, one: String, many: String = one + "s") = "%,d %s".format(n.toLong(), if (n.toLong() == 1L) one else many)
fun episodeCode(season: Int, number: Int) = if (season == 0) "Special $number" else "S$season E$number"

/** The server's mark for photos without a date. */
const val UNDATED = "0001-01-01"

fun dayTitle(day: String, month: Boolean): String {
    if (day == UNDATED) return "No date"
    val date = runCatching { LocalDate.parse(day.take(10)) }.getOrNull() ?: return day
    val thisYear = date.year == LocalDate.now().year
    val pattern = if (month) "LLLL yyyy" else if (thisYear) "EEEE, d MMMM" else "EEEE, d MMMM yyyy"
    return date.format(DateTimeFormatter.ofPattern(pattern, Locale.getDefault())).replaceFirstChar { it.titlecase() }
}
fun moment(text: String): String = runCatching {
    OffsetDateTime.parse(text.replace(' ', 'T')).toLocalDateTime()
}.recoverCatching { java.time.LocalDateTime.parse(text.replace(' ', 'T')) }
    .map { it.format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.LONG, FormatStyle.SHORT)) }.getOrDefault(text)

/** Name of a language from its code, of two or three letters. */
fun language(code: String?): String? {
    if (code.isNullOrBlank() || code == "und") return null
    return Locale.forLanguageTag(code).getDisplayLanguage(Locale.ENGLISH).takeIf { it.isNotBlank() && it != code }?.replaceFirstChar { it.uppercase() } ?: code
}
fun trackLabel(s: MediaStream, index: Int): String {
    val channels = when (s.channels) { null -> null; 1 -> "Mono"; 2 -> "Stereo"; 6 -> "5.1"; 8 -> "7.1"; else -> "${s.channels} ch" }
    val name = listOfNotNull(language(s.language), s.title).joinToString(" · ").ifEmpty { "Track ${index + 1}" }
    return listOfNotNull(name, channels).joinToString(" · ")
}
fun trackLabel(s: SubtitleTrack, index: Int): String {
    val name = listOfNotNull(language(s.language), s.title).joinToString(" · ").ifEmpty { "Subtitles ${index + 1}" }
    return name + (if (s.forced) " · Forced" else "") + (if (s.hearingImpaired) " · CC" else "")
}
