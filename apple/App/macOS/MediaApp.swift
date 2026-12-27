import AppKit
import CoreModels
import DesignSystem
import MediaEngine
import SwiftUI

@main
struct MediaApp: App {
    @State private var nav = Navigator()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Media", id: "main") {
            RootView { MacContent() }
                .environment(AppModel.shared).environment(nav)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear { delegate.nav = nav }
        }
        .defaultSize(width: 1240, height: 800)
        .commands { MacCommands(app: AppModel.shared, nav: nav) }

        Window("Mini Player", id: "mini") {
            MiniWindow().environment(AppModel.shared).environment(nav).environment(\.imagePipeline, AppModel.shared.images)
        }
        .windowStyle(.hiddenTitleBar).windowResizability(.contentMinSize).defaultSize(width: 320, height: 420).defaultPosition(.topTrailing)

        Settings {
            NavigationStack { SettingsView().navigationDestination(for: Route.self) { RouteView(route: $0) } }
                .environment(AppModel.shared).environment(nav).environment(\.imagePipeline, AppModel.shared.images)
                .tint(Theme.accent).frame(width: 560, height: 520)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var nav: Navigator?
    private var monitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Space can't be a menu shortcut: the menu would take it from the text fields.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            guard event.keyCode == 49, plain, !(NSApp.keyWindow?.firstResponder is NSText), let self, togglePlayback() else { return event }
            return nil
        }
    }
    private func togglePlayback() -> Bool {
        let app = AppModel.shared
        if let video = app.video { video.toggle() } else if let show = nav?.slideshow { show.toggle() } else if app.audio.hasQueue { app.audio.toggle() } else { return false }
        return true
    }
    /// Music goes on with the window closed, as in Music.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MacCommands: Commands {
    let app: AppModel
    let nav: Navigator
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        SidebarCommands()
        CommandGroup(after: .newItem) {
            Button("Upload…") { nav.sheet = .upload(.photos) }.keyboardShortcut("u").disabled(app.isOffline)
        }
        CommandGroup(after: .textEditing) {
            Button("Search") { nav.place = .search; nav.paths[.search] = [] }.keyboardShortcut("f")
        }
        CommandMenu("Controls") {
            let audio = app.audio
            Button(audio.isPlaying ? "Pause" : "Play") { if let video = app.video { video.toggle() } else { audio.toggle() } }.keyboardShortcut("p", modifiers: [.command, .option])
            Button("Next") { audio.next() }.keyboardShortcut(.rightArrow).disabled(!audio.hasQueue)
            Button("Previous") { audio.previous() }.keyboardShortcut(.leftArrow).disabled(!audio.hasQueue)
            Button("Skip Forward 15 Seconds") { skip(15) }.keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
            Button("Skip Back 15 Seconds") { skip(-15) }.keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            Divider()
            Button("Volume Up") { audio.volume = min(1, audio.volume + 0.1) }.keyboardShortcut(.upArrow)
            Button("Volume Down") { audio.volume = max(0, audio.volume - 0.1) }.keyboardShortcut(.downArrow)
            Divider()
            Button("Shuffle") { audio.toggleShuffle() }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("Repeat") { audio.cycleRepeat() }.keyboardShortcut("r", modifiers: [.command, .option])
        }
        CommandMenu("Go") {
            Button("Home") { nav.place = .home }.keyboardShortcut("1")
            Button("Movies") { nav.place = .movies }.keyboardShortcut("2")
            Button("Listen Now") { nav.place = .listenNow }.keyboardShortcut("3")
            Button("Photos") { nav.place = .photos }.keyboardShortcut("4")
            Button("Files") { nav.place = .files }.keyboardShortcut("5")
            Button("Downloads") { nav.place = .downloads }.keyboardShortcut("6")
            Divider()
            Button("Refresh") { app.contentsChanged(); Task { await app.checkServer() } }.keyboardShortcut("r")
        }
        CommandGroup(before: .windowList) {
            Button("Lyrics") { nav.sidePanel = nav.sidePanel == .lyrics ? nil : .lyrics }.keyboardShortcut("l")
            Button("Queue") { nav.sidePanel = nav.sidePanel == .queue ? nil : .queue }.keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Full Screen Player") { nav.showsPlayer.toggle() }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!app.audio.hasQueue)
            Button("Mini Player") { openWindow(id: "mini") }.keyboardShortcut("m", modifiers: [.command, .option])
        }
    }
    private func skip(_ seconds: Double) {
        if let video = app.video { video.skip(seconds) } else { app.audio.seek(to: app.audio.clock.elapsed + seconds) }
    }
}

struct MacContent: View {
    @Environment(Navigator.self) private var nav
    @Environment(AppModel.self) private var app
    var body: some View {
        let covered = app.video != nil || nav.viewer != nil || nav.slideshow != nil || nav.showsPlayer
        NavigationSplitView {
            List(selection: Binding<Place?> { nav.place } set: { if let p = $0 { nav.place = p } }) {
                rows([.home, .search])
                Section("Video") { rows(Place.video) }
                Section("Music") { rows(Place.music) }
                Section("Photos") { rows(Place.photo) }
                Section("Server & Mac") { rows(Place.device.filter { $0 != .settings }) }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 300)
            .safeAreaInset(edge: .bottom) { ServerMenu().padding(10) }
        } detail: {
            PlaceStack(place: nav.place) { PlaceRoot(place: nav.place) }.id(nav.place)
                .inspector(isPresented: Binding { nav.sidePanel != nil && !covered } set: { if !$0 { nav.sidePanel = nil } }) {
                    Group { if nav.sidePanel == .lyrics { LyricsView() } else { QueueView() } }
                        .padding(14).inspectorColumnWidth(min: 260, ideal: 310, max: 420)
                        .background { PaletteReader(Art.artwork(app.audio.current?.cover)) { AmbientBackdrop($0, isActive: false) }.ignoresSafeArea() }
                        .foregroundStyle(.white).environment(\.colorScheme, .dark)
                }
        }
        .toolbar { ToolbarItem(placement: .principal) { PlaybackBar() } }
        .toolbar(covered ? .hidden : .automatic, for: .windowToolbar)
    }
    private func rows(_ places: [Place]) -> some View { ForEach(places) { p in Label(p.title, systemImage: p.symbol).tag(p) } }
}

private struct ServerMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        @Bindable var app = app
        Menu {
            ForEach(app.servers.profiles) { p in Toggle(p.name, isOn: Binding { p.id == app.servers.active?.id } set: { _ in app.select(server: p.id) }) }
            Divider()
            Toggle("Offline Mode", isOn: $app.offlineMode)
            Button("Manage Servers…") { nav.push(.servers) }
        } label: { VStack(alignment: .leading) { Text(app.servers.active?.name ?? "").font(.headline); StatusLabel() } }
            .menuStyle(.button).buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Transport, song and tools in the middle of the title bar.
struct PlaybackBar: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        @Bindable var audio = app.audio
        HStack(spacing: 16) {
            HStack(spacing: 14) {
                Button("Previous", systemImage: "backward.fill") { audio.previous() }
                Button(audio.isPlaying ? "Pause" : "Play", systemImage: audio.isPlaying ? "pause.fill" : "play.fill") { audio.toggle() }.font(.title2).frame(width: 24)
                Button("Next", systemImage: "forward.fill") { audio.next() }
            }
            .disabled(!audio.hasQueue)
            Display()
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
                Slider(value: $audio.volume, in: 0...1) { Text("Volume") }.labelsHidden().controlSize(.mini).frame(width: 78)
                RoutePicker().frame(width: 20, height: 20).help("AirPlay")
                if let track = audio.current, !track.isLive { FavoriteButton(track: track).help("Favorite") }
                Button("Lyrics", systemImage: "quote.bubble") { nav.sidePanel = nav.sidePanel == .lyrics ? nil : .lyrics }.foregroundStyle(nav.sidePanel == .lyrics ? Theme.accent : .primary).help("Lyrics")
                Button("Queue", systemImage: "list.bullet") { nav.sidePanel = nav.sidePanel == .queue ? nil : .queue }.foregroundStyle(nav.sidePanel == .queue ? Theme.accent : .primary).help("Queue")
            }
        }
        .buttonStyle(.icon(20, 24)).animation(Theme.quick, value: nav.sidePanel).padding(.horizontal, 12)
    }

    private struct Display: View {
        @Environment(AppModel.self) private var app
        @Environment(Navigator.self) private var nav
        var body: some View {
            HStack(spacing: 10) {
                if let track = app.audio.current {
                    Artwork(Art.artwork(track.cover), side: 34).frame(width: 34, height: 34).artworkShape(4)
                    VStack(spacing: 0) {
                        Text(track.title).font(.caption.weight(.semibold))
                        Text(track.isLive ? app.audio.detail : "\(track.artist) — \(track.album)").font(.caption2).foregroundStyle(.secondary)
                        if track.isLive { OnAirBadge().padding(.top, 2) } else { ClockScrubber(clock: app.audio.clock, showsTimes: false) { app.audio.seek(to: $0) }.scaleEffect(y: 0.55).frame(height: 8) }
                    }
                    .lineLimit(1)
                    Times(clock: app.audio.clock)
                } else { Image(systemName: "music.note").foregroundStyle(.tertiary).frame(maxWidth: .infinity) }
            }
            .padding(.horizontal, 8).frame(width: 330, height: 40)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect).onTapGesture { if app.audio.hasQueue { nav.showsPlayer = true } }
        }
    }
    private struct Times: View {
        let clock: PlaybackClock
        var body: some View { Text(Formatting.clock(clock.elapsed)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing) }
    }
}

/// Small window with the artwork, and the lyrics or the queue below when it is made taller.
struct MiniWindow: View {
    @Environment(AppModel.self) private var app
    @State private var showsLyrics = false
    @State private var isHovering = false
    var body: some View {
        let track = app.audio.current
        ZStack(alignment: .bottom) {
            if showsLyrics { LyricsView().padding(16).padding(.bottom, 110) } else {
                Artwork(Art.artwork(track?.cover), side: 520).frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            }
            if isHovering || showsLyrics || !app.audio.isPlaying {
                VStack(spacing: 8) {
                    Text(track?.title ?? "Not Playing").font(.headline).lineLimit(1)
                    Text(app.audio.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if app.audio.isLive { OnAirBadge() } else { ClockScrubber(clock: app.audio.clock) { app.audio.seek(to: $0) } }
                    HStack { if let track, !track.isLive { FavoriteButton(track: track).buttonStyle(.icon(26, 26)) } else { Color.clear.frame(width: 26, height: 1) }; Spacer(); TransportButtons(size: 20, spacing: 26); Spacer()
                        Button("Lyrics", systemImage: showsLyrics ? "quote.bubble.fill" : "quote.bubble") { showsLyrics.toggle() }.buttonStyle(.icon(26, 26)) }
                }
                .padding(14).background(.ultraThinMaterial).transition(.opacity)
            }
        }
        .frame(minWidth: 260, minHeight: 300)
        .background { PaletteReader(Art.artwork(track?.cover)) { AmbientBackdrop($0) }.ignoresSafeArea() }
        .foregroundStyle(.white).environment(\.colorScheme, .dark).tint(Theme.accent)
        .onHover { isHovering = $0 }.animation(.easeInOut(duration: 0.2), value: isHovering)
    }
}
