import CoreModels
import DesignSystem
import SwiftUI

@main
struct MediaApp: App {
    @State private var nav = Navigator()
    var body: some Scene { WindowGroup { RootView { TVTabs() }.environment(AppModel.shared).environment(nav) } }
}

struct TVTabs: View {
    enum Tab: Hashable { case home, music, photos, video, search, nowPlaying, settings
        var place: Place { switch self { case .home: .home; case .music: .listenNow; case .photos: .photos; case .video: .movies; case .search: .search; case .nowPlaying: .songs; case .settings: .settings } }
    }
    @Environment(Navigator.self) private var nav
    @Environment(AppModel.self) private var app
    @State private var tab = Tab.home
    var body: some View {
        TabView(selection: $tab) {
            stack(.home) { HomeView() }.tabItem { Text("Home") }.tag(Tab.home)
            stack(.video) { VideoTabView() }.tabItem { Text("Video") }.tag(Tab.video)
            stack(.music) { TVMusic() }.tabItem { Text("Music") }.tag(Tab.music)
            stack(.photos) { TVPhotos() }.tabItem { Text("Photos") }.tag(Tab.photos)
            if app.audio.hasQueue { stack(.nowPlaying) { TVNowPlaying() }.tabItem { Label("Now Playing", systemImage: "waveform") }.tag(Tab.nowPlaying) }
            stack(.search) { SearchView() }.tabItem { Image(systemName: "magnifyingglass").accessibilityLabel("Search") }.tag(Tab.search)
            stack(.settings) { SettingsView() }.tabItem { Image(systemName: "gear").accessibilityLabel("Settings") }.tag(Tab.settings)
        }
        .onChange(of: tab, initial: true) { _, tab in nav.place = tab.place }
        .onPlayPauseCommand { app.audio.toggle() }
    }
    private func stack(_ tab: Tab, @ViewBuilder _ root: () -> some View) -> some View { PlaceStack(place: tab.place, root: root) }
}

/// Opens the full screen player from its tab.
private struct TVNowPlaying: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        if let track = app.audio.current {
            Button { nav.showsPlayer = true } label: {
                HStack(spacing: 60) {
                    Artwork(Art.artwork(track.cover), side: 460).frame(width: 460, height: 460).artworkShape(20)
                    VStack(alignment: .leading, spacing: 12) {
                        PlayingIndicator(isPlaying: app.audio.isPlaying).font(.title)
                        Text(track.title).font(.system(size: 58, weight: .bold))
                        Text(app.audio.detail).font(.title2).foregroundStyle(.secondary)
                        Text("Press to open the player").font(.callout).foregroundStyle(.tertiary).padding(.top, 20)
                    }
                    .multilineTextAlignment(.leading)
                }
                .padding(40)
            }
            .buttonStyle(.card)
        }
    }
}

/// Rows of links above the shelves, since there is no sidebar.
private struct Links: View {
    let links: [(String, String, Route)]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) { ForEach(links, id: \.0) { name, symbol, route in NavigationLink(value: route) { Label(name, systemImage: symbol) } } }.padding(.horizontal, Theme.margin).padding(.vertical, 20)
        }
        .scrollIndicators(.never).scrollClipDisabled()
    }
}
private struct TVMusic: View {
    var body: some View {
        VStack(spacing: 0) {
            Links(links: [("Radio", Place.radio.symbol, .radio), ("Playlists", "music.note.list", .playlists), ("Artists", "music.mic", .artists), ("Albums", "square.stack", .albums), ("Songs", "music.note", .songs), ("Genres", "guitars", .genres), ("Folders", "folder", .musicFolder(path: nil, name: "Folders"))])
            ListenNowView()
        }
    }
}
private struct TVPhotos: View {
    var body: some View {
        VStack(spacing: 0) {
            Links(links: [("Favorites", "heart", .photoFavorites), ("Albums", "rectangle.stack", .photoAlbums), ("Folders", "folder", .photoFolders), ("Videos", "video", .photoVideos)])
            PhotoGridView(title: "", filter: .all)
        }
    }
}
