import APIClient
import CoreModels
import DesignSystem
import ImagePipeline
import OfflineStore
import SwiftUI

struct ListenNowView: View {
    @Environment(AppModel.self) private var app
    /// Of this device, for when the server can't be asked or doesn't keep a history.
    @State private var recent: [Track] = []
    @State private var favorites: [Track] = []
    @State private var history = Loader<MusicHistory>()
    @State private var mixes = Loader<[Mix]>()
    @State private var albums = Loader<Page<Album>>()
    @State private var playlists = Loader<[Playlist]>()
    @State private var stations: [Radio] = []

    var body: some View {
        let shared = app.isOffline ? nil : history.value
        let recent = shared?.recent ?? recent, favorites = shared.map { $0.top.count > 3 ? $0.top : [] } ?? favorites
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                OfflineBanner()
                if let list = mixes.value, !list.isEmpty {
                    Shelf("Made for You") { ForEach(list) { m in NavigationLink(value: Route.mix(m.id)) { MixCard(mix: m) }.cardButton() } }
                }
                if !stations.isEmpty {
                    Shelf("Radio") { ForEach(stations.prefix(12)) { StationCard(station: $0, list: stations).frame(width: Theme.tile) } } more: {
                        NavigationLink(value: Route.radio) { ShelfLink("Radio") }.buttonStyle(.touch)
                    }
                }
                if let items = albums.value?.items, !items.isEmpty { EditorialCards(albums: Array(items.prefix(5))) }
                if !recent.isEmpty { tracks("Recently Played", recent) }
                if !favorites.isEmpty { tracks("Heavy Rotation", favorites) }
                if let list = shared?.albums, !list.isEmpty {
                    Shelf("Albums You Play") { ForEach(list) { a in NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton().frame(width: Theme.tile) } }
                }
                if let items = albums.value?.items, !items.isEmpty {
                    Shelf("Recently Added") {
                        ForEach(items) { a in NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton().frame(width: Theme.tile) }
                    } more: { NavigationLink(value: Route.albums) { ShelfLink("Recently Added") }.buttonStyle(.touch) }
                }
                if let lists = playlists.value, !lists.isEmpty {
                    Shelf("Playlists") {
                        ForEach(lists) { p in NavigationLink(value: Route.playlist(p.id)) { PlaylistCard(playlist: p) }.cardButton().frame(width: Theme.tile) }
                    } more: { NavigationLink(value: Route.playlists) { ShelfLink("Playlists") }.buttonStyle(.touch) }
                }
                if albums.value?.items.isEmpty == true {
                    ContentUnavailableView("No Music Yet", systemImage: "music.note", description: Text("Albums appear here once your server has a music library.")).frame(maxWidth: .infinity)
                } else if albums.value == nil, let error = albums.error { Unavailable(error: error) { await load() } }
            }
            .padding(.vertical, 12)
        }
        .litBackground(Art.artwork(app.audio.current?.cover ?? mixes.value?.first?.cover ?? albums.value?.items.first?.cover))
        .navigationTitle("Listen Now")
        .task(id: ReloadKey(key: app.audio.current.map { "\($0.id)" } ?? "", revision: app.revision, offline: app.isOffline)) { await load() }
        #if !os(tvOS)
        .refreshable { await load() }
        #endif
    }

    private func load() async {
        recent = await app.store.recentlyPlayed(server: app.serverID)
        // One play isn't a habit.
        let most = await app.store.mostPlayed(server: app.serverID, limit: 20)
        favorites = most.count > 3 ? most : []
        async let a: Void = albums.load(.albums(sort: .added, limit: 30), app)
        async let b: Void = playlists.load(.playlists, app)
        async let c: Void = history.load(.musicHistory, app)
        async let d: Void = mixes.load(.mixes, app)
        let found = await app.stations().list
        if found != stations { stations = found }
        _ = await (a, b, c, d)
    }
    private func tracks(_ title: String, _ list: [Track]) -> some View {
        Shelf(title) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                Button { app.audio.play(list, startAt: i) } label: {
                    MediaCard(art: Art.artwork(t.cover), title: t.title, subtitle: t.artist, size: CGSize(width: Theme.tile, height: Theme.tile), symbol: "music.note")
                }
                .cardButton().frame(width: Theme.tile)
                .contextMenu { TrackMenu(tracks: [t]) }
            }
        }
    }
}

/// Tall cards tinted with the colors of each cover.
struct EditorialCards: View {
    let albums: [Album]
    private let width: CGFloat = Theme.tile * 1.7
    var body: some View {
        Shelf("Fresh Picks") {
            ForEach(albums) { album in
                NavigationLink(value: Route.album(album.id)) {
                    PaletteReader(Art.artwork(album.cover)) { palette in
                        VStack(alignment: .leading, spacing: 0) {
                            Artwork(Art.artwork(album.cover), side: width).frame(width: width, height: width)
                            VStack(alignment: .leading, spacing: 3) {
                                Text((album.genre ?? "Album").uppercased()).font(.caption2.weight(.semibold)).tracking(0.6).opacity(0.7)
                                Text(album.title).font(.headline)
                                Text(album.artist).font(.subheadline).opacity(0.8)
                            }
                            .lineLimit(1).foregroundStyle(.white).padding(14).frame(width: width, alignment: .leading)
                            .background(Color((palette?.primary ?? .init(0.2, 0.2, 0.22)).limited(to: 0.16)))
                        }
                        .artworkShape(Theme.Radius.large).cardHighlight()
                    }
                }
                .cardButton()
            }
        }
    }
}

/// Square with the name over the cover.
struct MixCard: View {
    let mix: Mix
    private let side = Theme.tile * 1.12
    var body: some View {
        Artwork(Art.artwork(mix.cover), side: side, symbol: "music.note.list").frame(width: side, height: side)
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.75), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mix.name).font(.headline).lineLimit(3).minimumScaleFactor(0.8)
                    Text(Formatting.count(mix.tracks, "song")).font(.footnote).opacity(0.8)
                }
                .multilineTextAlignment(.leading).foregroundStyle(.white).padding(14)
            }
            .artworkShape(Theme.Radius.large).cardHighlight()
            .accessibilityElement(children: .combine)
    }
}

/// Playlist that the server makes from what is played. It can't be changed, but it can be saved as a normal one.
struct MixView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        ResourceView(.mix(id), isRecent: true) { mix, _ in
            List {
                CollectionHeader(art: Art.artwork(mix.tracks.first?.cover), title: mix.name, subtitle: "",
                                 detail: "\(Formatting.count(Int64(mix.tracks.count), "song")), \(Formatting.duration(ms: mix.tracks.reduce(0) { $0 + $1.durationMs }))",
                                 symbol: "music.note.list", tracks: mix.tracks) { EmptyView() }
                    .plainRow().listRowInsets(EdgeInsets())
                ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { app.audio.play(mix.tracks, startAt: i) } }
            }
            .listStyle(.plain)
            .litBackground(Art.artwork(mix.tracks.first?.cover))
            .navigationTitle(mix.name)
            .toolbar { Menu("More", systemImage: "ellipsis") { TrackMenu(tracks: mix.tracks) } }
        }
        .inlineTitle()
    }
}

struct PlaylistCard: View {
    let playlist: Playlist
    var body: some View {
        MediaCard(art: Art.artwork(playlist.cover), title: playlist.name, subtitle: Formatting.count(playlist.tracks, "song"),
                  size: CGSize(width: Theme.tile, height: Theme.tile), symbol: playlist.favorites == true ? "heart.fill" : "music.note.list")
    }
}

/// Library tab of the iPhone: rows with icons and the latest albums below.
struct MusicLibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var albums = PagedLoader<Album>()
    private let rows: [(String, String, Route)] = [
        ("Playlists", "music.note.list", .playlists), ("Artists", "music.mic", .artists), ("Albums", "square.stack", .albums),
        ("Radio", Place.radio.symbol, .radio), ("Songs", "music.note", .songs), ("Genres", "guitars", .genres), ("Folders", "folder", .musicFolder(path: nil, name: "Folders")),
        ("Downloads", "arrow.down.circle", .downloads), ("Watch Sync", "applewatch", .watchSync),
    ]
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(rows, id: \.0) { name, symbol, route in
                        NavigationLink(value: route) {
                            HStack(spacing: 12) {
                                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent).frame(width: 26)
                                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16).frame(height: 54)
                            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 16, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.07), lineWidth: 0.7) }
                            .contentShape(.rect)
                        }
                        .cardButton()
                    }
                }
                .padding(.horizontal, Theme.margin)
                Text("Recently Added").font(.shelfTitle).padding(.horizontal, Theme.margin).padding(.top, 28).padding(.bottom, 14)
                AlbumGrid(loader: albums, minimum: 150)
            }
            .padding(.bottom, 16)
        }
        .task(id: ReloadKey(key: "added", revision: app.revision, offline: app.isOffline)) { await albums.reload(app) { .albums(sort: .added, cursor: $0) } }
    }
}

struct AlbumGrid: View {
    let loader: PagedLoader<Album>
    var minimum: CGFloat = Theme.tile
    @Environment(AppModel.self) private var app
    var body: some View {
        let trigger = loader.trigger
        CardGrid(minimum: minimum) {
            ForEach(loader.items) { a in
                NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton()
                    .onAppear { if a.id == trigger { Task { await loader.loadMore(app) } } }
            }
        }
    }
}

/// States of a screen made of pages.
struct PagedScreen<Item: Codable & Sendable & Hashable & Identifiable, Content: View>: View where Item.ID: Sendable {
    let loader: PagedLoader<Item>
    let empty: (String, String)
    @ViewBuilder let content: Content
    var body: some View {
        if !loader.items.isEmpty { content } else if let error = loader.error { Unavailable(error: error) } else if loader.hasLoaded {
            ContentUnavailableView(empty.0, systemImage: empty.1)
        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
}

struct AlbumsView: View {
    @State var sort = AlbumSort.title
    @State private var loader = PagedLoader<Album>()
    @Environment(AppModel.self) private var app
    var body: some View {
        PagedScreen(loader: loader, empty: ("No Albums", "square.stack")) { ScrollView { AlbumGrid(loader: loader).padding(.vertical, 12) } }
            .navigationTitle("Albums")
            .toolbar { Picker("Sort", selection: $sort) { ForEach(AlbumSort.allCases) { Text($0.label).tag($0) } }.pickerStyle(.menu) }
            .task(id: ReloadKey(key: sort.rawValue, revision: app.revision, offline: app.isOffline)) { await loader.reload(app) { [sort] in .albums(sort: sort, cursor: $0) } }
    }
}

struct ArtistsView: View {
    @State private var loader = PagedLoader<Artist>()
    @Environment(AppModel.self) private var app
    var body: some View {
        PagedScreen(loader: loader, empty: ("No Artists", "music.mic")) {
            let trigger = loader.trigger
            #if os(iOS)
            List(loader.items) { a in
                NavigationLink(value: Route.artist(a.id)) {
                    HStack(spacing: 14) {
                        Artwork(Art.artwork(a.artwork), side: 48, symbol: "music.mic").frame(width: 48, height: 48).artworkShape(24)
                        VStack(alignment: .leading) { Text(a.name); Text(Formatting.count(a.albums, "album")).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                .onAppear { if a.id == trigger { Task { await loader.loadMore(app) } } }
            }
            .listStyle(.plain)
            #else
            ScrollView {
                CardGrid {
                    ForEach(loader.items) { a in
                        NavigationLink(value: Route.artist(a.id)) {
                            MediaCard(art: Art.artwork(a.artwork), title: a.name, subtitle: Formatting.count(a.albums, "album"),
                                      size: CGSize(width: Theme.tile, height: Theme.tile), symbol: "music.mic", circular: true)
                        }
                        .cardButton().onAppear { if a.id == trigger { Task { await loader.loadMore(app) } } }
                    }
                }
                .padding(.vertical, 12)
            }
            #endif
        }
        .navigationTitle("Artists")
        .task(id: ReloadKey(key: "", revision: app.revision, offline: app.isOffline)) { await loader.reload(app) { .artists(cursor: $0) } }
    }
}

struct SongsView: View {
    @State private var loader = PagedLoader<Track>()
    @Environment(AppModel.self) private var app
    var body: some View {
        PagedScreen(loader: loader, empty: ("No Songs", "music.note")) {
            let trigger = loader.trigger
            List {
                PlayButtons(tracks: loader.items).plainRow()
                ForEach(Array(loader.items.enumerated()), id: \.element.id) { i, t in
                    TrackRow(track: t) { app.audio.play(loader.items, startAt: i) }
                        .onAppear { if t.id == trigger { Task { await loader.loadMore(app) } } }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("Songs")
        .task(id: ReloadKey(key: "", revision: app.revision, offline: app.isOffline)) { await loader.reload(app) { .tracks(cursor: $0) } }
    }
}

extension View {
    func plainRow() -> some View {
        #if os(tvOS)
        listRowBackground(Color.clear)
        #else
        listRowSeparator(.hidden).listRowBackground(Color.clear)
        #endif
    }
}

struct GenresView: View {
    var body: some View {
        ResourceView(.genres) { genres, _ in
            if genres.isEmpty { ContentUnavailableView("No Genres", systemImage: "guitars") } else {
                List(genres) { g in
                    NavigationLink(value: Route.genre(g.name)) {
                        LabeledContent(g.name) { Text(Formatting.count(g.tracks, "song")) }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Genres")
    }
}

struct GenreView: View {
    let name: String
    @State private var albums = PagedLoader<Album>()
    @State private var songs = PagedLoader<Track>()
    @Environment(AppModel.self) private var app
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !albums.items.isEmpty {
                    Shelf("Albums") {
                        let trigger = albums.trigger
                        ForEach(albums.items) { a in
                            NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton().frame(width: Theme.tile)
                                .onAppear { if a.id == trigger { Task { await albums.loadMore(app) } } }
                        }
                    }
                }
                PlayButtons(tracks: songs.items).padding(.horizontal, Theme.margin)
                let trigger = songs.trigger
                LazyVStack(spacing: 14) {
                    ForEach(Array(songs.items.enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t) { app.audio.play(songs.items, startAt: i) }
                            .onAppear { if t.id == trigger { Task { await songs.loadMore(app) } } }
                    }
                }
                .padding(.horizontal, Theme.margin)
                if songs.items.isEmpty, let error = songs.error { Unavailable(error: error) }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(name)
        .task(id: ReloadKey(key: name, revision: app.revision, offline: app.isOffline)) {
            await albums.reload(app) { [name] in .albums(genre: name, cursor: $0) }
            await songs.reload(app) { [name] in .tracks(genre: name, cursor: $0) }
        }
    }
}

struct MusicFolderView: View {
    let path: String?
    let name: String
    @Environment(AppModel.self) private var app
    var body: some View {
        ResourceView(.musicFolder(path)) { listing, _ in
            List {
                if !listing.tracks.isEmpty { PlayButtons(tracks: listing.tracks).plainRow() }
                ForEach(listing.folders) { f in
                    NavigationLink(value: Route.musicFolder(path: f.path, name: f.name)) {
                        LabeledContent { Text(f.count.formatted()) } label: { Label(f.name, systemImage: "folder.fill") }
                    }
                }
                ForEach(Array(listing.tracks.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { app.audio.play(listing.tracks, startAt: i) } }
            }
            .listStyle(.plain)
            .overlay { if listing.folders.isEmpty, listing.tracks.isEmpty { ContentUnavailableView("Empty Folder", systemImage: "folder") } }
        }
        .navigationTitle(name)
    }
}

/// Cover, names and buttons at the top of an album or playlist.
struct CollectionHeader<Actions: View>: View {
    let art: String?
    let title: String
    let subtitle: String
    let detail: String
    var symbol = "music.note"
    var onSubtitle: (() -> Void)?
    let tracks: [Track]
    @ViewBuilder let actions: Actions
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var isWide: Bool { width == .regular }
    #else
    private let isWide = true
    #endif

    var body: some View {
        let side: CGFloat = isWide ? Theme.tile * 1.5 : 250
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 30)) : AnyLayout(VStackLayout(spacing: 18))
        layout {
            Artwork(art, side: side, symbol: symbol).frame(width: side, height: side).artworkShape(20).shadow(color: .black.opacity(0.35), radius: 30, y: 16)
            VStack(alignment: isWide ? .leading : .center, spacing: 5) {
                Text(title).font(.system(isWide ? .largeTitle : .title2, weight: .bold)).lineLimit(3)
                if !subtitle.isEmpty {
                    Button { onSubtitle?() } label: { Text(subtitle).font(.title3).foregroundStyle(Theme.accent) }.buttonStyle(.touch).disabled(onSubtitle == nil)
                }
                Text(detail).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    PlayButtons(tracks: tracks)
                    if isWide { actions }
                }
                .padding(.top, 14)
            }
            .multilineTextAlignment(isWide ? .leading : .center)
            .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        }
        .padding(.horizontal, Theme.margin).padding(.vertical, 16)
    }
}

struct AlbumView: View {
    let id: MediaID
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        ResourceView(.album(id)) { album, _ in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    CollectionHeader(art: Art.artwork(album.cover), title: album.title, subtitle: album.artist,
                                     detail: [album.genre, album.year > 0 ? String(album.year) : nil].compactMap(\.self).joined(separator: " · "),
                                     onSubtitle: { nav.push(.artist(album.artistId)) }, tracks: album.tracks) { menu(album) }
                    ForEach(Array(album.tracks.enumerated()), id: \.element.id) { i, t in
                        if album.hasSeveralDiscs, i == 0 || album.tracks[i - 1].discNo != t.discNo {
                            Text("Disc \(t.discNo)").font(.headline).foregroundStyle(.secondary).padding(.horizontal, Theme.margin).padding(.vertical, 12)
                        }
                        TrackRow(track: t, leading: .number, showsArtist: t.artistId != album.artistId) { app.audio.play(album.tracks, startAt: i) }
                            .padding(.vertical, 11).padding(.horizontal, Theme.margin)
                        Divider().padding(.leading, Theme.margin + 40)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        if album.year > 0 { Text(String(album.year)) }
                        Text("\(Formatting.count(Int64(album.tracks.count), "song")), \(Formatting.duration(ms: album.durationMs))")
                        if let ext = album.tracks.first?.ext { Text(AudioFormat.lossless.contains(ext) ? "Lossless · \(ext.uppercased())" : ext.uppercased()) }
                    }
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Theme.margin).padding(.vertical, 18)
                }
            }
            .litBackground(Art.artwork(album.cover))
            .navigationTitle(album.title)
            .toolbar { ToolbarItemGroup(placement: .primaryAction) { menu(album) } }
        }
        .inlineTitle()
    }

    @ViewBuilder private func menu(_ album: AlbumDetail) -> some View {
        GroupDownloadButton(kind: .album, key: "\(album.id)") { await app.download(album: album) }.labelStyle(.iconOnly)
        Menu("More", systemImage: "ellipsis") {
            TrackMenu(tracks: album.tracks)
            #if os(iOS)
            SendToWatchButton { app.watch.send(tracks: album.tracks, collection: WatchCollection(id: "album-\(album.id)", name: album.title, subtitle: album.artist, tracks: album.tracks.map(\.id))) }
            #endif
            Button("Go to Artist", systemImage: "music.mic") { nav.push(.artist(album.artistId)) }
            #if !os(tvOS)
            Button("Edit Album…", systemImage: "pencil") { nav.sheet = .edit(.album(album.id)) }.disabled(app.isOffline)
            #endif
        }
        .labelStyle(.iconOnly)
    }
}

struct ArtistView: View {
    let id: MediaID
    @Environment(AppModel.self) private var app
    @State private var showsBio = false
    @State private var showsAll = false
    var body: some View {
        ResourceView(.artist(id)) { artist, _ in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    header(artist)
                    if !artist.tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("Songs").font(.shelfTitle)
                                Spacer()
                                if artist.tracks.count > 6 { Button(showsAll ? "Show Less" : "Show All") { withAnimation(Theme.spring) { showsAll.toggle() } }.tint(Theme.accent) }
                            }
                            ForEach(Array(artist.tracks.prefix(showsAll ? .max : 6).enumerated()), id: \.element.id) { i, t in
                                TrackRow(track: t, showsArtist: false) { app.audio.play(artist.tracks, startAt: i) }
                            }
                        }
                        .padding(.horizontal, Theme.margin)
                    }
                    Shelf("Albums") {
                        ForEach(artist.albums) { a in
                            NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a, showsYear: a.artistId == artist.id) }.cardButton().frame(width: Theme.tile)
                        }
                    }
                    if let bio = artist.bio, !bio.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("About").font(.shelfTitle)
                            Text(bio).lineLimit(showsBio ? nil : 5).foregroundStyle(.secondary)
                            Button(showsBio ? "Less" : "More") { withAnimation { showsBio.toggle() } }.tint(Theme.accent)
                        }
                        .padding(.horizontal, Theme.margin)
                    }
                }
                .padding(.bottom, 24)
            }
            .navigationTitle(artist.name)
            #if os(iOS)
            .ignoresSafeArea(edges: .top)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .principal) { Text("") } }
            #endif
        }
        .inlineTitle()
    }
    private func header(_ artist: ArtistDetail) -> some View {
        Artwork(Art.artwork(artist.image ?? artist.albums.first?.cover), points: CGSize(width: 900, height: 420), symbol: "music.mic")
            .frame(height: 400)
            .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.35), .init(color: .black.opacity(0.75), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(artist.name).font(.system(size: 38, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                    PlayButtons(tracks: artist.tracks).environment(\.colorScheme, .dark)
                }
                .padding(Theme.margin)
            }
    }
}

struct PlaylistsView: View {
    @Environment(AppModel.self) private var app
    @State private var isNaming = false
    @State private var name = ""
    var body: some View {
        ResourceView(.playlists) { lists, _ in
            ScrollView {
                CardGrid { ForEach(lists) { p in NavigationLink(value: Route.playlist(p.id)) { PlaylistCard(playlist: p) }.cardButton() } }.padding(.vertical, 12)
            }
            .overlay { if lists.isEmpty { ContentUnavailableView("No Playlists", systemImage: "music.note.list", description: Text("Create one, or add songs from their menu.")) } }
        }
        .navigationTitle("Playlists")
        .toolbar { Button("New Playlist", systemImage: "plus") { name = ""; isNaming = true }.disabled(app.isOffline) }
        .alert("New Playlist", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { if await app.attempt("Playlist created", { _ = try await $0.createPlaylist(name) }) { app.contentsChanged() } } }
        }
    }
}

struct PlaylistView: View {
    let id: MediaID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""

    var body: some View {
        ResourceView(.playlist(id)) { list, loader in
            let tracks = list.tracks.map(\.track)
            List {
                CollectionHeader(art: Art.artwork(tracks.first?.cover), title: list.name, subtitle: "",
                                 detail: "\(Formatting.count(Int64(tracks.count), "song")), \(Formatting.duration(ms: tracks.reduce(0) { $0 + $1.durationMs }))",
                                 symbol: "music.note.list", tracks: tracks) { EmptyView() }
                    .plainRow().listRowInsets(EdgeInsets())
                ForEach(Array(list.tracks.enumerated()), id: \.element.id) { i, entry in TrackRow(track: entry.track) { app.audio.play(tracks, startAt: i) } }
                    .onMove { from, to in change(loader) { $0.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { at in change(loader) { $0.remove(atOffsets: at) } }
                    .moveDisabled(app.isOffline).deleteDisabled(app.isOffline)
            }
            .listStyle(.plain)
            .litBackground(Art.artwork(tracks.first?.cover))
            .navigationTitle(list.name)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    GroupDownloadButton(kind: .playlist, key: "\(id)") { await app.download(playlist: list) }.labelStyle(.iconOnly)
                    Menu("More", systemImage: "ellipsis") {
                        TrackMenu(tracks: tracks)
                        #if os(iOS)
                        SendToWatchButton { app.watch.send(tracks: tracks, collection: WatchCollection(id: "playlist-\(id)", name: list.name, subtitle: Formatting.count(Int64(tracks.count), "song"), tracks: tracks.map(\.id))) }
                        #endif
                        Divider()
                        Button("Rename…", systemImage: "pencil") { name = list.name; isRenaming = true }
                        Button("Delete Playlist", systemImage: "trash", role: .destructive) { isDeleting = true }
                    }
                }
            }
        }
        .inlineTitle()
        .alert("Rename Playlist", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { if await app.attempt(nil, { try await $0.renamePlaylist(id, name) }) { app.contentsChanged() } } }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                Task {
                    guard await app.attempt("Playlist deleted", { try await $0.deletePlaylist(id) }) else { return }
                    app.contentsChanged()
                    dismiss()
                }
            }
        } message: { Text("The songs stay in your library.") }
    }

    /// Shows the new order at once and goes back if the server refuses it.
    private func change(_ loader: Loader<PlaylistDetail>, _ edit: (inout [PlaylistEntry]) -> Void) {
        loader.update { edit(&$0.tracks) }
        guard let ids = loader.value?.tracks.map(\.track.id) else { return }
        Task {
            await app.attempt(nil) { try await $0.setPlaylist(id, tracks: ids) }
            await loader.load(.playlist(id), app)
            await app.loadFavorites()
        }
    }
}

struct AddToPlaylistView: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        NavigationStack {
            ResourceView(.playlists) { lists, _ in
                List {
                    SwiftUI.Section("New Playlist") {
                        HStack {
                            TextField("Name", text: $name)
                            Button("Create") { add("Added to \(name)") { [name, ids] in _ = try await $0.createPlaylist(name, tracks: ids) } }
                                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    SwiftUI.Section("Your Playlists") {
                        ForEach(lists) { p in
                            Button { add("Added to \(p.name)") { [ids] in try await $0.add(ids, toPlaylist: p.id) } } label: {
                                HStack(spacing: 12) {
                                    Artwork(Art.artwork(p.cover), side: 44, symbol: "music.note.list").frame(width: 44, height: 44).artworkShape(Theme.Radius.small)
                                    VStack(alignment: .leading) { Text(p.name); Text(Formatting.count(p.tracks, "song")).font(.footnote).foregroundStyle(.secondary) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                            #if !os(tvOS)
                            .buttonStyle(.touch)
                            #endif
                        }
                    }
                }
            }
            .navigationTitle("Add to Playlist").inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 420, height: 480)
        #endif
    }
    private var ids: [MediaID] { tracks.map(\.id) }
    private func add(_ message: String, _ action: @escaping (APIClient) async throws -> Void) {
        Task {
            if await app.attempt(message, action) { app.contentsChanged() }
            dismiss()
        }
    }
}
