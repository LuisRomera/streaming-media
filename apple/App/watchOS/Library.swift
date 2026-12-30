import APIClient
import AVKit
import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import SwiftUI

// What the server has, without sending it to the watch first.

// Loading ----------------------------------------------------------------------------------

/// Shows the last answer at once and replaces it with the current one.
struct WatchResource<Value: Codable & Sendable & Equatable, Content: View>: View {
    let resource: Resource<Value>
    @ViewBuilder let content: (Value) -> Content
    @Environment(WatchModel.self) private var model
    @State private var value: Value?
    @State private var error: String?
    init(_ resource: Resource<Value>, @ViewBuilder content: @escaping (Value) -> Content) {
        self.resource = resource
        self.content = content
    }
    var body: some View {
        Group {
            if let value { content(value) } else if let error { WatchFailure(message: error) { await load() } } else { ProgressView() }
        }
        .task { await load() }
    }
    private func load() async {
        error = nil
        if value == nil { value = await model.cached(resource) }
        do {
            let new = try await model.fetch(resource)
            if new != value { value = new }
        } catch is CancellationError {} catch { self.error = WatchFailure.text(error) }
    }
}

struct WatchFailure: View {
    let message: String
    let retry: () async -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark").font(.title2).foregroundStyle(.secondary)
                Text(message).font(.footnote).multilineTextAlignment(.center)
                if message == Self.signedOut { NavigationLink("Sign In") { WatchServerForm() }.buttonStyle(.bordered).tint(Theme.accent) }
                Button("Try Again") { Task { await retry() } }.buttonStyle(.bordered).tint(Theme.accent)
            }
            .frame(maxWidth: .infinity)
        }
    }
    private static let signedOut = "Your session has ended. Sign in again."
    static func text(_ error: any Error) -> String {
        error as? APIError == .unauthorized ? signedOut : error.localizedDescription
    }
}

/// A list that grows as it is scrolled.
struct WatchPages<Item: Codable & Sendable & Hashable & Identifiable, Header: View, Row: View>: View where Item.ID: Sendable {
    let empty: String
    let symbol: String
    let page: (String?) -> Resource<Page<Item>>
    @ViewBuilder let header: () -> Header
    @ViewBuilder let row: (Item, _ index: Int, _ all: [Item]) -> Row
    @Environment(WatchModel.self) private var model
    @State private var items: [Item] = []
    @State private var next: String?
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var error: String?
    var body: some View {
        List {
            if !items.isEmpty { header() }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                row(item, i, items).onAppear { if i >= items.count - 20 { Task { await more() } } }
            }
            if next != nil { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .overlay {
            if items.isEmpty {
                if let error { WatchFailure(message: error) { await load() } } else if hasLoaded { ContentUnavailableView(empty, systemImage: symbol) } else { ProgressView() }
            }
        }
        .task { if !hasLoaded { await load() } }
    }
    private func load() async {
        error = nil
        if items.isEmpty, let old = await model.cached(page(nil)) { items = old.items }
        isLoading = true
        do {
            let first = try await model.fetch(page(nil))
            (items, next, hasLoaded) = (first.items, first.next, true)
        } catch is CancellationError {} catch { self.error = WatchFailure.text(error) }
        isLoading = false
    }
    private func more() async {
        guard !isLoading, let cursor = next else { return }
        isLoading = true
        if let new = try? await model.fetch(page(cursor)) {
            // Something added meanwhile may move an item to the next page.
            let known = Set(items.map(\.id))
            items += new.items.filter { !known.contains($0.id) }
            next = new.next
        }
        isLoading = false
    }
}

/// Cover, name and a second line.
struct WatchRow: View {
    let art: String?
    let title: String
    var subtitle = ""
    var symbol = "music.note"
    var size = CGSize(width: 38, height: 38)
    var fraction = 0.0
    var body: some View {
        HStack(spacing: 8) {
            Artwork(art, points: size, symbol: symbol).frame(width: size.width, height: size.height).artworkShape(6)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(2)
                if !subtitle.isEmpty { Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                if fraction > 0 { ProgressView(value: min(1, fraction)).tint(Theme.accent) }
            }
        }
    }
}

// Music ------------------------------------------------------------------------------------

struct WatchSongs: View {
    @Environment(WatchModel.self) private var model
    @State private var showsPlayer = false
    @State private var isShuffling = false
    @State private var error: String?
    var body: some View {
        WatchPages(empty: "No Songs", symbol: "music.note") { .tracks(cursor: $0, limit: 100) } header: {
            Button { Task { await shuffle() } } label: {
                Label("Shuffle All", systemImage: "shuffle").frame(maxWidth: .infinity).opacity(isShuffling ? 0 : 1).overlay { if isShuffling { ProgressView() } }
            }
            .foregroundStyle(Theme.accent).disabled(isShuffling)
            if let error { Text(error).font(.caption2).foregroundStyle(.orange) }
        } row: { track, i, all in
            WatchSongRow(track: track) {
                model.audio.play(all, startAt: i)
                showsPlayer = true
            }
        }
        .navigationTitle("Songs").navigationDestination(isPresented: $showsPlayer) { WatchPlayer() }
    }
    private func shuffle() async {
        isShuffling = true
        error = nil
        do {
            try await model.shuffleAll()
            showsPlayer = true
        } catch { self.error = WatchFailure.text(error) }
        isShuffling = false
    }
}
struct WatchSongRow: View {
    let track: Track
    let play: () -> Void
    @Environment(WatchModel.self) private var model
    @State private var failure: String?
    var body: some View {
        HStack(spacing: 2) {
            Button(action: play) {
                VStack(alignment: .leading) {
                    Text(track.title).foregroundStyle(model.audio.current?.id == track.id ? Theme.accent : .primary)
                    Text(track.artist).font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            WatchFavoriteButton(track: track, failure: $failure).buttonStyle(.icon(34, 40)).padding(.trailing, -6)
        }
        .alert(failure ?? "", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {}
    }
}
/// Only with a server: the heart is kept there.
struct WatchFavoriteButton: View {
    let track: Track
    @Binding var failure: String?
    @Environment(WatchModel.self) private var model
    var body: some View {
        if !track.isLive, let client = model.client {
            let on = model.favorites.ids.contains(track.id)
            Button(on ? "Remove from Favorites" : "Add to Favorites", systemImage: on ? "heart.fill" : "heart") {
                Task {
                    failure = nil
                    do { try await model.favorites.set([track.id], !on, client) } catch { failure = WatchFailure.text(error) }
                }
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(on ? Theme.favorite : .secondary)
            .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: on).animation(Theme.quick, value: on)
        }
    }
}
struct WatchAlbums: View {
    var body: some View {
        WatchPages(empty: "No Albums", symbol: "square.stack") { .albums(cursor: $0) } header: {} row: { album, _, _ in WatchAlbumLink(album: album) }.navigationTitle("Albums")
    }
}
struct WatchAlbumLink: View {
    let album: Album
    var body: some View {
        NavigationLink { WatchResource(.album(album.id)) { WatchTracks(title: $0.title, tracks: $0.tracks) } } label: {
            WatchRow(art: Art.artwork(album.cover), title: album.title, subtitle: album.artist, symbol: "square.stack")
        }
    }
}
struct WatchArtists: View {
    var body: some View {
        WatchPages(empty: "No Artists", symbol: "music.mic") { .artists(cursor: $0) } header: {} row: { artist, _, _ in WatchArtistLink(artist: artist) }.navigationTitle("Artists")
    }
}
struct WatchArtistLink: View {
    let artist: Artist
    var body: some View {
        NavigationLink {
            WatchResource(.artist(artist.id)) { detail in
                List {
                    if !detail.tracks.isEmpty {
                        NavigationLink { WatchTracks(title: detail.name, tracks: detail.tracks) } label: { Label("Songs", systemImage: "music.note.list") }
                    }
                    ForEach(detail.albums) { WatchAlbumLink(album: $0) }
                }
                .navigationTitle(detail.name)
            }
        } label: { WatchRow(art: Art.artwork(artist.artwork), title: artist.name, symbol: "music.mic") }
    }
}
struct WatchPlaylists: View {
    var body: some View {
        WatchResource(.playlists) { lists in
            List(lists) { list in
                NavigationLink { WatchResource(.playlist(list.id)) { WatchTracks(title: $0.name, tracks: $0.tracks.map(\.track)) } } label: {
                    WatchRow(art: Art.artwork(list.cover), title: list.name, subtitle: Formatting.count(list.tracks, "song"), symbol: "music.note.list")
                }
            }
            .overlay { if lists.isEmpty { ContentUnavailableView("No Playlists", systemImage: "music.note.list") } }
        }
        .navigationTitle("Playlists")
    }
}

// Search -----------------------------------------------------------------------------------

struct WatchSearch: View {
    @Environment(WatchModel.self) private var model
    @State private var text = ""
    @State private var found: SearchResults?
    @State private var error: String?
    @State private var showsPlayer = false
    var body: some View {
        List {
            TextField("Songs, movies…", text: $text)
            if let error { Text(error).font(.caption2).foregroundStyle(.orange) }
            if let found {
                if found.isEmpty { Text("Nothing found").foregroundStyle(.secondary).listRowBackground(Color.clear) }
                section("Songs", found.tracks) { track in
                    WatchSongRow(track: track) {
                        model.audio.play(found.tracks, startAt: found.tracks.firstIndex(of: track) ?? 0)
                        showsPlayer = true
                    }
                }
                section("Artists", found.artists) { WatchArtistLink(artist: $0) }
                section("Albums", found.albums) { WatchAlbumLink(album: $0) }
                section("Movies & TV Shows", found.titles) { WatchTitleLink(title: $0) }
            }
        }
        .navigationTitle("Search").navigationDestination(isPresented: $showsPlayer) { WatchPlayer() }
        .task(id: text) {
            let words = text.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty, let client = model.client else { return found = nil }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                let new = try await client.search(words)
                if !Task.isCancelled { (found, error) = (new, nil) }
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = WatchFailure.text(error) } }
        }
    }
    @ViewBuilder private func section<T: Identifiable>(_ name: String, _ items: [T], @ViewBuilder row: @escaping (T) -> some View) -> some View {
        if !items.isEmpty { Section(name) { ForEach(items, content: row) } }
    }
}

// Videos -----------------------------------------------------------------------------------

struct WatchVideos: View {
    @Environment(WatchModel.self) private var model
    @State private var home: Home?
    var body: some View {
        List {
            ForEach(CoreModels.Category.allCases) { category in
                NavigationLink {
                    WatchPages(empty: "No Videos", symbol: category.symbol) { .titles(category, cursor: $0) } header: {} row: { title, _, _ in WatchTitleLink(title: title) }.navigationTitle(category.title)
                } label: { Label(category.title, systemImage: category.symbol) }
            }
            NavigationLink { WatchPhotoGrid(title: "Your Videos", filter: PhotoFilter(video: true)) } label: { Label("Your Videos", systemImage: "video") }
            if let home, !home.continue.isEmpty {
                Section("Continue Watching") {
                    ForEach(home.continue) { video in
                        NavigationLink { WatchVideo(file: video.fileId) } label: {
                            WatchRow(art: Art.artwork(video.poster) ?? Art.thumb(video.fileId), title: video.title, subtitle: video.subtitle, symbol: "film", size: CGSize(width: 34, height: 51), fraction: video.fraction)
                        }
                    }
                }
            }
        }
        .navigationTitle("Videos")
        .task {
            if home == nil { home = await model.cached(.home) }
            if let new = try? await model.fetch(.home) { home = new }
        }
    }
}
struct WatchTitleLink: View {
    let title: TitleCard
    var body: some View {
        NavigationLink { WatchResource(.title(title.id)) { WatchTitle(detail: $0) } } label: {
            WatchRow(art: Art.artwork(title.poster) ?? Art.thumb(title.thumbFile), title: title.title, subtitle: title.year > 0 ? String(title.year) : "",
                     symbol: title.category.symbol, size: CGSize(width: 34, height: 51))
        }
    }
}
private struct WatchTitle: View {
    let detail: TitleDetail
    var body: some View {
        List {
            if let next = detail.nextFile {
                NavigationLink { WatchVideo(file: next.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(next.positionMs > 0 ? "Resume" : "Play", systemImage: "play.fill").foregroundStyle(Theme.accent)
                        if let e = detail.episode(for: next) { Text(Formatting.episodeCode(season: e.season, number: e.number)).font(.caption2).foregroundStyle(.secondary) }
                        if next.positionMs > 0 { ProgressView(value: next.fraction).tint(Theme.accent) }
                    }
                }
            } else { Text("No files").foregroundStyle(.secondary) }
            if detail.kind == .show {
                ForEach(detail.seasonNumbers, id: \.self) { season in
                    Section(detail.seasonName(season)) {
                        ForEach(detail.episodes.filter { $0.season == season }) { e in
                            if let file = detail.file(for: e) {
                                NavigationLink { WatchVideo(file: file.id) } label: {
                                    HStack {
                                        Text("\(e.number). \(e.name ?? "Episode \(e.number)")").lineLimit(2)
                                        Spacer(minLength: 0)
                                        if file.watched { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Watched") }
                                    }
                                }
                            }
                        }
                    }
                }
            } else if detail.files.count > 1 {
                Section("Versions") {
                    ForEach(detail.files) { file in NavigationLink { WatchVideo(file: file.id) } label: { Text(file.quality ?? file.name).lineLimit(2) } }
                }
            }
            if let overview = detail.overview, !overview.isEmpty { Text(overview).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear) }
        }
        .navigationTitle(detail.title)
    }
}

/// Plays on the speaker of the watch or on headphones. The Digital Crown changes the volume.
struct WatchVideo: View {
    let file: MediaID
    var tracksProgress = true
    var isPortrait = false
    @Environment(WatchModel.self) private var model
    @State private var session: VideoSession?
    @State private var error: String?
    var body: some View {
        ZStack {
            Color.black
            if let message = error ?? session?.error {
                WatchFailure(message: message) { if let session { session.retry() } else { await open() } }
            } else if let session {
                picture(session)
                if let text = session.overlay.text {
                    Text(text).font(.caption2.weight(.semibold)).multilineTextAlignment(.center).shadow(color: .black, radius: 2).shadow(color: .black, radius: 2)
                        .padding(.horizontal, 6).padding(.bottom, 14).frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
                }
            }
            if error == nil, session?.error == nil, session?.isLoading != false {
                VStack(spacing: 8) { ProgressView().frame(height: 30); Text("Preparing…").font(.caption2).foregroundStyle(.secondary) }.allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .task { if session == nil { await open() } }
        .onDisappear {
            session?.close()
            session = nil
        }
    }
    @ViewBuilder private func picture(_ session: VideoSession) -> some View {
        let turn = session.info.rotation ?? 0
        if turn % 360 == 0 { VideoPlayer(player: session.player) } else {
            GeometryReader { g in
                let sideways = turn % 180 != 0
                VideoPlayer(player: session.player).frame(width: sideways ? g.size.height : g.size.width, height: sideways ? g.size.width : g.size.height)
                    .rotationEffect(.degrees(Double(turn))).position(x: g.size.width / 2, y: g.size.height / 2)
            }
        }
    }
    private func open() async {
        error = nil
        do {
            let info = try await model.fetch(.playback(file))
            guard !Task.isCancelled else { return }
            // The turn chosen by the owner isn't in the file that the server converts.
            let isTurned = (info.rotation ?? 0) % 180 != 0
            session = model.video(info, tracksProgress: tracksProgress, isPortrait: isPortrait != isTurned)
        } catch is CancellationError {} catch { self.error = WatchFailure.text(error) }
    }
}

// Photos -----------------------------------------------------------------------------------

/// The timeline of the server. Photos are asked for as they come on screen, however many there are.
@Observable
final class WatchTimeline {
    private(set) var layout: PhotoTimeline?
    private(set) var photos: [Int: Photo] = [:]
    private(set) var error: String?
    @ObservationIgnored let filter: PhotoFilter
    @ObservationIgnored private var asked: Set<Int> = []
    init(_ filter: PhotoFilter) { self.filter = filter }

    func load(_ model: WatchModel) async {
        error = nil
        if layout == nil, let old = await model.cached(.buckets(filter)) { layout = PhotoTimeline(buckets: old, grouping: .month, chunkSize: 60) }
        do {
            let new = PhotoTimeline(buckets: try await model.fetch(.buckets(filter)), grouping: .month, chunkSize: 60)
            guard new != layout else { return }
            // Positions are others.
            (photos, asked) = ([:], [])
            layout = new
        } catch is CancellationError {} catch { if layout == nil { self.error = WatchFailure.text(error) } }
    }
    func need(_ index: Int, _ model: WatchModel) {
        guard photos[index] == nil, let layout, let i = layout.chunk(at: index), asked.insert(i).inserted else { return }
        let chunk = layout.chunks[i], resource = Resource.photos(filter, chunk)
        Task {
            var list = await model.cached(resource)
            if list == nil { list = try? await model.fetch(resource) }
            guard layout == self.layout else { return }
            // It is asked for again when it comes back on screen.
            guard let list else { return _ = asked.remove(i) }
            var all = photos
            for (n, photo) in list.enumerated() { all[chunk.start + n] = photo }
            photos = all
        }
    }
}

struct WatchPhotoGrid: View {
    let title: String
    @Environment(WatchModel.self) private var model
    @State private var timeline: WatchTimeline
    init(title: String, filter: PhotoFilter) {
        self.title = title
        _timeline = State(initialValue: WatchTimeline(filter))
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                ForEach(timeline.layout?.sections ?? []) { section in
                    Section {
                        ForEach(section.range, id: \.self) { cell($0) }
                    } header: {
                        Text(Formatting.section(day: section.day, grouping: .month)).font(.caption.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }
            }
        }
        .overlay {
            if let error = timeline.error { WatchFailure(message: error) { await timeline.load(model) } } else if timeline.layout == nil { ProgressView() } else if timeline.layout?.count == 0 {
                ContentUnavailableView("Nothing Here", systemImage: "photo")
            }
        }
        .navigationTitle(title).task { await timeline.load(model) }
    }
    private func cell(_ index: Int) -> some View {
        let photo = timeline.photos[index]
        return NavigationLink { WatchPhotoPager(timeline: timeline, index: index) } label: {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { Artwork(Art.thumb(photo), side: 66, symbol: "photo") }
                .overlay(alignment: .bottomTrailing) { if photo?.isVideo == true { Image(systemName: "play.fill").font(.system(size: 9)).shadow(radius: 2).padding(4) } }
                .artworkShape(5).contentShape(.rect)
        }
        .buttonStyle(.touch).accessibilityLabel(photo?.isVideo == true ? "Video" : "Photo").onAppear { timeline.need(index, model) }
    }
}

/// Turn the crown, or swipe up and down, to change photo.
private struct WatchPhotoPager: View {
    let timeline: WatchTimeline
    @State private var position: Double
    @FocusState private var isFocused: Bool
    @Environment(WatchModel.self) private var model
    @Environment(\.displayScale) private var scale
    private static let points = CGSize(width: 220, height: 256)
    init(timeline: WatchTimeline, index: Int) {
        self.timeline = timeline
        _position = State(initialValue: Double(index))
    }
    private var last: Int { max(0, (timeline.layout?.count ?? 1) - 1) }
    private var index: Int { min(last, max(0, Int(position.rounded()))) }
    var body: some View {
        let photo = timeline.photos[index]
        ZStack {
            Color.black
            // The small one is already here, so something is seen at once.
            Artwork(Art.thumb(photo), points: CGSize(width: 66, height: 66), preview: photo?.placeholder, mode: .fit).opacity(photo == nil ? 0 : 1)
            Artwork(Art.thumb(photo, .medium), points: Self.points, preview: photo?.placeholder, mode: .fit).id(index)
            if let photo, photo.isVideo {
                NavigationLink { WatchVideo(file: photo.id, tracksProgress: false, isPortrait: photo.height > photo.width) } label: {
                    Image(systemName: "play.fill").font(.title2).frame(width: 56, height: 56).background(.black.opacity(0.5), in: .circle)
                }
                .buttonStyle(.touch).accessibilityLabel("Play")
            }
        }
        .ignoresSafeArea().contentShape(.rect)
        .focusable().focused($isFocused)
        .digitalCrownRotation($position, from: 0, through: Double(last), by: 1, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
            guard abs(drag.translation.height) > abs(drag.translation.width) else { return }
            position = Double(min(last, max(0, index + (drag.translation.height < 0 ? 1 : -1))))
        })
        .onAppear { isFocused = true }
        .task(id: index) {
            for i in [index, index + 1, index - 1, index + 2] where i >= 0 && i <= last { timeline.need(i, model) }
            await model.images.prefetch([index + 1, index - 1].compactMap { i in Art.thumb(timeline.photos[i], .medium).map { ImageRequest(key: $0, points: Self.points, scale: scale) } })
        }
        .accessibilityLabel("Photo \(index + 1) of \(last + 1)")
        .accessibilityAdjustableAction { position = Double(min(last, max(0, index + ($0 == .increment ? 1 : -1)))) }
    }
}
