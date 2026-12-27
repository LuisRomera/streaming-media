package media.streaming.app.core

/** Part of the timeline that is asked for at once. `start` is the place of its first photo in the whole. */
data class Chunk(val from: String, val to: String, val offset: Int, val limit: Int, val start: Int)

/** What each row of the grid has: the name of a month, or photos. */
sealed interface Row {
    val day: String
    data class Header(override val day: String, val count: Int, val start: Int) : Row
    data class Photos(override val day: String, val start: Int, val count: Int) : Row
}

object Timeline {
    private const val CHUNK = 400

    /** Days come from the newest. Those with many photos are split. */
    fun chunks(buckets: List<Bucket>): List<Chunk> {
        val out = mutableListOf<Chunk>()
        var index = 0
        var open: Chunk? = null
        for ((day, count) in buckets) {
            if (open != null && open.limit + count > CHUNK) {
                out += open
                open = null
            }
            if (count > CHUNK) {
                for (offset in 0 until count step CHUNK) out += Chunk(day, day, offset, minOf(CHUNK, count - offset), index + offset)
            } else {
                open = open?.copy(from = day, limit = open.limit + count) ?: Chunk(day, day, 0, count, index)
            }
            index += count
        }
        open?.let { out += it }
        return out
    }

    fun rows(buckets: List<Bucket>, columns: Int, byMonth: Boolean): List<Row> {
        val groups = mutableListOf<Bucket>()
        for (b in buckets) {
            val last = groups.lastOrNull()
            if (byMonth && last != null && last.day.take(7) == b.day.take(7)) groups[groups.lastIndex] = last.copy(count = last.count + b.count)
            else groups += b
        }
        val out = mutableListOf<Row>()
        var index = 0
        for ((day, count) in groups) {
            out += Row.Header(day, count, index)
            for (i in 0 until count step columns) out += Row.Photos(day, index + i, minOf(columns, count - i))
            index += count
        }
        return out
    }

    /** The one that has the photo in that place. */
    fun chunkAt(chunks: List<Chunk>, index: Int): Int {
        val found = chunks.binarySearchBy(index) { it.start }
        return if (found >= 0) found else (-found - 2).coerceIn(0, maxOf(chunks.size - 1, 0))
    }
}
