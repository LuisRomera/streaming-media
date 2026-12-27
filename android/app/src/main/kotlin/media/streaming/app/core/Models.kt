@file:OptIn(ExperimentalSerializationApi::class)

package media.streaming.app.core

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNamingStrategy
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long

/** Everything has a value, so that a server of another version can still be read. */
val json = Json {
    namingStrategy = JsonNamingStrategy.SnakeCase
    ignoreUnknownKeys = true
    coerceInputValues = true
    explicitNulls = false
    encodeDefaults = true
}

@Serializable data class Page<T>(val items: List<T> = emptyList(), val next: String? = null)

@Serializable data class Created(val id: Long = 0)

// Video ----------------------------------------------------------------------

enum class Category(val key: String, val label: String) {
    Movies("movies", "Movies"), Shows("shows", "TV Shows"), Documentaries("documentaries", "Documentaries")
}

@Serializable data class Card(
    val id: Long = 0, val kind: String = "", val category: String = "", val title: String = "", val year: Int = 0,
    val rating: Double = 0.0, val poster: String? = null, val total: Int = 0, val watched: Int = 0, val thumbFile: Long? = null,
)

@Serializable data class Featured(
    val id: Long = 0, val title: String = "", val year: Int = 0, val rating: Double = 0.0, val runtime: Int? = null,
    val genres: List<String> = emptyList(), val overview: String = "", val poster: String? = null, val backdrop: String = "",
    val fileId: Long? = null,
)

@Serializable data class Playable(
    val fileId: Long = 0, val positionMs: Long = 0, val durationMs: Long = 0, val titleId: Long = 0, val title: String = "",
    val kind: String = "", val poster: String? = null, val backdrop: String? = null, val season: Int? = null, val number: Int? = null,
    val episode: String? = null, val still: String? = null,
)

@Serializable data class Home(
    val featured: List<Featured> = emptyList(), @SerialName("continue") val resume: List<Playable> = emptyList(),
    val nextUp: List<Playable> = emptyList(), val movies: List<Card> = emptyList(), val shows: List<Card> = emptyList(),
    val documentaries: List<Card> = emptyList(), val albums: List<Album> = emptyList(), val photos: List<Photo> = emptyList(),
    val watchlist: List<Card> = emptyList(),
)

@Serializable data class MediaStream(
    val index: Int = 0, val kind: String = "", val codec: String = "", val width: Int? = null, val height: Int? = null,
    val hdr: Boolean = false, val channels: Int? = null, val language: String? = null, val title: String? = null,
    val default: Boolean = false,
)

@Serializable data class TitleFile(
    val id: Long = 0, val path: String = "", val size: Long = 0, val durationMs: Long = 0, val streams: List<MediaStream> = emptyList(),
    val error: String? = null, val episodeId: Long? = null, val quality: String? = null, val positionMs: Long = 0,
    val watched: Boolean = false,
)

@Serializable data class Episode(
    val id: Long = 0, val season: Int = 0, val number: Int = 0, val name: String? = null, val overview: String? = null,
    val still: String? = null, val airDate: String? = null, val runtime: Int? = null,
)

@Serializable data class Person(val name: String = "", val role: String? = null, val photo: String? = null)
@Serializable data class Season(val number: Int = 0, val name: String? = null, val overview: String? = null, val poster: String? = null)

@Serializable data class Title(
    val id: Long = 0, val category: String = "", val kind: String = "", val title: String = "", val originalTitle: String? = null,
    val year: Int = 0, val overview: String? = null, val tagline: String? = null, val runtime: Int? = null, val rating: Double = 0.0,
    val certification: String? = null, val genres: List<String> = emptyList(), val cast: List<Person> = emptyList(),
    val poster: String? = null, val backdrop: String? = null, val watchlist: Boolean = false, val seasons: List<Season> = emptyList(),
    val episodes: List<Episode> = emptyList(), val files: List<TitleFile> = emptyList(),
)

@Serializable data class SubtitleTrack(
    val track: String = "", val stream: Int? = null, val language: String? = null, val title: String? = null,
    val burn: Boolean = false, val forced: Boolean = false, val default: Boolean = false, val hearingImpaired: Boolean = false,
)
@Serializable data class Intro(val startMs: Long = 0, val endMs: Long = 0)
@Serializable data class SubtitleSearch(val available: Boolean = false, val languages: List<String> = emptyList(), val auto: Boolean = false)
@Serializable data class PlaybackTitle(
    val id: Long = 0, val title: String = "", val year: Int = 0, val poster: String? = null, val season: Int? = null,
    val number: Int? = null, val episode: String? = null,
)
@Serializable data class Playback(
    val id: Long = 0, val rotation: Int = 0, val name: String = "", val size: Long = 0, val durationMs: Long = 0,
    val title: PlaybackTitle? = null, val mime: String = "", val video: MediaStream? = null, val audio: List<MediaStream> = emptyList(),
    val subtitles: List<SubtitleTrack> = emptyList(), val subtitleSearch: SubtitleSearch? = null, val intro: Intro? = null,
    val positionMs: Long = 0, val watched: Boolean = false, val previous: Long? = null, val next: Long? = null,
)
@Serializable data class AutoSubtitle(val track: SubtitleTrack? = null)
@Serializable data class HlsRequest(
    val start: Double, val audio: Int? = null, val height: Int? = null, val burn: Int? = null, val hevc: Boolean = true,
    val forceTranscode: Boolean = false, val player: String, val order: Long,
)
@Serializable data class HlsSession(val id: String = "", val url: String = "", val start: Double = 0.0, val transcoding: Boolean = false)

// Music ----------------------------------------------------------------------

@Serializable data class Artist(val id: Long = 0, val name: String = "", val image: String? = null, val cover: String? = null, val albums: Int = 0)
@Serializable data class Album(
    val id: Long = 0, val title: String = "", val year: Int = 0, val genre: String? = null, val cover: String? = null,
    val artistId: Long = 0, val artist: String = "",
)
@Serializable data class Track(
    val id: Long = 0, val title: String = "", val trackNo: Int = 0, val discNo: Int = 1, val year: Int = 0, val genre: String? = null,
    val artistId: Long = 0, val artist: String = "", val albumId: Long = 0, val album: String = "", val cover: String? = null,
    val durationMs: Long = 0, val ext: String? = null,
    /** Address of a radio station, which is played live and isn't a file of the library. */
    val stream: String? = null,
)
@Serializable data class AlbumDetail(
    val id: Long = 0, val title: String = "", val year: Int = 0, val genre: String? = null, val cover: String? = null,
    val artistId: Long = 0, val artist: String = "", val tracks: List<Track> = emptyList(),
)
@Serializable data class ArtistDetail(
    val id: Long = 0, val name: String = "", val bio: String? = null, val image: String? = null,
    val albums: List<Album> = emptyList(), val tracks: List<Track> = emptyList(),
)
@Serializable data class Playlist(
    val id: Long = 0, val name: String = "", val tracks: Long = 0, val durationMs: Long = 0, val cover: String? = null,
    val favorites: Boolean = false,
)
@Serializable data class PlaylistDetail(val id: Long = 0, val name: String = "", val tracks: List<Track> = emptyList())
@Serializable data class Genre(val name: String = "", val tracks: Long = 0)
@Serializable data class MusicHistory(
    val recent: List<Track> = emptyList(), val top: List<Track> = emptyList(), val albums: List<Album> = emptyList(),
)
@Serializable data class Mix(val id: String = "", val name: String = "", val tracks: Long = 0, val cover: String? = null)
@Serializable data class MixDetail(val id: String = "", val name: String = "", val tracks: List<Track> = emptyList())
@Serializable data class Radio(
    val id: Long = 0, val name: String = "", val url: String = "", val genre: String? = null, val image: String? = null,
) {
    // Negative, so that it can't be taken for a song.
    fun track() = Track(id = -id, title = name, artist = genre ?: "Radio", album = "Radio", cover = image, stream = url)
}

// Photos ---------------------------------------------------------------------

@Serializable data class Photo(
    val id: Long = 0, val t: String? = null, val w: Int = 1, val h: Int = 1, val p: String? = null, val v: Boolean = false,
    val d: Long = 0, val f: Boolean = false, val r: Int = 0, val l: Long? = null,
)

/** `["2026-12-25", 14]` */
@Serializable(Bucket.Format::class) data class Bucket(val day: String, val count: Int) {
    object Format : KSerializer<Bucket> {
        override val descriptor = buildClassSerialDescriptor("Bucket")
        override fun deserialize(decoder: Decoder) = (decoder as JsonDecoder).decodeJsonElement().jsonArray
            .let { Bucket(it[0].jsonPrimitive.content, it[1].jsonPrimitive.int) }
        override fun serialize(encoder: Encoder, value: Bucket) =
            (encoder as JsonEncoder).encodeJsonElement(JsonArray(listOf(JsonPrimitive(value.day), JsonPrimitive(value.count))))
    }
}

/** `[id, is_video, rotation]` */
@Serializable(PhotoRef.Format::class) data class PhotoRef(val id: Long, val video: Boolean, val rotation: Int) {
    object Format : KSerializer<PhotoRef> {
        override val descriptor = buildClassSerialDescriptor("PhotoRef")
        override fun deserialize(decoder: Decoder) = (decoder as JsonDecoder).decodeJsonElement().jsonArray.let {
            PhotoRef(it[0].jsonPrimitive.long, it[1].jsonPrimitive.content in setOf("true", "1"), it.getOrNull(2)?.jsonPrimitive?.int ?: 0)
        }
        override fun serialize(encoder: Encoder, value: PhotoRef) =
            (encoder as JsonEncoder).encodeJsonElement(JsonArray(listOf(JsonPrimitive(value.id), JsonPrimitive(value.video), JsonPrimitive(value.rotation))))
    }
}

/** Which photos a grid shows. */
@Serializable data class PhotoFilter(
    val title: String = "Photos", val album: Long? = null, val favorite: Boolean? = null, val dir: String? = null, val recursive: Boolean? = null,
    val video: Boolean? = null, val memories: String? = null,
    /** Only these, in this order. */
    val only: List<Long>? = null,
) {
    val params get() = mapOf("album" to album, "favorite" to favorite, "dir" to dir, "recursive" to recursive, "video" to video, "memories" to memories)
    /** As part of the address of a screen. */
    val encoded: String get() = java.net.URLEncoder.encode(json.encodeToString(serializer(), this), "UTF-8").replace("+", "%20")
    companion object {
        fun read(text: String): PhotoFilter = json.decodeFromString(serializer(), text)
    }
}

@Serializable data class AlbumRef(val id: Long = 0, val name: String = "")
@Serializable data class PhotoDetail(
    val id: Long = 0, val name: String = "", val dir: String = "", val size: Long = 0, val durationMs: Long = 0,
    val title: String? = null, val description: String? = null, val takenAt: String = "", val undated: Boolean = false,
    val isVideo: Boolean = false, val width: Int = 0, val height: Int = 0, val cameraMake: String? = null, val cameraModel: String? = null,
    val lens: String? = null, val iso: Int? = null, val aperture: Double? = null, val exposure: String? = null,
    val focalLength: Double? = null, val latitude: Double? = null, val longitude: Double? = null, val favorite: Boolean = false,
    val albums: List<AlbumRef> = emptyList(),
) {
    val camera: String? get() {
        val make = cameraMake.orEmpty(); val model = cameraModel.orEmpty()
        // Many cameras repeat the brand in the model.
        return (if (model.startsWith(make, ignoreCase = true)) model else "$make $model").trim().ifEmpty { null }
    }
}
@Serializable data class PhotoAlbum(
    val id: Long = 0, val name: String = "", val count: Long = 0, val start: String? = null, val finish: String? = null, val cover: Long? = null,
)
@Serializable data class Memory(val year: Int = 0, val count: Int = 0, val items: List<Photo> = emptyList())
@Serializable data class Folder(val path: String = "", val name: String = "", val count: Long = 0, val cover: Long? = null)
@Serializable data class Share(val id: Long = 0, val token: String = "", val url: String? = null)

// Server ---------------------------------------------------------------------

@Serializable data class SearchResults(
    val titles: List<Card> = emptyList(), val artists: List<Artist> = emptyList(), val albums: List<Album> = emptyList(),
    val tracks: List<Track> = emptyList(), val photos: List<Photo> = emptyList(),
) {
    val isEmpty get() = titles.isEmpty() && artists.isEmpty() && albums.isEmpty() && tracks.isEmpty() && photos.isEmpty()
}
@Serializable data class SystemInfo(val version: String = "", val remoteUrl: String? = null, val counts: Map<String, Long> = emptyMap())
@Serializable data class FileRoot(val path: String = "", val name: String = "", val free: Long? = null, val writable: Boolean = false)
@Serializable data class FileEntry(
    val name: String = "", val path: String = "", val isDir: Boolean = false, val size: Long = 0, val modified: Long? = null, val kind: String = "",
)
@Serializable data class FileListing(
    val path: String = "", val parent: String? = null, val writable: Boolean = true, val entries: List<FileEntry> = emptyList(),
)
@Serializable data class TrashItem(
    val id: String = "", val name: String = "", val dir: String = "", val size: Long = 0, val files: Long = 0,
    val deletedAt: String = "", val expiresAt: String = "", val kind: String = "",
)
@Serializable data class Trash(val items: List<TrashItem> = emptyList(), val size: Long = 0, val days: Int = 30)
@Serializable data class Failed(val error: String = "")
@Serializable data class Deletion(val deleted: List<Long> = emptyList(), val failed: List<Failed> = emptyList())
@Serializable data class UploadPlace(
    val libraryId: Long = 0, val library: String = "", val kind: String = "", val folder: String = "", val name: String = "",
    val writable: Boolean = false, val free: Long? = null,
) {
    val label get() = if (library == name) name else "$library · $name"
}
@Serializable data class UploadDetails(val title: String, val year: Int? = null, val season: Int? = null, val episode: String? = null)
@Serializable data class UploadCandidate(val name: String, val size: Long, val details: UploadDetails? = null)
@Serializable data class UploadPlan(
    val media: String = "", val path: String? = null, val title: String = "", val year: Int? = null, val season: Int? = null,
    val episode: String? = null, val episodic: Boolean = false, val exists: Boolean = false, val error: String? = null, val note: String? = null,
)
@Serializable data class UploadPlans(val files: List<UploadPlan> = emptyList())
@Serializable data class UploadState(val id: String? = null, val offset: Long = 0, val done: Boolean = false)
