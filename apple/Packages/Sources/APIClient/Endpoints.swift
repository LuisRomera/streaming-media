import CoreModels
import Foundation

public struct Acknowledged: Decodable, Sendable {}
public struct Created: Decodable, Sendable { public var id: MediaID }
private struct Nothing: Encodable, Sendable {}
private struct IDs: Encodable, Sendable { var ids: [MediaID] }
private struct TrackIDs: Encodable, Sendable { var tracks: [MediaID] }
private struct Name: Encodable, Sendable { var name: String }

public enum TitleSort: String, Sendable, CaseIterable, Codable, Identifiable {
    case title, added, year, rating
    public var id: String { rawValue }
    public var label: String {
        switch self { case .title: "Title"; case .added: "Recently Added"; case .year: "Year"; case .rating: "Rating" }
    }
}
public enum AlbumSort: String, Sendable, CaseIterable, Codable, Identifiable {
    case title, added, year
    public var id: String { rawValue }
    public var label: String { switch self { case .title: "Title"; case .added: "Recently Added"; case .year: "Year" } }
}

/// A GET whose answer can be kept to show it instantly next time, or offline.
public struct Resource<Value: Codable & Sendable>: Sendable, Hashable {
    public var path: String
    public var query: [URLQueryItem]
    public init(_ path: String, _ query: [URLQueryItem] = []) {
        self.path = path
        self.query = query
    }
    /// Stable identifier for caches.
    public var key: String {
        query.isEmpty ? path : path + "?" + query.map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
    }
}

public extension Resource where Value == Home { static var home: Self { .init("/home") } }
public extension Resource where Value == [TitleCard] { static var watchlist: Self { .init("/watchlist") } }
public extension Resource where Value == SystemInfo { static var system: Self { .init("/system") } }
public extension Resource where Value == [Library] { static var libraries: Self { .init("/libraries") } }
public extension Resource where Value == TitleDetail { static func title(_ id: MediaID) -> Self { .init("/titles/\(id)") } }
public extension Resource where Value == [String] {
    static func titleGenres(_ c: CoreModels.Category) -> Self { .init("/titles/genres", [.init(name: "category", value: c.rawValue)]) }
}
public extension Resource where Value == Playback { static func playback(_ file: MediaID) -> Self { .init("/files/\(file)/playback") } }
public extension Resource where Value == ArtistDetail { static func artist(_ id: MediaID) -> Self { .init("/music/artists/\(id)") } }
public extension Resource where Value == AlbumDetail { static func album(_ id: MediaID) -> Self { .init("/music/albums/\(id)") } }
public extension Resource where Value == [Genre] { static var genres: Self { .init("/music/genres") } }
public extension Resource where Value == [Playlist] { static var playlists: Self { .init("/music/playlists") } }
/// Songs with a heart. Servers from before 1.5 don't have them.
public extension Resource where Value == [MediaID] { static var favoriteSongs: Self { .init("/music/favorites") } }
public extension Resource where Value == [Radio] { static var radios: Self { .init("/music/radios") } }
public extension Resource where Value == PlaylistDetail { static func playlist(_ id: MediaID) -> Self { .init("/music/playlists/\(id)") } }
public extension Resource where Value == MusicFolderListing {
    static func musicFolder(_ path: String?) -> Self { .init("/music/folders", path.map { [.init(name: "path", value: $0)] } ?? []) }
}
public extension Resource where Value == MusicHistory { static var musicHistory: Self { .init("/music/history") } }
public extension Resource where Value == [Mix] { static var mixes: Self { .init("/music/mixes") } }
public extension Resource where Value == MixDetail { static func mix(_ id: String) -> Self { .init("/music/mixes/\(id)") } }
public extension Resource where Value == Trash { static var trash: Self { .init("/trash") } }
public extension Resource where Value == [PhotoBucket] { static func buckets(_ f: PhotoFilter) -> Self { .init("/photos/buckets", f.query) } }
public extension Resource where Value == [PhotoReference] { static func photoIDs(_ f: PhotoFilter) -> Self { .init("/photos/ids", f.query) } }
public extension Resource where Value == [Photo] {
    static func photos(_ f: PhotoFilter, _ c: PhotoTimeline.Chunk) -> Self {
        .init("/photos/items", f.query + [.init(name: "from", value: c.from), .init(name: "to", value: c.to),
                                          .init(name: "offset", value: String(c.offset)), .init(name: "limit", value: String(c.limit))])
    }
}
public extension Resource where Value == [Memory] {
    static func memories(_ day: String) -> Self { .init("/photos/memories", [.init(name: "date", value: day)]) }
}
public extension Resource where Value == PhotoMap {
    static func photoMap(_ area: GeoArea, zoom: Double) -> Self {
        .init("/photos/map", [.init(name: "area", value: area.text), .init(name: "zoom", value: String(zoom))])
    }
}
public extension Resource where Value == PhotoDetail { static func photo(_ id: MediaID) -> Self { .init("/photos/\(id)") } }
public extension Resource where Value == [PhotoAlbum] { static var photoAlbums: Self { .init("/photos/albums") } }
public extension Resource where Value == [MediaFolder] {
    static func photoFolders(_ path: String?) -> Self { .init("/photos/folders", path.map { [.init(name: "path", value: $0)] } ?? []) }
}
public extension Resource where Value == [FileRoot] { static var fileRoots: Self { .init("/fs/roots") } }
public extension Resource where Value == FileListing { static func files(_ path: String) -> Self { .init("/fs/list", [.init(name: "path", value: path)]) } }

private func paging(_ cursor: String?, _ limit: Int, _ rest: [URLQueryItem]) -> [URLQueryItem] {
    rest + [.init(name: "limit", value: String(limit))] + (cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
}
public extension Resource where Value == Page<TitleCard> {
    static func titles(_ c: CoreModels.Category, sort: TitleSort = .title, genre: String? = nil, unwatched: Bool = false,
                       cursor: String? = nil, limit: Int = 60) -> Self {
        var q: [URLQueryItem] = [.init(name: "category", value: c.rawValue), .init(name: "sort", value: sort.rawValue)]
        if let genre { q.append(.init(name: "genre", value: genre)) }
        if unwatched { q.append(.init(name: "unwatched", value: "true")) }
        return .init("/titles", paging(cursor, limit, q))
    }
}
public extension Resource where Value == Page<Artist> {
    static func artists(cursor: String? = nil, limit: Int = 100) -> Self { .init("/music/artists", paging(cursor, limit, [])) }
}
public extension Resource where Value == Page<Album> {
    static func albums(sort: AlbumSort = .title, genre: String? = nil, cursor: String? = nil, limit: Int = 60) -> Self {
        .init("/music/albums", paging(cursor, limit, [.init(name: "sort", value: sort.rawValue)] + (genre.map { [.init(name: "genre", value: $0)] } ?? [])))
    }
}
public extension Resource where Value == Page<Track> {
    static func tracks(genre: String? = nil, cursor: String? = nil, limit: Int = 100) -> Self {
        .init("/music/tracks", paging(cursor, limit, genre.map { [.init(name: "genre", value: $0)] } ?? []))
    }
}

public extension APIClient {
    nonisolated func load<T>(_ r: Resource<T>) async throws -> T { try await get(r.path, r.query) }

    nonisolated func search(_ text: String) async throws -> SearchResults { try await get("/search", [.init(name: "q", value: text)]) }

    // Playback
    struct ProgressResult: Decodable, Sendable { public var watched: Bool }
    @discardableResult
    nonisolated func reportProgress(_ file: MediaID, positionMs: Int64, durationMs: Int64) async throws -> ProgressResult {
        struct Body: Encodable, Sendable { var positionMs, durationMs: Int64 }
        return try await send("PUT", "/files/\(file)/progress", Body(positionMs: positionMs, durationMs: durationMs))
    }
    nonisolated func setWatched(_ watched: Bool, title: MediaID, season: Int? = nil, episode: MediaID? = nil) async throws {
        struct Body: Encodable, Sendable { var watched: Bool; var season: Int?; var episodeId: MediaID? }
        try await send("POST", "/titles/\(title)/watched", Body(watched: watched, season: season, episodeId: episode), as: Acknowledged.self)
    }
    nonisolated func setListed(_ listed: Bool, title: MediaID) async throws {
        struct Body: Encodable, Sendable { var listed: Bool }
        try await send("PUT", "/titles/\(title)/watchlist", Body(listed: listed), as: Acknowledged.self)
    }
    /// The server answers when the first segments are ready, which can take a while.
    nonisolated func startHLS(_ file: MediaID, _ options: HLSRequest) async throws -> HLSSession {
        try await send("POST", "/files/\(file)/hls", options, timeout: 60)
    }
    nonisolated func keepHLS(_ id: String) async throws { try await send("POST", "/hls/\(id)", Nothing(), as: Acknowledged.self) }
    nonisolated func stopHLS(_ id: String) async { try? await delete("/hls/\(id)") }
    nonisolated func subtitles(_ file: MediaID, track: String) async throws -> String {
        // Extracting them from a large file takes the server some time.
        String(decoding: try await data("GET", "/files/\(file)/subtitles/\(track)", timeout: 120), as: UTF8.self)
    }

    // Subtitles of OpenSubtitles. The server asks for them, which can take a while.
    nonisolated func findSubtitles(_ file: MediaID, language: String) async throws -> [FoundSubtitle] {
        try APIClient.decode([FoundSubtitle].self, await data("GET", "/files/\(file)/subtitles/search", query: [.init(name: "language", value: language)], timeout: 60))
    }
    nonisolated func download(_ s: FoundSubtitle, for file: MediaID) async throws -> Playback.Subtitle {
        struct Body: Encodable, Sendable { var id: Int64; var language, release: String; var hearingImpaired: Bool }
        return try await send("POST", "/files/\(file)/subtitles", Body(id: s.id, language: s.language, release: s.release, hearingImpaired: s.hearingImpaired), timeout: 60)
    }
    /// Looks for the best ones in the preferred languages, when the video has none.
    nonisolated func downloadSubtitles(for file: MediaID) async throws -> Playback.Subtitle? {
        struct Answer: Decodable, Sendable { var track: Playback.Subtitle? }
        return try await send("POST", "/files/\(file)/subtitles/auto", Nothing(), timeout: 90, as: Answer.self).track
    }
    nonisolated func removeSubtitles(_ track: String, of file: MediaID) async throws { try await delete("/files/\(file)/subtitles/\(track)") }

    // Music
    struct Play: Encodable, Sendable, Hashable {
        public var id: MediaID
        public var at: Date
        public init(id: MediaID, at: Date) {
            self.id = id
            self.at = at
        }
    }
    /// At most 1000. Sending the same ones again doesn't count them twice.
    nonisolated func addPlays(_ plays: [Play]) async throws {
        struct Item: Encodable, Sendable { var id: MediaID; var at: String }
        struct Body: Encodable, Sendable { var plays: [Item] }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        try await send("POST", "/music/plays", Body(plays: plays.map { Item(id: $0.id, at: $0.at.formatted(style)) }), as: Acknowledged.self)
    }
    nonisolated func createPlaylist(_ name: String, tracks: [MediaID] = []) async throws -> MediaID {
        let id: Created = try await send("POST", "/music/playlists", Name(name: name))
        if !tracks.isEmpty { try await add(tracks, toPlaylist: id.id) }
        return id.id
    }
    nonisolated func add(_ tracks: [MediaID], toPlaylist id: MediaID) async throws {
        try await send("POST", "/music/playlists/\(id)/items", TrackIDs(tracks: tracks), as: Acknowledged.self)
    }
    nonisolated func setPlaylist(_ id: MediaID, tracks: [MediaID]) async throws {
        try await send("PUT", "/music/playlists/\(id)/items", TrackIDs(tracks: tracks), as: Acknowledged.self)
    }
    nonisolated func renamePlaylist(_ id: MediaID, _ name: String) async throws {
        try await send("PATCH", "/music/playlists/\(id)", Name(name: name), as: Acknowledged.self)
    }
    /// Adds songs to the playlist of favorites, or removes them.
    nonisolated func setFavoriteSongs(_ tracks: [MediaID], _ favorite: Bool) async throws {
        struct Body: Encodable, Sendable { var tracks: [MediaID]; var favorite: Bool }
        try await send("POST", "/music/favorites", Body(tracks: tracks, favorite: favorite), as: Acknowledged.self)
    }
    nonisolated func deletePlaylist(_ id: MediaID) async throws { try await delete("/music/playlists/\(id)") }

    /// Adds a station, or changes it if it already has an identifier.
    @discardableResult
    nonisolated func saveRadio(_ id: MediaID?, name: String, url: String, genre: String?) async throws -> MediaID {
        struct Body: Encodable, Sendable { var name, url: String; var genre: String? }
        let body = Body(name: name, url: url, genre: genre)
        guard let id else { return try await send("POST", "/music/radios", body, as: Created.self).id }
        try await send("PUT", "/music/radios/\(id)", body, as: Acknowledged.self)
        return id
    }
    /// Changes the picture of a station, a PNG or a JPEG, or removes it.
    nonisolated func setRadioImage(_ id: MediaID, _ image: Data?) async throws {
        guard let image else { return try await delete("/music/radios/\(id)/image") }
        _ = try await data("PUT", "/music/radios/\(id)/image", body: image, type: "application/octet-stream", timeout: 60)
    }
    nonisolated func deleteRadio(_ id: MediaID) async throws { try await delete("/music/radios/\(id)") }

    /// The file itself doesn't change.
    nonisolated func rotate(_ file: MediaID, to degrees: Int) async throws {
        struct Body: Encodable, Sendable { var rotation: Int }
        // The server makes the thumbnails again before answering.
        try await send("PUT", "/files/\(file)/rotation", Body(rotation: degrees), timeout: 60, as: Acknowledged.self)
    }

    // Photos
    nonisolated func setFavorite(_ ids: [MediaID], _ favorite: Bool) async throws {
        struct Body: Encodable, Sendable { var ids: [MediaID]; var favorite: Bool }
        try await send("POST", "/photos/favorite", Body(ids: ids, favorite: favorite), as: Acknowledged.self)
    }
    nonisolated func createPhotoAlbum(_ name: String, ids: [MediaID]) async throws -> MediaID {
        struct Body: Encodable, Sendable { var name: String; var ids: [MediaID] }
        return try await send("POST", "/photos/albums", Body(name: name, ids: ids), as: Created.self).id
    }
    nonisolated func renamePhotoAlbum(_ id: MediaID, _ name: String) async throws {
        try await send("PATCH", "/photos/albums/\(id)", Name(name: name), as: Acknowledged.self)
    }
    nonisolated func deletePhotoAlbum(_ id: MediaID) async throws { try await delete("/photos/albums/\(id)") }
    nonisolated func add(_ ids: [MediaID], toPhotoAlbum album: MediaID) async throws {
        try await send("POST", "/photos/albums/\(album)/items", IDs(ids: ids), as: Acknowledged.self)
    }
    nonisolated func remove(_ ids: [MediaID], fromPhotoAlbum album: MediaID) async throws {
        try await send("DELETE", "/photos/albums/\(album)/items", IDs(ids: ids), as: Acknowledged.self)
    }

    // Links to albums
    nonisolated func shares(of album: MediaID) async throws -> [Share] { try await get("/photos/albums/\(album)/shares") }
    @discardableResult
    nonisolated func share(_ album: MediaID, days: Int) async throws -> Share {
        struct Body: Encodable, Sendable { var days: Int }
        return try await send("POST", "/photos/albums/\(album)/shares", Body(days: days))
    }
    nonisolated func stopSharing(_ share: MediaID) async throws { try await delete("/shares/\(share)") }

    // Duplicates
    /// Compares in the background the files added since the last time.
    nonisolated func findDuplicates() async throws -> Duplicates { try await send("POST", "/photos/duplicates/scan", Nothing()) }
    nonisolated func duplicates() async throws -> Duplicates { try await get("/photos/duplicates") }
    nonisolated func canDeletePhotos() async throws -> Bool {
        struct Access: Decodable, Sendable { var writable: Bool }
        return try await get("/photos/writable", as: Access.self).writable
    }
    struct DuplicateChoice: Encodable, Sendable {
        var keep: MediaID, remove: [MediaID]
        public init(keep: MediaID, remove: [MediaID]) {
            self.keep = keep
            self.remove = remove
        }
    }
    struct DuplicateRemoval: Decodable, Sendable {
        public struct Failure: Decodable, Sendable { public var id: MediaID; public var error: String }
        public var removed: Int
        public var failed: [Failure]
    }
    /// The server reads both files again before deleting one, which takes time with long videos.
    nonisolated func removeDuplicates(_ groups: [DuplicateChoice]) async throws -> DuplicateRemoval {
        struct Body: Encodable, Sendable { var groups: [DuplicateChoice] }
        return try await send("POST", "/photos/duplicates/remove", Body(groups: groups), timeout: 600)
    }

    // Repeated and unknown videos
    nonisolated func videoDuplicates(_ category: CoreModels.Category) async throws -> VideoDuplicates { try await videos("duplicates", category) }
    nonisolated func unrecognizedVideos(_ category: CoreModels.Category) async throws -> UnrecognizedVideos { try await videos("unrecognized", category) }
    private nonisolated func videos<T: Decodable & Sendable>(_ what: String, _ category: CoreModels.Category) async throws -> T {
        do { return try Self.decode(T.self, await data("GET", "/videos/\(what)", query: [.init(name: "category", value: category.rawValue)])) } catch let error as APIError where [404, 405].contains(error.status) {
            throw APIError.server(status: 404, message: "Your server needs an update for this.")
        }
    }
    /// Moves the other versions to the trash.
    nonisolated func keepVideo(_ keep: MediaID, removing others: [MediaID]) async throws -> DuplicateRemoval {
        try await send("POST", "/videos/duplicates/remove", DuplicateChoice(keep: keep, remove: others), timeout: 600)
    }
    /// They won't be looked up nor listed again.
    nonisolated func acceptUnrecognized(titles: [MediaID], episodes: [MediaID]) async throws {
        struct Body: Encodable, Sendable { var titles, episodes: [MediaID] }
        try await send("POST", "/videos/unrecognized/accept", Body(titles: titles, episodes: episodes), as: Acknowledged.self)
    }
    nonisolated func candidates(for title: MediaID, _ text: String, year: Int?) async throws -> [TitleCandidate] {
        let query = [URLQueryItem(name: "q", value: text)] + (year.map { [.init(name: "year", value: String($0))] } ?? [])
        return try Self.decode([TitleCandidate].self, await data("GET", "/titles/\(title)/match", query: query, timeout: 60))
    }
    nonisolated func match(_ title: MediaID, to tmdb: Int64) async throws {
        struct Body: Encodable, Sendable { var tmdbId: Int64 }
        // The server downloads its images before answering.
        _ = try await data("POST", "/titles/\(title)/match", body: ServerJSON.encode(Body(tmdbId: tmdb)), timeout: 120)
    }

    // Libraries
    nonisolated func scan(_ library: MediaID, _ mode: ScanMode = .scan) async throws {
        struct Body: Encodable, Sendable { var mode: ScanMode }
        try await send("POST", "/libraries/\(library)/scan", Body(mode: mode), as: Acknowledged.self)
    }
    nonisolated func cancelScan(_ library: MediaID) async throws { try await delete("/libraries/\(library)/scan") }

    // Files. Copying, moving and deleting run in the background and report through `events()`.
    struct Operation: Decodable, Sendable { public var op: String }
    nonisolated func makeFolder(in dir: String, named name: String) async throws {
        struct Body: Encodable, Sendable { var dir, name: String }
        try await send("POST", "/fs/mkdir", Body(dir: dir, name: name), as: Acknowledged.self)
    }
    nonisolated func renameFile(_ path: String, to name: String) async throws {
        struct Body: Encodable, Sendable { var path, name: String }
        try await send("POST", "/fs/rename", Body(path: path, name: name), as: Acknowledged.self)
    }
    nonisolated func transfer(_ paths: [String], to dest: String, move: Bool) async throws -> String {
        struct Body: Encodable, Sendable { var paths: [String]; var dest: String; var move: Bool }
        return try await send("POST", "/fs/transfer", Body(paths: paths, dest: dest, move: move), as: Operation.self).op
    }
    nonisolated func deleteFiles(_ paths: [String]) async throws -> String {
        struct Body: Encodable, Sendable { var paths: [String] }
        return try await send("POST", "/fs/delete", Body(paths: paths), as: Operation.self).op
    }
    struct Deletion: Decodable, Sendable {
        public struct Failure: Decodable, Sendable { public var id: MediaID; public var error: String }
        public var deleted: [MediaID]
        public var failed: [Failure]
    }
    /// Moves photos and videos to the trash of the server, each Live Photo with its clip. At most 1000.
    nonisolated func deleteMedia(_ ids: [MediaID]) async throws -> Deletion {
        do { return try await send("POST", "/files/delete", IDs(ids: ids), timeout: 600) } catch let error as APIError where [404, 405].contains(error.status) {
            throw APIError.server(status: 404, message: "Update your server to delete from here.")
        }
    }
    // Details
    nonisolated func metadata(_ target: MetadataTarget) async throws -> MetadataForm {
        let form: Resource<MetadataForm> = switch target {
        case .file(let id): .init("/metadata/file/\(id)")
        case .title(let id): .init("/metadata/title/\(id)")
        case .episode(let id): .init("/metadata/episode/\(id)")
        case .album(let id): .init("/metadata/album/\(id)")
        case .path(let path): .init("/metadata", [.init(name: "path", value: path)])
        }
        do { return try await load(form) } catch let error as APIError where [404, 405].contains(error.status) {
            throw APIError.server(status: 404, message: "It is no longer there, or your server needs an update to edit details.")
        }
    }
    /// Only what was changed. Writing a large file may take a while.
    nonisolated func editMetadata(_ form: MetadataForm, _ changes: MetadataChanges) async throws -> MetadataForm {
        try await send("PATCH", "/metadata/\(form.what)/\(form.id)", changes, timeout: 600)
    }
    /// Goes back to what the file says.
    nonisolated func undoMetadata(_ form: MetadataForm) async throws -> MetadataForm {
        try Self.decode(MetadataForm.self, await data("DELETE", "/metadata/\(form.what)/\(form.id)", timeout: 600))
    }

    // Trash
    nonisolated func restore(_ ids: [UUID]) async throws -> TrashResult { try await trash("restore", ids) }
    nonisolated func erase(_ ids: [UUID]) async throws -> TrashResult { try await trash("erase", ids) }
    private nonisolated func trash(_ action: String, _ ids: [UUID]) async throws -> TrashResult {
        struct Body: Encodable, Sendable { var ids: [String] }
        // On another disk the files are copied.
        return try await send("POST", "/trash/\(action)", Body(ids: ids.map { $0.uuidString.lowercased() }), timeout: 600)
    }
    nonisolated func cancelOperation(_ id: String) async throws { try await delete("/fs/ops/\(id)") }

    nonisolated func uploadPlaces() async throws -> [UploadPlace] { try await get("/uploads/places") }
    /// Asks where some files would go. Nothing is written.
    nonisolated func planUploads(_ files: [UploadCandidate], to place: UploadPlace, sub: String) async throws -> [UploadPlan] {
        struct Body: Encodable, Sendable { var library_id: MediaID; var folder, sub: String; var files: [UploadCandidate] }
        struct Answer: Decodable, Sendable { var files: [UploadPlan] }
        let answer: Answer = try await send("POST", "/uploads/plan", Body(library_id: place.libraryId, folder: place.folder, sub: sub, files: files))
        guard answer.files.count == files.count else { throw APIError.badResponse("some files are missing") }
        return answer.files
    }

    /// Sends a file in chunks, resuming where the server says after an interruption.
    /// `name` may have folders, which are created. `modified` is the date for the copy; older servers ignore it.
    nonisolated func upload(_ file: URL, to dir: String, name: String, modified: Date? = nil, overwrite: Bool = false, chunk: Int = 8 << 20,
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        struct Start: Encodable, Sendable { var dir, name: String; var size: Int64; var modified: String?; var overwrite: Bool }
        struct State: Decodable, Sendable { var id: String?; var offset: Int64; var done: Bool? }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        let created: State = try await send("POST", "/fs/uploads", Start(
            dir: dir, name: name, size: size, modified: modified?.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), overwrite: overwrite))
        guard let id = created.id, created.done != true else { return progress(1) }
        do {
            var offset = created.offset, failures = 0
            while offset < size {
                try Task.checkCancellation()
                try handle.seek(toOffset: UInt64(offset))
                guard let part = try handle.read(upToCount: chunk), !part.isEmpty else { throw APIError.badResponse("the file changed") }
                do {
                    let query = [URLQueryItem(name: "offset", value: String(offset))]
                    let state: State = try Self.decode(State.self, await data(
                        "PUT", "/fs/uploads/\(id)", query: query, body: part, type: "application/octet-stream", timeout: 120))
                    offset = state.offset
                    failures = 0
                } catch let error as APIError where error.status == 409 || error == .offline {
                    failures += 1
                    guard failures < 5 else { throw error }
                    try await Task.sleep(for: .seconds(failures))
                    offset = try await get("/fs/uploads/\(id)", as: State.self).offset
                }
                progress(Double(offset) / Double(max(1, size)))
            }
        } catch {
            // Not awaited by a cancelled task, which couldn't send anything.
            Task { try? await self.delete("/fs/uploads/\(id)") }
            throw error
        }
    }
}
