import APIClient
import CoreModels
import Foundation
import MediaEngine
import OfflineStore

/// Turns songs, videos and photos into downloads.
extension AppModel {
    private func add(_ items: [DownloadItem], _ group: DownloadGroup?, _ message: String) async {
        do {
            // Starts the transfers before waiting for artwork and subtitles.
            toast = Toast(message: message, symbol: "arrow.down.circle.fill")
            try await downloads.add(items, group: group)
        } catch { show(error) }
    }

    func download(tracks: [Track], as kind: DownloadGroup.Kind, key: String, title: String, subtitle: String, artwork: String?) async {
        let items = tracks.map { t in
            // The list doesn't include sizes; this is only used for the storage limit.
            let kbps: Int64 = AudioFormat.lossless.contains(t.ext ?? "") ? 900 : 256
            return DownloadItem(server: serverID, file: t.id, kind: .audio, title: t.title, subtitle: t.artist, artwork: Art.artwork(t.cover),
                                expected: t.durationMs * kbps / 8, ext: AudioFormat.isNative(t.ext) ? t.ext ?? "m4a" : "m4a",
                                payload: (try? ServerJSON.encode(t)) ?? Data())
        }
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        await add(unique, DownloadGroup(server: serverID, kind: kind, key: key, title: title, subtitle: subtitle, artwork: Art.artwork(artwork), files: tracks.map(\.id)),
                  "Downloading \(Formatting.count(Int64(unique.count), "song"))")
    }
    func download(album: AlbumDetail) async {
        await download(tracks: album.tracks, as: .album, key: "\(album.id)", title: album.title, subtitle: album.artist, artwork: album.cover)
    }
    func download(track: Track) async {
        // Loose songs share one group, so that deleting an album doesn't touch them.
        let old = downloads.groups.first { $0.server == serverID && $0.kind == .songs }?.files ?? []
        let known = old.compactMap { downloads.item($0)?.decoded(Track.self) }.filter { $0.id != track.id }
        await download(tracks: known + [track], as: .songs, key: "all", title: "Songs", subtitle: "", artwork: nil)
    }
    func download(playlist: PlaylistDetail) async {
        let tracks = playlist.tracks.map(\.track)
        await download(tracks: tracks, as: .playlist, key: "\(playlist.id)", title: playlist.name, subtitle: Formatting.count(Int64(tracks.count), "song"), artwork: tracks.first?.cover)
    }

    /// A movie, an episode or a season. With several versions of a video, the largest is chosen.
    func download(title: TitleDetail, season: Int? = nil, episode: Episode? = nil) async {
        var files: [TitleFile] = []
        if title.kind == .movie { files = title.files.prefix(1).map(\.self) } else {
            files = title.episodes.filter { (season == nil || $0.season == season) && (episode == nil || $0.id == episode?.id) }.compactMap { title.file(for: $0) }
        }
        do {
            var items: [DownloadItem] = []
            for file in files {
                let info = try await fetchOrCached(.playback(file.id))
                let converted = !VideoSession.playsDirectly(info)
                items.append(DownloadItem(server: serverID, file: file.id, kind: .video, title: info.displayTitle, subtitle: info.displaySubtitle ?? "",
                                          artwork: Art.artwork(title.poster) ?? Art.thumb(file.id, .medium), expected: info.size, ext: "mp4",
                                          payload: try ServerJSON.encode(info), converted: converted))
            }
            let number = season ?? episode?.season
            let key = number.map { "\(title.id)-\($0)" } ?? "\(title.id)"
            let earlier = downloads.groups.first { $0.server == serverID && $0.id.hasSuffix(":\(key)") }?.files ?? []
            let ids = files.map(\.id)
            let order = title.episodes.compactMap { title.file(for: $0)?.id }
            let all = title.kind == .movie ? ids : order.filter { ids.contains($0) || earlier.contains($0) }
            await add(items, DownloadGroup(server: serverID, kind: title.kind == .movie ? .movie : .season, key: key, title: title.title,
                                           subtitle: number.map(title.seasonName) ?? (title.year > 0 ? String(title.year) : ""),
                                           artwork: Art.artwork(title.poster), files: all),
                      items.count == 1 ? "Downloading “\(items[0].title)”" : "Downloading \(items.count) episodes")
        } catch { show(error) }
    }

    func download(photos ids: [MediaID], as kind: DownloadGroup.Kind, key: String, title: String) async {
        guard let client, !isOffline else { return show(APIError.offline) }
        toast = Toast(message: "Preparing \(Formatting.count(Int64(ids.count), "photo"))…", symbol: "arrow.down.circle.fill")
        let server = serverID
        var details: [MediaID: PhotoDetail] = [:]
        // A few at a time: an album may have thousands.
        await withTaskGroup(of: PhotoDetail?.self) { group in
            var rest = ids.makeIterator()
            for _ in 0..<6 { if let id = rest.next() { group.addTask { try? await client.load(.photo(id)) } } }
            while let done = await group.next() {
                if let done { details[done.id] = done }
                if let id = rest.next() { group.addTask { try? await client.load(.photo(id)) } }
            }
        }
        let items = ids.compactMap { details[$0] }.map { d in
            DownloadItem(server: server, file: d.id, kind: .photo, title: d.name,
                         subtitle: d.undated ? "" : ServerDate.capture(d.takenAt)?.formatted(date: .abbreviated, time: .shortened) ?? "", artwork: Art.thumb(d.id), expected: d.size,
                         ext: (d.name as NSString).pathExtension.lowercased(), payload: (try? ServerJSON.encode(d)) ?? Data())
        }
        guard !items.isEmpty else { return show(APIError.offline) }
        await add(items, DownloadGroup(server: server, kind: kind, key: key, title: title, subtitle: Formatting.count(Int64(items.count), "item"),
                                       artwork: Art.thumb(items[0].file), files: items.map(\.file)),
                  "Downloading \(Formatting.count(Int64(items.count), "item"))")
    }

    func group(_ kind: DownloadGroup.Kind, _ key: String) -> DownloadGroup? {
        downloads.groups.first { $0.id == "\(serverID.uuidString)/\(kind.rawValue):\(key)" }
    }
}
