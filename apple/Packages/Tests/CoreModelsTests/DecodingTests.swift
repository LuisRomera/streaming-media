import CoreModels
import Foundation
import Testing

/// Answers recorded from the real server (see `Fixtures`).
struct DecodingTests {
    func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try ServerJSON.decode(type, from: Data(contentsOf: url))
    }

    @Test func home() throws {
        let home = try decode(Home.self, "home")
        #expect(home.continue.count == 2)
        #expect(home.continue.contains { $0.season == 1 && $0.positionMs == 30_000 })
        #expect(home.continue.allSatisfy { ServerDate.instant($0.updatedAt ?? "") != nil })
        #expect(!home.featured.isEmpty && home.albums.count == 5 && home.photos.count == 24)
        #expect(home.photos.allSatisfy { Data(base64Encoded: $0.placeholder ?? "") != nil })
    }

    @Test func video() throws {
        let page = try decode(Page<TitleCard>.self, "titles")
        #expect(page.items.count == 2 && page.next != nil && page.total == 3)

        let show = try decode(TitleDetail.self, "title_show")
        #expect(show.kind == .show && show.seasonNumbers == [1, 2])
        #expect(show.cast.first?.name == "Mara Voss")
        // Episode 2 is unfinished, so it goes before the first unwatched one.
        let next = try #require(show.nextFile)
        #expect(show.episode(for: next)?.number == 2)

        let movie = try decode(Playback.self, "playback")
        #expect(movie.audio.map(\.language) == ["eng", "spa"])
        #expect(movie.subtitles.first?.track == "3" && movie.mime.hasPrefix("video/x-matroska"))
        #expect(movie.displaySubtitle == "2019")
        let episode = try decode(Playback.self, "playback_episode")
        #expect(episode.previous != nil && episode.next != nil && episode.title?.season == 1)
        _ = try decode(TitleDetail.self, "title_movie")
    }

    @Test func music() throws {
        let album = try decode(AlbumDetail.self, "album")
        #expect(album.tracks.map(\.trackNo) == [1, 2, 3, 4, 5] && album.tracks.allSatisfy { $0.ext == "flac" })
        #expect(!album.hasSeveralDiscs && album.durationMs > 0)
        #expect(try decode(ArtistDetail.self, "artist").albums.count == 2)
        #expect(try decode(Page<Artist>.self, "artists").items.count == 4)
        #expect(try decode(Page<Album>.self, "albums").next != nil)
        #expect(try decode(Page<Track>.self, "tracks").items.count == 3)
        #expect(try decode([Genre].self, "genres").contains { $0.name == "Folk" && $0.tracks == 8 })
        #expect(try decode(MusicFolderListing.self, "music_folders").folders.count == 1)
        #expect(try decode(MusicFolderListing.self, "music_folder").tracks.count == 5)
        #expect(try decode([Playlist].self, "playlists").first?.tracks == 8)
        let favorites = Data(#"{"id":2,"name":"Favorites","favorites":true,"tracks":1,"duration_ms":10,"cover":null}"#.utf8)
        #expect(try ServerJSON.decode(Playlist.self, from: favorites).favorites == true)
        let list = try decode(PlaylistDetail.self, "playlist")
        #expect(Set(list.tracks.map(\.id)).count == 8 && list.tracks.first?.track.title.isEmpty == false)
        // Kept as JSON for offline use, so it must survive a round trip.
        #expect(try ServerJSON.decode(PlaylistDetail.self, from: ServerJSON.encode(list)) == list)
    }

    @Test func collections() throws {
        let years = try decode([Memory].self, "memories")
        #expect(years.map(\.year) == years.map(\.year).sorted(by: >) && years.allSatisfy { !$0.items.isEmpty && $0.count >= Int64($0.items.count) })
        let map = try decode(PhotoMap.self, "photo_map")
        #expect(map.groups.reduce(0) { $0 + $1.count } == map.total && Set(map.groups.map(\.id)).count == map.groups.count)
        #expect(try #require(map.area.flatMap(GeoArea.init)).south < 39)
        let found = try decode(Duplicates.self, "duplicates")
        #expect(found.groups.count == 2 && found.running == nil && found.groups.allSatisfy { $0.files.count == 2 && $0.id == $0.files[0].id })
        let share = try #require(decode([Share].self, "shares").first)
        #expect(ServerDate.instant(share.expiresAt) != nil)
        #expect(share.url(URL(string: "https://example.com/media")!).absoluteString == "https://example.com/media/s/\(share.token)")
        #expect(try decode(TitleDetail.self, "title_listed").watchlist == true)
        // Older servers don't send it.
        #expect(try decode(TitleDetail.self, "title_movie").watchlist == nil && decode(Home.self, "home").watchlist == nil)
        #expect(try ServerJSON.decode(PhotoMap.self, from: ServerJSON.encode(map)) == map)
    }

    @Test func daysAndAreas() throws {
        let zone = try #require(TimeZone(identifier: "Pacific/Auckland"))
        // Still the 24th in Europe.
        #expect(Memory.day(try #require(ServerDate.instant("2026-12-24T20:00:00Z")), in: zone) == "2026-12-25")
        #expect(GeoArea("1.5,-2,3e-05,4") == GeoArea(south: 1.5, west: -2, north: 3e-05, east: 4) && GeoArea("1,2,3") == nil)
        let fiji = GeoArea(latitude: -17, longitude: 179, height: 4, width: 6)
        #expect(fiji.west == 176 && fiji.east == -178)
        let wide = GeoArea(latitude: 40, longitude: 90, height: 170, width: 400)
        #expect(wide.west == -180 && wide.east == 180 && wide.north == 90)
        #expect(PhotoMap.zoom(degrees: 360, points: 256) == 0 && PhotoMap.zoom(degrees: 90, points: 512) == 3 && PhotoMap.zoom(degrees: 0, points: 0) == 1)
        #expect(PhotoFilter(memories: "2026-12-25", area: "1,2,3,4").query.map(\.name) == ["memories", "area"])
    }

    @Test func repeatedAndUnknownVideos() throws {
        let found = try decode(VideoDuplicates.self, "video_duplicates")
        #expect(found.groups.count == found.total && found.groups.allSatisfy { $0.files.count > 1 })
        #expect(found.groups[0].identical && found.groups[0].files[0].label == "Aurora (2021)")
        #expect(found.groups.contains { $0.files[0].label.hasPrefix("Harbor Lights · S1E2") })
        let unknown = try decode(UnrecognizedVideos.self, "unrecognized")
        #expect(unknown.titles.count == 2 && !unknown.searchable && unknown.unreadable.first?.name == "Roto (1999).mkv")
    }

    @Test func detailsForm() throws {
        let form = try decode(MetadataForm.self, "metadata")
        #expect(form.files[0].name == "IMG_2001" && form.files[0].canRename && form.canWrite && !form.edited)
        #expect(form.fields.contains { $0.key == "taken" && $0.kind == .moment })
        // What wasn't touched isn't sent, nor what was left as it was.
        var changes = MetadataChanges(form, values: ["title": " Playa ", "lens": "", "camera_make": "Canon", "taken": ""], names: [164: "IMG_2001"], write: true)
        let expected: [String: String?] = ["title": "Playa", "camera_make": "Canon", "taken": nil]
        #expect(changes.changes == expected && changes.names.isEmpty && changes.isValid(for: form))
        let json = try #require(JSONSerialization.jsonObject(with: ServerJSON.encode(changes)) as? [String: Any])
        let sent = try #require(json["changes"] as? [String: Any])
        #expect(sent["taken"] is NSNull && sent["camera_make"] as? String == "Canon" && json["write"] as? Bool == true)
        changes = MetadataChanges(form, values: [:], names: [164: "Playa"], write: false)
        #expect(changes.names == ["164": "Playa"] && !changes.isEmpty)
        #expect(!MetadataChanges(form, values: [:], names: [164: " "], write: false).isValid(for: form))
        #expect(MetadataChanges(form, values: [:], names: [:], write: true).isEmpty)
        let unknown = Data(#"{"key":"x","label":"X","kind":"colour","value":null,"required":false}"#.utf8)
        #expect(try ServerJSON.decode(MetadataForm.Field.self, from: unknown).kind == .text)
        let date = try #require(ServerDate.capture("2026-01-05T07:08:09"))
        #expect(ServerDate.text(date, hasTime: true) == "2026-01-05T07:08:09" && ServerDate.text(date, hasTime: false) == "2026-01-05")
    }

    @Test func photos() throws {
        let buckets = try decode([PhotoBucket].self, "buckets")
        let ids = try decode([PhotoReference].self, "photo_ids")
        #expect(buckets.reduce(0) { $0 + $1.count } == 171 && ids.count == 171)
        #expect(ids.first?.isVideo == true)
        let items = try decode([Photo].self, "photo_items")
        #expect(items.count == 5 && items.allSatisfy { $0.taken != nil && $0.aspect > 0 })
        #expect(try ServerJSON.decode([Photo].self, from: ServerJSON.encode(items)) == items)
        #expect(try decode(PhotoDetail.self, "photo_detail").isVideo)
        #expect(try decode([PhotoAlbum].self, "photo_albums").first?.name == "Summer 2026")
        #expect(try decode([MediaFolder].self, "photo_folders").first?.count == 171)
    }

    @Test func serverAndFiles() throws {
        #expect(try decode(SystemInfo.self, "system").authEnabled)
        #expect(try decode([Library].self, "libraries").count == 5)
        #expect(try decode(AuthStatus.self, "me").authenticated)
        #expect(try decode([FileRoot].self, "fs_roots").first?.writable == true)
        let listing = try decode(FileListing.self, "fs_list")
        #expect(listing.entries.count == 4 && listing.entries.allSatisfy(\.isDir) && listing.parent == "/srv/media")
        #expect(!(try decode(SearchResults.self, "search").isEmpty))
    }

    @Test func events() throws {
        func event(_ json: String) throws -> ServerEvent { try ServerJSON.decode(ServerEvent.self, from: Data(json.utf8)) }
        guard case .job(let job) = try event(#"{"type":"job","library_id":4,"phase":"index","status":"running","done":5,"total":20,"errors":0,"current":"a.flac","message":null}"#) else {
            Issue.record("not a job")
            return
        }
        #expect(job.fraction == 0.25 && job.isRunning)
        #expect(try event(#"{"type":"library_changed","library_id":4}"#) == .libraryChanged(libraryID: 4))
        #expect(try event(#"{"type":"enrich","remaining":3,"current":"x"}"#) == .enrich(remaining: 3, current: "x"))
        guard case .fileOperation(let op) = try event(#"{"type":"file_op","id":"a","op":"copy","status":"done","name":"n","done_bytes":9,"message":null}"#) else {
            Issue.record("not a file operation")
            return
        }
        #expect(op.doneBytes == 9)
        #expect(try event(#"{"type":"something_new"}"#) == .unknown("something_new"))
    }

    @Test func rotation() throws {
        // Servers from before this feature send nothing.
        #expect(try ServerJSON.decode([PhotoReference].self, from: Data("[[1,false],[2,true,270]]".utf8)) == [.init(id: 1, isVideo: false), .init(id: 2, isVideo: true, rotation: 270)])
        let saved = [PhotoReference(id: 1, isVideo: false), .init(id: 2, isVideo: true, rotation: 90)]
        #expect(try ServerJSON.decode([PhotoReference].self, from: ServerJSON.encode(saved)) == saved)
        let photo = Photo(id: 1, taken: nil, width: 400, height: 300, isVideo: false, rotation: 90)
        #expect([photo.turned(to: 180), photo.turned(to: 270)].map { [$0.width, $0.height, $0.rotation] } == [[300, 400, 180], [400, 300, 270]])
        // Another picture, another version. Turning it doesn't change which picture it is.
        let old = Photo(id: 1, taken: nil, placeholder: "a"), new = Photo(id: 1, taken: nil, placeholder: "b")
        #expect(old.version != nil && old.version != new.version && old.turned(to: 90).turned(to: 180).version == old.version && photo.version == nil)
    }

    /// Answers of the trash, the history, the subtitles and Live Photos.
    @Test func newerServers() throws {
        let trash = try decode(Trash.self, "trash")
        let item = try #require(trash.items.first), deleted = try #require(ServerDate.instant(item.deletedAt))
        #expect(trash.days == 30 && trash.items.count == 2 && item.isDir && item.daysLeft(deleted) == 30 && item.daysLeft(.distantFuture) == 0)
        #expect(try decode(MusicHistory.self, "music_history").recent.isEmpty == false && decode([Mix].self, "mixes").first?.id == "recent" && decode(MixDetail.self, "mix").tracks.isEmpty == false)
        let info = try decode(Playback.self, "playback_intro"), intro = try #require(info.intro)
        #expect(intro.contains(Double(intro.startMs) / 1000) && !intro.contains(intro.end - 0.5) && info.subtitleSearch?.available == true)
        #expect(info.subtitles.contains { $0.downloaded == true && $0.track.hasPrefix("db-") })
        #expect(try decode([FoundSubtitle].self, "subtitle_search").isEmpty == false)
        #expect(try decode(Playback.self, "playback").intro == nil)
        #expect(try decode([Photo].self, "photo_live").contains { $0.motion != nil && !$0.isVideo })
        #expect(Formatting.sameLanguage("spa", "es") && Formatting.sameLanguage("pt-BR", "por") && !Formatting.sameLanguage("en", "es") && !Formatting.sameLanguage(nil, nil))
    }

    @Test func dates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let date = try #require(ServerDate.capture("2024-05-01T12:34:56.789", calendar: calendar))
        #expect(date.timeIntervalSince1970 == 1_714_566_896)
        #expect(ServerDate.capture("2024-05-01", calendar: calendar) != nil && ServerDate.capture("nonsense") == nil)
        let instant = try #require(ServerDate.instant("2024-05-01T12:34:56.250000+00:00"))
        #expect(abs(instant.timeIntervalSince1970 - 1_714_566_896.25) < 0.001)
        #expect(ServerDate.instant("2024-05-01T12:34:56+02:00")?.timeIntervalSince1970 == 1_714_559_696)
    }

    @Test func radio() throws {
        let list = try ServerJSON.decode([Radio].self, from: Data(#"[{"id":1,"name":"RockFM","url":"https://a/b.mp3","genre":"Rock"},{"id":2,"name":"X","url":"https://a/c","genre":null,"image":"radio-1.webp"}]"#.utf8))
        let track = list[0].track
        #expect(track.isLive && track.id == -1 && track.cover == "station:RockFM" && track.artist == "Rock" && list[1].track.artist == "Radio" && list[1].track.cover == "radio-1.webp")
        // The same colours as the web.
        #expect(Radio.hue("RockFM") == 286 && Radio.hue("Radiolé") == 128)
        #expect(Radio.address(" radio.com/live ") == "https://radio.com/live" && Radio.address("http://a") == "http://a" && Radio.address(" ").isEmpty)
    }

    /// The list for older servers is the one that the server starts with.
    @Test func builtInStations() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../../backend/migrations/0001_init.sql").standardized
        let sql = try String(contentsOf: file, encoding: .utf8)
        let rows = sql.matches(of: /\((\d+), '([^']*)', '([^']*)', '([^']*)'\)/).map { Radio(id: Int64($0.1) ?? 0, name: String($0.2), url: String($0.4), genre: String($0.3)) }
        #expect(rows.count == 30 && rows == Radio.builtIn)
    }
}
