import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import SwiftUI
import WatchConnectivity
import WatchKit

@main
struct MediaApp: App {
    @State private var model = WatchModel.shared
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate
    init() { WatchModel.shared.start() }
    var body: some Scene {
        WindowGroup { NavigationStack { WatchHome() }.environment(model).environment(\.imagePipeline, model.images).tint(Theme.accent) }
    }
}

/// Files from the iPhone also arrive with the app in the background.
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            Task {
                if task is WKWatchConnectivityRefreshBackgroundTask {
                    // Until everything was delivered, with a limit well below the system's.
                    for _ in 0..<20 where WCSession.default.activationState != .activated || WCSession.default.hasContentPending { try? await Task.sleep(for: .milliseconds(500)) }
                }
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

struct WatchHome: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        List {
            if let track = model.audio.current {
                NavigationLink { WatchPlayer() } label: {
                    HStack { PlayingIndicator(isPlaying: model.audio.isPlaying); VStack(alignment: .leading) { Text(track.title).font(.headline); Text(track.artist).font(.caption2).foregroundStyle(.secondary) }.lineLimit(1) }
                }
            }
            if model.client == nil {
                NavigationLink { WatchServerForm() } label: { Label("Connect to Server", systemImage: "server.rack") }.listItemTint(Theme.accent)
            }
            NavigationLink { WatchMusic() } label: { row("Music", "music.note", model.client == nil ? model.songs.count : 0) }
            if model.client != nil { NavigationLink { WatchVideos() } label: { row("Videos", "film", 0) } }
            NavigationLink { WatchPhotos() } label: { row("Photos", "photo.on.rectangle", model.client == nil ? model.photos.count : 0) }
            if model.client != nil { NavigationLink { WatchSearch() } label: { row("Search", "magnifyingglass", 0) } }
            NavigationLink { WatchDownloads() } label: { row("Downloads", "arrow.down.circle", model.waiting.count) }
            NavigationLink { RemoteView() } label: { Label("iPhone Remote", systemImage: "iphone.radiowaves.left.and.right") }
            if model.client != nil { NavigationLink { WatchServer() } label: { Label("Server", systemImage: "server.rack") } }
        }
        .navigationTitle("Media")
    }
    private func row(_ name: String, _ symbol: String, _ count: Int) -> some View {
        HStack { Label(name, systemImage: symbol); Spacer(); if count > 0 { Text("\(count)").foregroundStyle(.secondary) } }
    }
}

struct WatchMusic: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        List {
            if model.client != nil {
                NavigationLink { WatchSongs() } label: { Label("Songs", systemImage: "music.note") }
                NavigationLink { WatchAlbums() } label: { Label("Albums", systemImage: "square.stack") }
                NavigationLink { WatchArtists() } label: { Label("Artists", systemImage: "music.mic") }
                NavigationLink { WatchPlaylists() } label: { Label("Playlists", systemImage: "music.note.list") }
            }
            if !model.collections.isEmpty {
                Section("On This Watch") {
                    ForEach(model.collections) { c in
                        NavigationLink { WatchTracks(title: c.name, tracks: model.tracks(of: c)) } label: {
                            VStack(alignment: .leading) { Text(c.name).lineLimit(1); Text("\(model.tracks(of: c).count) of \(c.tracks.count) songs").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if !model.songs.isEmpty { NavigationLink { WatchTracks(title: "All Songs", tracks: model.songs.compactMap(\.track)) } label: { Label(model.client == nil ? "All Songs" : "Songs on This Watch", systemImage: "applewatch") } }
        }
        .overlay { if model.client == nil, model.songs.isEmpty, model.collections.isEmpty { ContentUnavailableView("No Music", systemImage: "music.note", description: Text("Connect to your server from the first screen, or open the app on your iPhone once.")) } }
        .navigationTitle("Music")
    }
}

struct WatchTracks: View {
    let title: String
    let tracks: [Track]
    @Environment(WatchModel.self) private var model
    @State private var showsPlayer = false
    var body: some View {
        List {
            HStack {
                Button { play(0, false) } label: { Image(systemName: "play.fill").frame(maxWidth: .infinity) }.accessibilityLabel("Play")
                Button { play(0, true) } label: { Image(systemName: "shuffle").frame(maxWidth: .infinity) }.accessibilityLabel("Shuffle")
            }
            .buttonStyle(.bordered).tint(Theme.accent).listRowBackground(Color.clear).disabled(tracks.isEmpty)
            // A song may be in a playlist more than once.
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                WatchSongRow(track: t) { play(i, false) }
            }
        }
        .navigationTitle(title)
        .navigationDestination(isPresented: $showsPlayer) { WatchPlayer() }
    }
    private func play(_ index: Int, _ shuffled: Bool) {
        model.audio.play(tracks, startAt: index, shuffled: shuffled)
        showsPlayer = true
    }
}

/// Music of the server or stored on the watch, for headphones and speakers paired with it.
struct WatchPlayer: View {
    @Environment(WatchModel.self) private var model
    @State private var failure: String?
    var body: some View {
        let audio = model.audio
        VStack(spacing: 8) {
            VStack(spacing: 1) {
                Text(audio.current?.title ?? "Not Playing").font(.headline)
                Text(audio.current?.artist ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            if let error = audio.error ?? failure {
                Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(3).onTapGesture { audio.clearError(); failure = nil }
            }
            if audio.needsOutput {
                Button("Play on Speaker", systemImage: "speaker.wave.2.fill") {
                    audio.usesSpeaker = true
                    audio.play()
                }
                .font(.footnote).buttonStyle(.bordered).tint(Theme.accent)
            } else if let track = audio.current, audio.isLoading, let part = model.arriving[track.id] {
                ProgressView(value: min(1, part)) { Text("Loading").font(.caption2).foregroundStyle(.secondary) }.tint(.secondary)
            } else { WatchClock(clock: audio.clock) }
            WatchTransport(isPlaying: audio.isPlaying, isLoading: audio.isLoading, previous: audio.previous, toggle: audio.toggle, next: audio.next)
            HStack {
                Button("Shuffle", systemImage: "shuffle") { audio.toggleShuffle() }.foregroundStyle(audio.queue.isShuffled ? Theme.accent : .secondary)
                    .symbolEffect(.bounce, value: audio.queue.isShuffled).animation(Theme.quick, value: audio.queue.isShuffled)
                Spacer()
                if let track = audio.current, !track.isLive, model.client != nil {
                    WatchFavoriteButton(track: track, failure: $failure)
                    Spacer()
                }
                VolumeControl().frame(width: 34, height: 34)
                Spacer()
                Button("Repeat", systemImage: audio.queue.repeatMode == .one ? "repeat.1" : "repeat") { audio.cycleRepeat() }.foregroundStyle(audio.queue.repeatMode == .off ? .secondary : Theme.accent)
                    .contentTransition(.symbolEffect(.replace)).animation(Theme.quick, value: audio.queue.repeatMode)
            }
            .buttonStyle(.icon(34, 34))
        }
        .padding(.horizontal, 8).navigationTitle("Now Playing")
        .background {
            if model.client != nil, let cover = audio.current?.cover { Artwork(Art.artwork(cover), side: 200).blur(radius: 24).opacity(0.4).ignoresSafeArea() }
        }
    }
}
private struct WatchClock: View {
    let clock: PlaybackClock
    var body: some View {
        VStack(spacing: 2) {
            ProgressView(value: clock.fraction).tint(Theme.accent)
            HStack { Text(Formatting.clock(clock.elapsed)); Spacer(); Text("−" + Formatting.clock(max(0, clock.duration - clock.elapsed))) }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}
private struct WatchTransport: View {
    let isPlaying: Bool
    var isLoading = false
    let previous: () -> Void, toggle: () -> Void, next: () -> Void
    @State private var backs = 0
    @State private var skips = 0
    var body: some View {
        HStack {
            Button("Previous", systemImage: "backward.fill") { previous(); backs += 1 }.symbolEffect(.bounce, value: backs).frame(maxWidth: .infinity)
            Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill", action: toggle).font(.title)
                .contentTransition(.symbolEffect(.replace)).animation(Theme.quick, value: isPlaying).opacity(isLoading && isPlaying ? 0.25 : 1)
                .overlay { if isLoading, isPlaying { ProgressView().allowsHitTesting(false) } }.frame(maxWidth: .infinity)
            Button("Next", systemImage: "forward.fill") { next(); skips += 1 }.symbolEffect(.bounce, value: skips).frame(maxWidth: .infinity)
        }
        .buttonStyle(.icon(44, 44)).font(.title3)
        .sensoryFeedback(.impact, trigger: isPlaying).sensoryFeedback(.impact, trigger: backs + skips)
    }
}
/// System volume of the watch, turned with the Digital Crown.
private struct VolumeControl: WKInterfaceObjectRepresentable {
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: .local)
        control.focus()
        return control
    }
    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {}
}

/// Controls the player of the iPhone. The Digital Crown changes its volume.
struct RemoteView: View {
    @Environment(WatchModel.self) private var model
    @State private var volume = 1.0
    @State private var sending: Task<Void, Never>?
    @FocusState private var focused: Bool
    var body: some View {
        Group {
            if model.isReachable {
                VStack(spacing: 8) {
                    if let data = model.remoteArtwork, let image = UIImage(data: data) { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).artworkShape(8).frame(maxHeight: 80) }
                    VStack(spacing: 1) { Text(model.remote?.title ?? "Not Playing").font(.headline); Text(model.remote?.artist ?? "").font(.caption).foregroundStyle(.secondary) }.lineLimit(1)
                    WatchTransport(isPlaying: model.remote?.isPlaying ?? false) { model.send(.previous) } toggle: { model.send(.toggle) } next: { model.send(.next) }
                    HStack { Image(systemName: "speaker.fill"); ProgressView(value: min(1, max(0, volume))).tint(.green) }.font(.caption2).accessibilityLabel("Volume")
                }
                .focusable().focused($focused)
                .digitalCrownRotation($volume, from: 0, through: 1, by: 0.05, sensitivity: .low, isHapticFeedbackEnabled: true)
                .onAppear { focused = true; model.send(.refresh) }
                .onChange(of: model.remote?.volume, initial: true) { _, v in if let v, sending == nil { volume = v } }
                .onChange(of: volume) { _, v in
                    guard abs(v - (model.remote?.volume ?? -1)) > 0.01 else { return }
                    // The crown reports many values; the last one is enough.
                    sending?.cancel()
                    sending = Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        guard !Task.isCancelled else { return }
                        model.send(.volume(v))
                        sending = nil
                    }
                }
            } else { ContentUnavailableView("iPhone Not Reachable", systemImage: "iphone.slash", description: Text("Open the app on your iPhone and keep it near.")) }
        }
        .navigationTitle("Remote")
    }
}

struct WatchPhotos: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        if model.client != nil {
            List {
                NavigationLink { WatchPhotoGrid(title: "All Photos", filter: .all) } label: { Label("All Photos", systemImage: "photo.on.rectangle") }
                NavigationLink { WatchPhotoGrid(title: "Favorites", filter: .favorites) } label: { Label("Favorites", systemImage: "heart") }
                NavigationLink { WatchPhotoGrid(title: "Videos", filter: PhotoFilter(video: true)) } label: { Label("Videos", systemImage: "video") }
                NavigationLink {
                    WatchResource(.photoAlbums) { albums in
                        List(albums) { album in
                            NavigationLink { WatchPhotoGrid(title: album.name, filter: PhotoFilter(album: album.id)) } label: {
                                WatchRow(art: Art.thumb(album.cover), title: album.name, subtitle: Formatting.count(album.count, "photo"), symbol: "rectangle.stack")
                            }
                        }
                        .overlay { if albums.isEmpty { ContentUnavailableView("No Albums", systemImage: "rectangle.stack") } }
                    }
                    .navigationTitle("Albums")
                } label: { Label("Albums", systemImage: "rectangle.stack") }
                if !model.photos.isEmpty { NavigationLink { saved.navigationTitle("On This Watch") } label: { Label("On This Watch", systemImage: "applewatch") } }
            }
            .navigationTitle("Photos")
        } else { saved.navigationTitle("Photos") }
    }
    private var saved: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)], spacing: 3) {
                ForEach(model.photos) { p in
                    NavigationLink { PhotoPager(first: p.id) } label: { Artwork(p.fileName, side: 90, symbol: "photo").aspectRatio(1, contentMode: .fill).artworkShape(6).contentShape(.rect) }.buttonStyle(.touch).accessibilityLabel("Photo")
                }
            }
        }
        .overlay { if model.photos.isEmpty { ContentUnavailableView("No Photos", systemImage: "photo", description: Text("Connect to your server from the first screen, or open the app on your iPhone once.")) } }
    }
}
/// Turn the crown to change photo.
private struct PhotoPager: View {
    @State var first: String
    @Environment(WatchModel.self) private var model
    var body: some View {
        TabView(selection: $first) { ForEach(model.photos) { p in Artwork(p.fileName, points: CGSize(width: 220, height: 220), mode: .fit).tag(p.id) } }
            .tabViewStyle(.verticalPage).ignoresSafeArea().background(.black)
    }
}

struct WatchDownloads: View {
    @Environment(WatchModel.self) private var model
    @State private var confirms = false
    var body: some View {
        List {
            Section {
                LabeledContent("Used", value: Formatting.bytes(model.used))
                LabeledContent("Free", value: Formatting.bytes(model.free))
            }
            if !model.waiting.isEmpty {
                Section("On the Way") {
                    ForEach(model.waiting) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.title).lineLimit(1)
                            if let p = model.downloading[e.id] { ProgressView(value: min(1, max(0, p))).tint(Theme.accent) } else { Text("Waiting for iPhone").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if !model.isSynced, !model.manifest.entries.isEmpty {
                Text("What the iPhone sent is from another server, so it is hidden.").font(.caption2).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            let done = model.songs + model.photos
            if !done.isEmpty {
                Section("On This Watch") {
                    ForEach(done) { e in
                        VStack(alignment: .leading) { Text(e.title).lineLimit(1); Text(Formatting.bytes(model.size(of: e))).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .onDelete { at in model.delete(at.map { done[$0] }) }
                }
                Button("Remove All", role: .destructive) { confirms = true }
            }
        }
        .navigationTitle("Downloads")
        .confirmationDialog("Remove everything from this watch?", isPresented: $confirms) { Button("Remove All", role: .destructive) { model.delete(model.songs + model.photos) } }
    }
}
