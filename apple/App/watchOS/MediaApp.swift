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
            NavigationLink { WatchMusic() } label: { row("Music", "music.note", model.songs.count) }
            NavigationLink { WatchPhotos() } label: { row("Photos", "photo.on.rectangle", model.photos.count) }
            NavigationLink { WatchDownloads() } label: { row("Downloads", "arrow.down.circle", model.waiting.count) }
            NavigationLink { RemoteView() } label: { Label("iPhone Remote", systemImage: "iphone.radiowaves.left.and.right") }
        }
        .navigationTitle("Media")
    }
    private func row(_ name: String, _ symbol: String, _ count: Int) -> some View {
        HStack { Label(name, systemImage: symbol); Spacer(); if count > 0 { Text("\(count)").foregroundStyle(.secondary) } }
    }
}

struct WatchMusic: View {
    @Environment(WatchModel.self) private var model
    @State private var showsPlayer = false
    var body: some View {
        List {
            if !model.manifest.collections.isEmpty {
                Section("Playlists & Albums") {
                    ForEach(model.manifest.collections) { c in
                        NavigationLink { WatchTracks(title: c.name, tracks: model.tracks(of: c)) } label: {
                            VStack(alignment: .leading) { Text(c.name).lineLimit(1); Text("\(model.tracks(of: c).count) of \(c.tracks.count) songs").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if !model.songs.isEmpty { NavigationLink { WatchTracks(title: "All Songs", tracks: model.songs.compactMap(\.track)) } label: { Label("All Songs", systemImage: "music.note.list") } }
        }
        .overlay { if model.songs.isEmpty, model.manifest.collections.isEmpty { ContentUnavailableView("No Music", systemImage: "music.note", description: Text("On your iPhone, choose “Send to Apple Watch” on a song, album or playlist.")) } }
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
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { play(i, false) } label: {
                    VStack(alignment: .leading) {
                        Text(t.title).foregroundStyle(model.audio.current?.id == t.id ? Theme.accent : .primary)
                        Text(t.artist).font(.caption2).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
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

/// Music stored on the watch, for headphones and speakers paired with it.
struct WatchPlayer: View {
    @Environment(WatchModel.self) private var model
    var body: some View {
        let audio = model.audio
        VStack(spacing: 8) {
            VStack(spacing: 1) {
                Text(audio.current?.title ?? "Not Playing").font(.headline)
                Text(audio.current?.artist ?? "").font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            if let error = audio.error { Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(3).onTapGesture { audio.clearError() } }
            WatchClock(clock: audio.clock)
            WatchTransport(isPlaying: audio.isPlaying, previous: audio.previous, toggle: audio.toggle, next: audio.next)
            HStack {
                Button("Shuffle", systemImage: "shuffle") { audio.toggleShuffle() }.foregroundStyle(audio.queue.isShuffled ? Theme.accent : .secondary)
                Spacer()
                VolumeControl().frame(width: 34, height: 34)
                Spacer()
                Button("Repeat", systemImage: audio.queue.repeatMode == .one ? "repeat.1" : "repeat") { audio.cycleRepeat() }.foregroundStyle(audio.queue.repeatMode == .off ? .secondary : Theme.accent)
            }
            .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .padding(.horizontal, 8).navigationTitle("Now Playing")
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
    let previous: () -> Void, toggle: () -> Void, next: () -> Void
    var body: some View {
        HStack {
            Button("Previous", systemImage: "backward.fill", action: previous).frame(maxWidth: .infinity)
            Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill", action: toggle).font(.title).frame(maxWidth: .infinity)
            Button("Next", systemImage: "forward.fill", action: next).frame(maxWidth: .infinity)
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3).frame(minHeight: 44)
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
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)], spacing: 3) {
                ForEach(model.photos) { p in
                    NavigationLink { PhotoPager(first: p.id) } label: { Artwork(p.fileName, side: 90, symbol: "photo").aspectRatio(1, contentMode: .fill).artworkShape(6) }.buttonStyle(.plain).accessibilityLabel("Photo")
                }
            }
        }
        .overlay { if model.photos.isEmpty { ContentUnavailableView("No Photos", systemImage: "photo", description: Text("Send favorites from your iPhone.")) } }
        .navigationTitle("Photos")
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
