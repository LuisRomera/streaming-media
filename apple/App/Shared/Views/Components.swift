import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import OfflineStore
import SwiftUI

extension View {
    /// Style of the cards of a shelf or a grid.
    @ViewBuilder func cardButton() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.pressable)
        #endif
    }
    /// Lifts the artwork with parallax on Apple TV.
    @ViewBuilder func cardHighlight() -> some View {
        #if os(tvOS)
        hoverEffect(.highlight)
        #else
        self
        #endif
    }
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

/// Image with a title and a subtitle under it.
struct MediaCard<Overlay: View>: View {
    let art: String?
    let title: String
    let subtitle: String?
    let size: CGSize
    var symbol = "photo"
    var circular = false
    @ViewBuilder var overlay: Overlay
    private var shape: AnyShape { circular ? AnyShape(Circle()) : AnyShape(.rect(cornerRadius: Theme.Radius.card, style: .continuous)) }

    var body: some View {
        VStack(alignment: circular ? .center : .leading, spacing: 7) {
            Artwork(art, points: size, symbol: symbol)
                .overlay { overlay }
                .aspectRatio(size.width / size.height, contentMode: .fit)
                .clipShape(shape)
                .overlay { shape.stroke(.primary.opacity(0.1), lineWidth: 0.7) }
                .cardHighlight()
            VStack(alignment: circular ? .center : .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
extension MediaCard where Overlay == EmptyView {
    init(art: String?, title: String, subtitle: String?, size: CGSize, symbol: String = "photo", circular: Bool = false) {
        self.init(art: art, title: title, subtitle: subtitle, size: size, symbol: symbol, circular: circular) { EmptyView() }
    }
}

struct AlbumCard: View {
    let album: Album
    var width = Theme.tile
    var showsYear = false
    var body: some View {
        MediaCard(art: Art.artwork(album.cover), title: album.title, subtitle: showsYear && album.year > 0 ? String(album.year) : album.artist,
                  size: CGSize(width: width, height: width), symbol: "music.note")
    }
}

struct PosterCard: View {
    let card: TitleCard
    var width = Theme.tile * 0.86
    var body: some View {
        MediaCard(art: Art.artwork(card.poster) ?? Art.thumb(card.thumbFile, .medium), title: card.title,
                  subtitle: card.kind == .show ? Formatting.count(card.total, "episode") : card.year > 0 ? String(card.year) : nil,
                  size: CGSize(width: width, height: width * 1.5), symbol: card.category.symbol) {
            if card.isWatched {
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(Theme.onAccent, Theme.accent)
                    .font(.title3).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .accessibilityLabel("Watched")
            }
        }
    }
}

struct PlayableCard: View {
    let item: Playable
    var width = Theme.tile * 1.6
    var body: some View {
        MediaCard(art: Art.artwork(item.still ?? item.backdrop) ?? Art.thumb(item.fileId, .medium), title: item.title, subtitle: item.subtitle,
                  size: CGSize(width: width, height: width * 9 / 16), symbol: "play.rectangle") {
            ZStack(alignment: .bottom) {
                Image(systemName: "play.fill").font(.title3).foregroundStyle(.white).frame(width: 48, height: 48)
                    .background(.black.opacity(0.38), in: .circle).overlay { Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.7) }.frame(maxHeight: .infinity)
                if item.positionMs > 0 { ProgressLine(item.fraction).padding(10) }
            }
        }
    }
}

struct TrackRow: View {
    enum Leading { case number, artwork }
    let track: Track
    var leading = Leading.artwork
    var showsArtist = true
    var action: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let isCurrent = app.audio.current?.id == track.id
        let download = app.downloads.item(track.id)
        let unavailable = app.isOffline && download?.state != .finished
        HStack(spacing: 4) {
            Button(action: action) { content(isCurrent, download).contentShape(.rect).opacity(unavailable ? 0.4 : 1) }
                #if !os(tvOS)
                .buttonStyle(.touch)
                #endif
                .disabled(unavailable)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            // With a remote it would be one more stop in each row: there it is in the menu.
            #if !os(tvOS)
            if !track.isLive {
                FavoriteButton(track: track, isInList: true).buttonStyle(.icon(44, 44)).disabled(app.isOffline).padding(.trailing, -12)
            }
            #endif
        }
        .contextMenu { TrackMenu(tracks: [track]) }
    }

    private func content(_ isCurrent: Bool, _ download: DownloadItem?) -> some View {
        HStack(spacing: 12) {
            switch leading {
            case .number:
                Group { if isCurrent { PlayingIndicator(isPlaying: app.audio.isPlaying) } else { Text(track.trackNo > 0 ? "\(track.trackNo)" : "–").foregroundStyle(.secondary).monospacedDigit() } }
                    .frame(width: 28)
            case .artwork:
                Artwork(Art.artwork(track.cover), side: 46).frame(width: 46, height: 46).artworkShape(Theme.Radius.small)
                    .overlay { if isCurrent { RoundedRectangle(cornerRadius: Theme.Radius.small).fill(.black.opacity(0.5)).overlay { PlayingIndicator(isPlaying: app.audio.isPlaying) } } }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).foregroundStyle(isCurrent ? Theme.accent : .primary)
                if showsArtist { Text(track.artist).font(.footnote).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            #if os(tvOS)
            if app.favorites.ids.contains(track.id) { Image(systemName: "heart.fill").font(.caption).foregroundStyle(Theme.favorite).accessibilityLabel("Favorite") }
            #endif
            if let download { DownloadBadge(item: download) }
            Text(Formatting.clock(track.seconds)).font(.time).foregroundStyle(.secondary)
        }
    }
}

/// State of a download next to its row.
struct DownloadBadge: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var app
    var body: some View {
        switch item.state {
        case .finished: Image(systemName: "arrow.down.circle.fill").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("Downloaded")
        case .failed: Image(systemName: "exclamationmark.circle").font(.footnote).foregroundStyle(.orange).accessibilityLabel("Download failed")
        case .paused: Image(systemName: "pause.circle").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("Download paused")
        case .queued, .downloading: ProgressRing(progress: app.downloads.progress(of: item.id)).frame(width: 16, height: 16)
        }
    }
}
struct ProgressRing: View {
    let progress: DownloadProgress
    var body: some View {
        Circle().stroke(.quaternary, lineWidth: 2.5)
            .overlay { Circle().trim(from: 0, to: max(0.03, progress.fraction)).stroke(Theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
            .accessibilityLabel("Downloading").accessibilityValue(progress.fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// Adds the song to the playlist of favorites, or removes it. Radio stations don't have it.
struct FavoriteButton: View {
    let track: Track
    /// Softer, and without a message for each one when several are added.
    var isInList = false
    @Environment(AppModel.self) private var app
    var body: some View {
        let on = app.favorites.ids.contains(track.id)
        Button(on ? "Remove from Favorites" : "Add to Favorites", systemImage: on ? "heart.fill" : "heart") { app.setFavorite([track], !on, isQuiet: isInList) }
            .labelStyle(.iconOnly)
            .foregroundStyle(on ? AnyShapeStyle(Theme.favorite) : AnyShapeStyle(isInList ? .secondary : .primary))
            .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: on).animation(Theme.quick, value: on)
    }
}

struct TrackMenu: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { app.audio.playNext(tracks) }
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { app.audio.playLast(tracks) }
        let isFavorite = app.favorites.contains(tracks)
        Button(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "heart.slash" : "heart") { app.setFavorite(tracks, !isFavorite) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { nav.sheet = .addToPlaylist(tracks) }
        if let track = tracks.first, tracks.count == 1 {
            Divider()
            if DownloadManager.isSupported {
                if let item = app.downloads.item(track.id) {
                    Button("Remove Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove([item.id]) } }
                } else {
                    Button("Download", systemImage: "arrow.down.circle") { Task { await app.download(track: track) } }.disabled(app.isOffline)
                }
            }
            #if os(iOS)
            SendToWatchButton { app.watch.send(tracks: [track], collection: nil) }
            #endif
            Divider()
            Button("Go to Album", systemImage: "square.stack") { nav.push(.album(track.albumId)) }
            Button("Go to Artist", systemImage: "music.mic") { nav.push(.artist(track.artistId)) }
            #if !os(tvOS)
            Button("Edit Details…", systemImage: "pencil") { nav.sheet = .edit(.file(track.id)) }.disabled(app.isOffline)
            #endif
        }
    }
}

/// Starts, shows or removes the download of a whole album, playlist, season...
struct GroupDownloadButton: View {
    let kind: DownloadGroup.Kind
    let key: String
    var compact = true
    let start: () async -> Void
    @Environment(AppModel.self) private var app
    @State private var confirms = false

    var body: some View {
        if DownloadManager.isSupported {
            let group = app.group(kind, key), items = group.map(app.downloads.items(in:)) ?? []
            let done = !items.isEmpty && items.allSatisfy { $0.state == .finished }, active = items.contains { $0.state.isActive }
            Button {
                if done || active { confirms = true } else { Task { await start() } }
            } label: {
                Label {
                    Text(done ? "Downloaded" : active ? "Downloading" : "Download")
                } icon: {
                    if active {
                        ProgressView(value: Double(items.count { $0.state == .finished }) + items.filter(\.state.isActive).reduce(0) { $0 + app.downloads.progress(of: $1.id).fraction }, total: Double(max(1, items.count)))
                            .progressViewStyle(.circular).controlSize(.small)
                    } else { Image(systemName: done ? "checkmark.circle.fill" : "arrow.down.circle") }
                }
            }
            .disabled(!done && !active && app.isOffline)
            .confirmationDialog("Remove this download?", isPresented: $confirms, titleVisibility: .visible) {
                Button("Remove Download", role: .destructive) { if let group { Task { await app.downloads.remove(group) } } }
            } message: { Text("It stays on your server.") }
        }
    }
}

struct PlayButtons: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var app
    private var playable: [Track] { app.isOffline ? tracks.filter { app.downloads.isDownloaded($0.id) } : tracks }
    var body: some View {
        HStack(spacing: 14) {
            Button { app.audio.play(playable) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }.buttonStyle(.prominentPill)
            Button { app.audio.play(playable, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }.buttonStyle(.pill)
        }
        .disabled(playable.isEmpty)
        .frame(maxWidth: 460)
    }
}

/// Small notices at the top of the window.
/// Photos or videos that the person is about to delete.
struct PendingDeletion {
    /// "this photo", "“Aurora”", "3 items"
    var name: String
    var detail: String?
    var files: [MediaID]

    static func photos(_ photos: [Photo]) -> Self {
        .init(name: photos.count == 1 ? photos[0].isVideo ? "this video" : "this photo" : "\(photos.count) items", files: photos.map(\.id))
    }
}
extension View {
    /// Asks before moving files to the trash of the server. `done` gets the ones that are gone.
    func confirmDeletion(_ pending: Binding<PendingDeletion?>, done: @escaping (Set<MediaID>) -> Void) -> some View { modifier(DeletionDialog(pending: pending, done: done)) }
}
private struct DeletionDialog: ViewModifier {
    @Binding var pending: PendingDeletion?
    let done: (Set<MediaID>) -> Void
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        content.confirmationDialog("Delete \(pending?.name ?? "")?", isPresented: Binding { pending != nil } set: { if !$0 { pending = nil } }, titleVisibility: .visible, presenting: pending) { item in
            Button("Move to Trash", role: .destructive) {
                Task {
                    let gone = await app.delete(item.files)
                    guard !gone.isEmpty else { return }
                    done(gone)
                    app.contentsChanged()
                }
            }
        } message: { Text([$0.detail, "It will be deleted from your server. You can recover it from its trash for 30 days."].compactMap(\.self).joined(separator: "\n")) }
    }
}

struct ToastOverlay: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack {
            if let toast = app.toast {
                Label(toast.message, systemImage: toast.symbol)
                    .font(.subheadline.weight(.medium)).lineLimit(toast.isError ? 6 : 3)
                    .foregroundStyle(toast.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .floatingSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(.horizontal, 20).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.toast = nil }
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.message).post()
                        try? await Task.sleep(for: .seconds(toast.isError ? 5 : 2.5))
                        if !Task.isCancelled, app.toast?.id == toast.id { app.toast = nil }
                    }
            }
            Spacer()
        }
        .animation(Theme.spring, value: app.toast)
        .allowsHitTesting(app.toast != nil)
    }
}

/// Reminds that only saved content is available.
struct OfflineBanner: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.isOffline {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                Text(app.offlineMode ? "Offline Mode" : "Server not reachable").fontWeight(.medium)
                if app.pendingChanges > 0 { Text("· \(app.pendingChanges) to sync").foregroundStyle(.secondary) }
                Spacer()
                if app.offlineMode { Button("Go Online") { app.offlineMode = false } } else { Button("Retry") { Task { await app.checkServer() } } }
            }
            .font(.footnote)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, Theme.margin)
        }
    }
}

/// Grid of cards that fits the width.
struct CardGrid<Content: View>: View {
    var minimum: CGFloat = Theme.tile
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: Theme.gutter, alignment: .top)], spacing: Theme.gutter * 1.5) { content }
            .padding(.horizontal, Theme.margin)
    }
}

/// Destination of every route.
struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .title(let id): TitleView(id: id)
        case .titles(let c): TitlesView(category: c)
        case .album(let id): AlbumView(id: id)
        case .artist(let id): ArtistView(id: id)
        case .playlist(let id): PlaylistView(id: id)
        case .genre(let name): GenreView(name: name)
        case .mix(let id): MixView(id: id)
        case .musicFolder(let path, let name): MusicFolderView(path: path, name: name)
        case .albums: AlbumsView()
        case .artists: ArtistsView()
        case .radio: RadioView()
        case .songs: SongsView()
        case .genres: GenresView()
        case .playlists: PlaylistsView()
        case .photoAlbum(let a): PhotoGridView(title: a.name, filter: PhotoFilter(album: a.id), album: a).id(a.id)
        case .photoFolder(let f): PhotoFolderView(folder: f)
        case .photoAlbums: PhotoAlbumsView()
        case .photoFolders: PhotoFoldersView()
        case .photoFavorites: PhotoGridView(title: "Favorites", filter: .favorites)
        case .photoVideos: PhotoGridView(title: "Videos", filter: PhotoFilter(video: true))
        case .memories(let day): PhotoGridView(title: "On This Day", filter: PhotoFilter(memories: day)).id(day)
        case .photoArea(let area): PhotoGridView(title: "Photos Here", filter: PhotoFilter(area: area)).id(area)
        case .watchlist: WatchlistView()
        case .settings: SettingsView()
        case .servers: ServersView()
        case .vpn: VPNView()
        case .search: SearchView()
        case .downloads: DownloadsView()
        case .downloadGroup(let id): DownloadGroupView(id: id)
        case .storage: StorageView()
        case .libraries: LibrariesView()
        #if os(tvOS)
        case .files, .trash, .watchSync, .photoBackup, .photoMap, .duplicates, .videoDuplicates, .unrecognized: ContentUnavailableView("Not Available on Apple TV", systemImage: "appletv")
        #else
        case .files(let path): FilesView(path: path)
        case .trash: TrashView()
        case .photoMap: PhotoMapView()
        case .duplicates: DuplicatesView()
        case .videoDuplicates(let c): VideoDuplicatesView(category: c)
        case .unrecognized(let c): UnrecognizedView(category: c)
        case .photoBackup:
            #if os(iOS)
            PhotoBackupView()
            #else
            ContentUnavailableView("Use Your iPhone", systemImage: "iphone", description: Text("Photos are backed up from the iPhone and iPad app."))
            #endif
        case .watchSync:
            #if os(iOS)
            WatchSyncView()
            #else
            ContentUnavailableView("Use Your iPhone", systemImage: "applewatch", description: Text("Apple Watch syncs with the iPhone app."))
            #endif
        #endif
        }
    }
}

/// A navigation stack that remembers its own path.
struct PlaceStack<Root: View>: View {
    let place: Place
    @ViewBuilder let root: Root
    @Environment(Navigator.self) private var nav
    var body: some View {
        NavigationStack(path: nav.path(place)) {
            root.litBackground().navigationDestination(for: Route.self) { RouteView(route: $0).litBackground() }
        }
    }
}

/// First screen of each section.
struct PlaceRoot: View {
    let place: Place
    var body: some View {
        switch place {
        case .home: HomeView()
        case .search: SearchView()
        case .movies: TitlesView(category: .movies)
        case .shows: TitlesView(category: .shows)
        case .documentaries: TitlesView(category: .documentaries)
        case .watchlist: WatchlistView()
        case .listenNow: ListenNowView()
        case .recentlyAdded: AlbumsView(sort: .added)
        case .artists: ArtistsView()
        case .albums: AlbumsView()
        case .songs: SongsView()
        case .genres: GenresView()
        case .playlists: PlaylistsView()
        case .radio: RadioView()
        case .musicFolders: MusicFolderView(path: nil, name: "Folders")
        case .photos: PhotoGridView(title: "Photos", filter: .all)
        case .photoAlbums: PhotoAlbumsView()
        case .photoFolders: PhotoFoldersView()
        case .favorites: PhotoGridView(title: "Favorites", filter: .favorites)
        case .photoMap: RouteView(route: .photoMap)
        case .duplicates: RouteView(route: .duplicates)
        case .downloads: DownloadsView()
        case .files: RouteView(route: .files(path: nil))
        case .trash: RouteView(route: .trash)
        case .libraries: LibrariesView()
        case .watchSync: RouteView(route: .watchSync)
        case .settings: SettingsView()
        }
    }
}
