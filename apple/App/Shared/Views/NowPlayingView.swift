import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import OfflineStore
import SwiftUI

/// Full screen music player.
struct NowPlayingView: View {
    enum Panel: Hashable { case none, lyrics, queue }
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State var panel = Panel.none
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if nav.retroPlayer {
                RetroPlayerView()
            } else {
                modernBody
            }
        }
        #if !os(tvOS)
        .offset(y: drag)
        .gesture(DragGesture(minimumDistance: 20).onChanged { drag = max(0, $0.translation.height) }.onEnded { g in
            if g.translation.height > 140 || g.predictedEndTranslation.height > 400 { nav.showsPlayer = false } else { withAnimation(Theme.spring) { drag = 0 } }
        })
        .accessibilityAction(.escape) { nav.showsPlayer = false }
        .background { KeyActions(actions: [(.escape, { nav.showsPlayer = false })]) }
        #else
        .onExitCommand { nav.showsPlayer = false }
        .onPlayPauseCommand { app.audio.toggle() }
        #endif
        .onChange(of: app.audio.hasQueue) { _, has in if !has { nav.showsPlayer = false } }
    }

    @ViewBuilder
    private var modernBody: some View {
        let track = app.audio.current
        GeometryReader { g in
            let wide = g.size.width > 700
            Group {
                if wide {
                    HStack(spacing: 50) {
                        VStack(spacing: 26) {
                            artwork(track, side: min(g.size.width * 0.42, g.size.height * 0.52))
                            PlayerControls(panel: $panel).frame(maxWidth: 520)
                        }
                        .frame(maxWidth: .infinity)
                        if panel != .none { panelView.frame(maxWidth: .infinity).transition(.move(edge: .trailing).combined(with: .opacity)) }
                    }
                    .padding(.horizontal, 40).padding(.vertical, 24)
                } else {
                    VStack(spacing: 20) {
                        if panel == .none {
                            Spacer(minLength: 0)
                            artwork(track, side: min(g.size.width - 56, g.size.height * 0.46))
                            Spacer(minLength: 0)
                        } else {
                            compactHeader(track)
                            panelView.frame(maxHeight: .infinity)
                        }
                        PlayerControls(panel: $panel, showsTitle: panel == .none)
                    }
                    .padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #if os(iOS)
        .overlay(alignment: .top) { Capsule().fill(.white.opacity(0.4)).frame(width: 38, height: 5).padding(.top, 8).accessibilityHidden(true) }
        #elseif os(macOS)
        .overlay(alignment: .topLeading) {
            Button("Close", systemImage: "chevron.down") { nav.showsPlayer = false }.font(.title2).buttonStyle(.icon).padding(10)
        }
        #endif
        .background { PaletteReader(Art.artwork(track?.cover)) { AmbientBackdrop($0) }.ignoresSafeArea() }
        .foregroundStyle(.white).tint(.white)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : Theme.spring, value: panel)
    }

    private func artwork(_ track: Track?, side: CGFloat) -> some View {
        Artwork(Art.artwork(track?.cover), side: side)
            .frame(width: max(0, side), height: max(0, side)).artworkShape(24)
            .shadow(color: .black.opacity(0.45), radius: 36, y: 20)
            // Breathes with the music, as on Apple Music.
            .scaleEffect(app.audio.isPlaying ? 1 : 0.84)
            .animation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.65), value: app.audio.isPlaying)
    }
    private func compactHeader(_ track: Track?) -> some View {
        HStack(spacing: 14) {
            Artwork(Art.artwork(track?.cover), side: 64).frame(width: 64, height: 64).artworkShape(8)
            VStack(alignment: .leading, spacing: 2) { Text(track?.title ?? "").font(.headline); Text(app.audio.detail).foregroundStyle(.secondary) }.lineLimit(1)
            Spacer()
            if let track, !track.isLive { SongButtons(track: track) }
        }
    }
    @ViewBuilder private var panelView: some View {
        switch panel {
        case .none: EmptyView()
        case .lyrics: LyricsView()
        case .queue: QueueView()
        }
    }
}

/// Heart and menu of the song.
private struct SongButtons: View {
    let track: Track
    var body: some View {
        HStack(spacing: 2) {
            FavoriteButton(track: track)
                #if os(tvOS)
                .frame(width: 34, height: 34)
                #else
                .buttonStyle(.icon(34, 34))
                .background(.white.opacity(0.14), in: .circle).padding(5)
                #endif
            MoreButton(track: track)
        }
    }
}
private struct MoreButton: View {
    let track: Track
    var body: some View {
        Menu { TrackMenu(tracks: [track]) } label: {
            Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 34, height: 34)
                .background(.white.opacity(0.14), in: .circle).padding(5).contentShape(.rect)
        }
            #if os(macOS)
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            #endif
    }
}

struct PlayerControls: View {
    @Binding var panel: NowPlayingView.Panel
    var showsTitle = true
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav

    var body: some View {
        let audio = app.audio, track = audio.current
        VStack(spacing: 20) {
            if showsTitle {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track?.title ?? "Not Playing").font(.title2.weight(.bold))
                        Text(audio.detail).font(.title3).foregroundStyle(.white.opacity(0.65))
                    }
                    .lineLimit(1)
                    Spacer()
                    if let track, !track.isLive { SongButtons(track: track) }
                }
            }
            if let error = audio.error {
                HStack { Label(error, systemImage: "exclamationmark.triangle"); Spacer(); Button("Dismiss") { audio.clearError() } }.font(.footnote)
            }
            if audio.isLive { OnAirBadge().font(.footnote).frame(height: 44) } else {
                #if os(tvOS)
                ClockScrubber(clock: audio.clock) { audio.seek(to: $0) }.focusable()
                    .onMoveCommand { if $0 == .left { audio.seek(to: audio.clock.elapsed - 15) } else if $0 == .right { audio.seek(to: audio.clock.elapsed + 15) } }
                #else
                ClockScrubber(clock: audio.clock) { audio.seek(to: $0) }
                #endif
            }
            TransportButtons(size: 38, spacing: 52)
            #if !os(tvOS)
            VolumeSlider()
            #endif
            HStack {
                panelButton(.lyrics, "Lyrics", "quote.bubble")
                Spacer()
                Button("Retro Player", systemImage: "waveform.and.magnifyingglass") { nav.retroPlayer = true }
                    #if os(tvOS)
                    .labelStyle(.iconOnly).frame(width: 40, height: 40)
                    #else
                    .buttonStyle(.icon)
                    #endif
                    .accessibilityLabel("Retro Player")
                Spacer()
                #if !os(tvOS)
                RoutePicker().frame(width: 40, height: 40).accessibilityLabel("AirPlay")
                Spacer()
                #endif
                panelButton(.queue, "Queue", "list.bullet")
            }
            .font(.title3)
            .padding(.horizontal, 30)
        }
    }
    private func panelButton(_ target: NowPlayingView.Panel, _ name: String, _ symbol: String) -> some View {
        Button(name, systemImage: symbol) { panel = panel == target ? .none : target }
            #if os(tvOS)
            .labelStyle(.iconOnly).frame(width: 40, height: 40)
            #else
            .buttonStyle(.icon)
            #endif
            .background(.white.opacity(panel == target ? 0.22 : 0), in: .rect(cornerRadius: 9, style: .continuous))
            .animation(Theme.quick, value: panel)
            .accessibilityAddTraits(panel == target ? .isSelected : [])
    }
}

struct TransportButtons: View {
    var size: CGFloat = 30
    var spacing: CGFloat = 40
    @Environment(AppModel.self) private var app
    @State private var skips = 0
    @State private var backs = 0
    var body: some View {
        let audio = app.audio
        HStack(spacing: max(0, spacing - size * 0.6)) {
            Button("Previous", systemImage: "backward.fill") { audio.previous(); skips += 1; backs += 1 }.font(.system(size: size * 0.8)).symbolEffect(.bounce, value: backs)
            Button(audio.isPlaying ? "Pause" : "Play", systemImage: audio.isPlaying ? "pause.fill" : "play.fill") { audio.toggle() }
                .font(.system(size: size * 1.15)).contentTransition(.symbolEffect(.replace)).animation(Theme.quick, value: audio.isPlaying).frame(width: size * 1.4, height: size * 1.4)
            Button("Next", systemImage: "forward.fill") { audio.next(); skips += 1 }.font(.system(size: size * 0.8)).symbolEffect(.bounce, value: skips - backs)
        }
        .labelStyle(.iconOnly)
        #if !os(tvOS)
        .buttonStyle(.icon(size * 1.5, size * 1.5))
        #endif
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: skips)
        .sensoryFeedback(.impact(weight: .medium), trigger: audio.isPlaying)
        #endif
        .disabled(!audio.hasQueue)
    }
}

#if !os(tvOS)
/// Volume of this player. The buttons of the device still control the system's.
struct VolumeSlider: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var audio = app.audio
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            Slider(value: $audio.volume, in: 0...1) { Text("Volume") }.labelsHidden()
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption).opacity(0.85)
    }
}
#endif

struct LyricsView: View {
    @Environment(AppModel.self) private var app
    @State private var lyrics: Lyrics?
    @State private var isLoading = true

    var body: some View {
        Group {
            switch lyrics {
            case .synced(let lines): SyncedLyrics(lines: lines, clock: app.audio.clock) { app.audio.seek(to: $0) }
            case .plain(let text):
                ScrollView {
                    Text(text).font(.title2.weight(.semibold)).lineSpacing(9).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 24)
                        #if os(tvOS)
                        .focusable()
                        #endif
                }
                .scrollIndicators(.never)
            case nil:
                if isLoading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    ContentUnavailableView("No Lyrics", systemImage: "quote.bubble", description: Text("Lyrics are read from the tags of the song, and this one has none."))
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .task(id: app.audio.current?.id) {
            lyrics = nil
            isLoading = true
            // A radio station would never end loading.
            guard let track = app.audio.current, !track.isLive, let source = await app.audio.source(track, false) else { return isLoading = false }
            let found = await LyricsLoader.load(source, ext: track.ext)
            guard !Task.isCancelled else { return }
            lyrics = found
            isLoading = false
        }
    }
}

private struct SyncedLyrics: View {
    let lines: [Lyrics.Line]
    let clock: PlaybackClock
    let onSeek: (Double) -> Void
    @State private var current: Int?
    @State private var lastTouch = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(lines) { line in
                        let isCurrent = line.id == current
                        Button { onSeek(line.time) } label: {
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: size, weight: .bold)).multilineTextAlignment(.leading)
                                .foregroundStyle(.white.opacity(isCurrent ? 1 : 0.35))
                                .scaleEffect(isCurrent ? 1 : 0.95, anchor: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.touch).id(line.id)
                    }
                }
                .padding(.vertical, 120)
                .background { ClockObserver(clock: clock) { current = Lyrics.index(in: lines, at: $0) } }
            }
            .scrollIndicators(.never)
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12), .init(color: .black, location: 0.85), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            #if !os(tvOS)
            .simultaneousGesture(DragGesture().onChanged { _ in lastTouch = .now })
            #endif
            .onChange(of: current, initial: true) { _, line in
                // Doesn't fight with someone reading ahead.
                guard let line, Date.now.timeIntervalSince(lastTouch) > 3 else { return }
                withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.85)) { proxy.scrollTo(line, anchor: UnitPoint(x: 0, y: 0.35)) }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: current)
        }
    }
    #if os(tvOS)
    private let size: CGFloat = 56
    #else
    private let size: CGFloat = 30
    #endif
}

/// Calls back with the time without redrawing its parent.
struct ClockObserver: View {
    let clock: PlaybackClock
    let action: (Double) -> Void
    var body: some View { Color.clear.onChange(of: clock.elapsed, initial: true) { _, t in action(t) } }
}

struct QueueView: View {
    private enum Tab: String, CaseIterable { case upNext = "Up Next", history = "History" }
    @State private var tab = Tab.upNext
    @Environment(AppModel.self) private var app

    var body: some View {
        let audio = app.audio
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                toggle("Shuffle", "shuffle", audio.queue.isShuffled) { audio.toggleShuffle() }
                toggle("Repeat", audio.queue.repeatMode == .one ? "repeat.1" : "repeat", audio.queue.repeatMode != .off) { audio.cycleRepeat() }
                    .accessibilityValue(audio.queue.repeatMode.rawValue)
                toggle("AutoPlay", "infinity", audio.autoplay) { audio.autoplay.toggle() }
            }
            Picker("Show", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden()
            List {
                if tab == .upNext {
                    ForEach(Array(audio.queue.upNext)) { row($0) }
                        .onMove { audio.moveUpNext(from: $0, to: $1) }
                        .onDelete { at in
                            let items = Array(audio.queue.upNext)
                            audio.remove(Set(at.map { items[$0].id }))
                        }
                } else { ForEach(audio.queue.history) { row($0) } }
            }
            .listStyle(.plain)
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .overlay {
                if tab == .upNext, audio.queue.upNext.isEmpty {
                    ContentUnavailableView(audio.autoplay ? "Similar Music Will Follow" : "Nothing Up Next", systemImage: audio.autoplay ? "infinity" : "list.bullet")
                } else if tab == .history, audio.queue.history.isEmpty { ContentUnavailableView("No History Yet", systemImage: "clock") }
            }
            if tab == .upNext, !audio.queue.upNext.isEmpty { Button("Clear Up Next") { withAnimation { audio.clearUpNext() } }.font(.footnote.weight(.semibold)).buttonStyle(.touch).opacity(0.8) }
        }
    }
    private func toggle(_ name: String, _ symbol: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(name, systemImage: symbol, action: action).font(.body.weight(.semibold))
            #if os(tvOS)
            .labelStyle(.iconOnly).frame(maxWidth: .infinity, minHeight: 36).buttonStyle(.touch)
            #else
            .buttonStyle(IconRowStyle())
            #endif
            .foregroundStyle(on ? AnyShapeStyle(.black) : AnyShapeStyle(.white))
            .background(.white.opacity(on ? 0.9 : 0.14), in: .rect(cornerRadius: 10, style: .continuous))
            .contentTransition(.symbolEffect(.replace)).animation(Theme.quick, value: on).animation(Theme.quick, value: symbol)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
    private func row(_ item: QueueItem) -> some View {
        Button { app.audio.jump(to: item.id) } label: {
            HStack(spacing: 12) {
                Artwork(Art.artwork(item.track.cover), side: 44).frame(width: 44, height: 44).artworkShape(Theme.Radius.small)
                VStack(alignment: .leading, spacing: 2) { Text(item.track.title); Text(item.track.artist).font(.footnote).foregroundStyle(.white.opacity(0.6)) }.lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        #if !os(tvOS)
        .buttonStyle(.touch)
        #endif
        .plainRow()
        .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
    }
}

#if os(iOS)
/// Current song above the tab bar. Swipe sideways to change song and up to expand.
struct MiniPlayer: View {
    /// Without its own surface where the system provides one.
    var plain = false
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let track = app.audio.current {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    Artwork(Art.artwork(track.cover), side: 40).frame(width: plain ? 34 : 42, height: plain ? 34 : 42).artworkShape(Theme.Radius.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.subheadline.weight(.semibold))
                        Text(app.audio.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .offset(x: offset).opacity(1 - min(0.7, abs(offset) / 160)).clipped()
                Button(app.audio.isPlaying ? "Pause" : "Play", systemImage: app.audio.isPlaying ? "pause.fill" : "play.fill") { app.audio.toggle() }
                    .font(.title3).contentTransition(.symbolEffect(.replace)).animation(Theme.quick, value: app.audio.isPlaying)
                Button("Next", systemImage: "forward.fill") { app.audio.next() }
            }
            .buttonStyle(.icon(40, 44))
            .padding(.leading, plain ? 12 : 9).padding(.trailing, 10).padding(.vertical, plain ? 4 : 8)
            .contentShape(.rect)
            .onTapGesture { nav.showsPlayer = true }
            .gesture(DragGesture(minimumDistance: 12).onChanged { g in
                if abs(g.translation.width) > abs(g.translation.height) { offset = g.translation.width }
            }.onEnded(finish))
            .modifier(Surface(plain: plain))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now playing: \(track.title), \(app.audio.detail)")
            .accessibilityAction(named: "Show player") { nav.showsPlayer = true }
        } else if plain {
            Label("Not Playing", systemImage: "music.note").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
    }
    private func finish(_ g: DragGesture.Value) {
        let (x, y) = (g.translation.width, g.translation.height)
        if y < -40, abs(y) > abs(x) { nav.showsPlayer = true } else if x < -70 { app.audio.next() } else if x > 70 { app.audio.previous() }
        withAnimation(reduceMotion ? nil : Theme.quick) { offset = 0 }
    }
    private struct Surface: ViewModifier {
        let plain: Bool
        func body(content: Content) -> some View {
            if plain { content } else { content.floatingSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true).padding(.horizontal, 10).padding(.bottom, 6) }
        }
    }
}
#endif
