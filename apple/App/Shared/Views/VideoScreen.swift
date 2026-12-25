import CoreModels
import DesignSystem
import MediaEngine
import SwiftUI

/// Full screen video player.
///
/// It has its own controls because a video converted by the server starts at the position it was
/// opened at and grows as it is made: the system controls would show it as a live broadcast.
struct VideoScreen: View {
    let session: VideoSession
    @Environment(AppModel.self) private var app
    @State private var pip = PictureInPicture()
    @State private var showsControls = true
    @State private var fills = false
    /// Changes with every interaction, which restarts the countdown to hide the controls.
    @State private var activity = 0
    @AppStorage("autoplayNextEpisode") private var autoplayNext = true
    #if os(tvOS)
    private enum Focus: Hashable { case surface, scrubber, play }
    @FocusState private var focus: Focus?
    #endif

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: session.player, pip: pip, fills: fills, rotation: app.rotator.degrees(session.info.id, session.info.rotation)).ignoresSafeArea()
            surfaceInput
            SubtitleText(overlay: session.overlay, raised: showsControls)
            if session.isLoading, session.error == nil { ProgressView().controlSize(.large).tint(.white) }
            if let error = session.error { failure(error) } else if showsControls { controls.transition(.opacity) }
            #if os(iOS)
            KeyActions(actions: [(.space, { session.toggle() }), (.leftArrow, { skip(-15) }), (.rightArrow, { skip(15) }), (.escape, { app.closeVideo() })])
            #elseif os(macOS)
            KeyActions(actions: [(.leftArrow, { skip(-15) }), (.rightArrow, { skip(15) }), (.escape, { app.closeVideo() })])
            #endif
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .opacity(pip.isActive ? 0 : 1)
        .allowsHitTesting(!pip.isActive)
        .task(id: activity) {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, session.isPlaying, showsControls { hide() }
        }
        .onChange(of: session.isPlaying) { _, playing in
            if playing { activity += 1 } else { showsControls = true }
        }
        .onChange(of: session.hasEnded) { _, ended in
            guard ended else { return }
            if autoplayNext, let next = session.info.next { Task { await app.play(video: next, startAt: 0) } } else { showsControls = true }
        }
        .onAppear {
            pip.onClose = { app.closeVideo() }
            #if os(tvOS)
            focus = .play
            #endif
        }
        #if os(iOS)
        .statusBarHidden(!showsControls && !pip.isActive)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        #endif
        #if os(tvOS)
        .defaultFocus($focus, .play)
        .onPlayPauseCommand { session.toggle(); touch() }
        .onExitCommand { if showsControls, session.isPlaying { hide() } else { app.closeVideo() } }
        #endif
    }

    private func touch() {
        showsControls = true
        activity += 1
    }
    private func hide() {
        showsControls = false
        #if os(tvOS)
        focus = .surface
        #endif
    }
    private func skip(_ seconds: Double) {
        session.skip(seconds)
        touch()
    }

    // Input on the picture itself ------------------------------------------------------

    @ViewBuilder private var surfaceInput: some View {
        #if os(tvOS)
        Color.clear.contentShape(.rect).focusable(!showsControls && session.error == nil).focused($focus, equals: .surface)
            .onTapGesture { touch(); focus = .play }
            .onMoveCommand { direction in
                switch direction {
                case .left: session.skip(-10)
                case .right: session.skip(10)
                default: touch(); focus = .play
                }
            }
        #elseif os(macOS)
        Color.clear.contentShape(.rect)
            .onTapGesture(count: 2) { NSApp.keyWindow?.toggleFullScreen(nil) }
            .onTapGesture { session.toggle() }
            .onContinuousHover { if case .active = $0 { touch() } }
        #else
        GeometryReader { g in
            Color.clear.contentShape(.rect)
                .gesture(SpatialTapGesture(count: 2).onEnded { tap in skip(tap.location.x < g.size.width / 2 ? -15 : 15) }
                    .exclusively(before: TapGesture().onEnded { if showsControls { hide() } else { touch() } }))
                .simultaneousGesture(MagnifyGesture().onEnded { fills = $0.magnification > 1 })
        }
        .ignoresSafeArea()
        .accessibilityLabel("Video").accessibilityAddTraits(.isButton).accessibilityAction { touch() }
        #endif
    }

    // Controls ----------------------------------------------------------------------------

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                #if !os(tvOS)
                Button("Close", systemImage: "xmark") { app.closeVideo() }
                #endif
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.info.displayTitle).font(.headline)
                    if let s = session.info.displaySubtitle { Text(s).font(.subheadline).opacity(0.7) }
                }
                .lineLimit(1)
                Spacer()
                #if !os(tvOS)
                if pip.isPossible { Button("Picture in Picture", systemImage: "pip.enter") { pip.toggle() } }
                RoutePicker(player: session.player).frame(width: 44, height: 44).accessibilityLabel("AirPlay")
                Button("Rotate", systemImage: "rotate.right", action: rotate)
                #endif
                options
            }
            .labelStyle(.iconOnly).font(.title3)
            Spacer()
            #if !os(tvOS)
            transport.font(.system(size: 34)).buttonStyle(.icon(64, 64))
            Spacer()
            #endif
            VStack(spacing: 14) {
                scrubber
                #if os(tvOS)
                transport
                #endif
            }
        }
        #if !os(tvOS)
        .buttonStyle(.icon)
        #endif
        .padding(.horizontal, Theme.margin).padding(.vertical, 8)
        .background {
            LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(0.15), location: 0.35), .init(color: .black.opacity(0.15), location: 0.6), .init(color: .black.opacity(0.7), location: 1)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
        }
    }

    private var transport: some View {
        HStack(spacing: Self.transportSpacing) {
            if let previous = session.info.previous { Button("Previous Episode", systemImage: "backward.end.fill") { Task { await app.play(video: previous) } }.font(.title2) }
            Button("Back 15 Seconds", systemImage: "gobackward.15") { skip(-15) }
            Button(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill") { session.toggle(); touch() }
                .contentTransition(.symbolEffect(.replace)).frame(minWidth: 50)
                #if os(tvOS)
                .focused($focus, equals: .play)
                #endif
            Button("Forward 15 Seconds", systemImage: "goforward.15") { skip(15) }
            if let next = session.info.next { Button("Next Episode", systemImage: "forward.end.fill") { Task { await app.play(video: next) } }.font(.title2) }
        }
        .labelStyle(.iconOnly)
    }

    @ViewBuilder private var scrubber: some View {
        #if os(tvOS)
        ClockScrubber(clock: session.clock) { session.seek(to: $0) }
            .scaleEffect(focus == .scrubber ? 1.02 : 1)
            .focusable().focused($focus, equals: .scrubber)
            .onMoveCommand { direction in
                switch direction {
                case .left: skip(-30)
                case .right: skip(30)
                case .down: focus = .play
                default: break
                }
            }
        #else
        ClockScrubber(clock: session.clock) { session.seek(to: $0); touch() }
        #endif
    }

    private func rotate() {
        app.rotator.turnRight(session.info.id, listed: session.info.rotation, app)
        touch()
    }
    #if os(tvOS)
    private static let transportSpacing: CGFloat = 44
    #else
    private static let transportSpacing: CGFloat = 16
    #endif

    private var options: some View {
        Menu {
            #if os(tvOS)
            Button("Rotate", systemImage: "rotate.right", action: rotate)
            #endif
            if session.info.audio.count > 1 {
                Picker("Audio", systemImage: "waveform", selection: Binding { session.audio } set: { if let i = $0 { session.select(audio: i) } }) {
                    ForEach(session.info.audio, id: \.index) { Text($0.label).tag(Int?.some($0.index)) }
                }
                .pickerStyle(.menu)
            }
            if !session.info.subtitles.isEmpty {
                Picker("Subtitles", systemImage: "captions.bubble", selection: Binding { session.subtitle } set: { session.select(subtitle: $0) }) {
                    Text("Off").tag(Playback.Subtitle?.none)
                    ForEach(session.info.subtitles) { Text($0.label).tag(Playback.Subtitle?.some($0)) }
                }
                .pickerStyle(.menu)
            }
            if session.qualities.count > 1 {
                Picker("Quality", systemImage: "slider.horizontal.3", selection: Binding { session.quality } set: { session.select(quality: $0) }) {
                    ForEach(session.qualities) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Picker("Speed", systemImage: "gauge.with.needle", selection: Binding { session.rate } set: { session.rate = $0 }) {
                ForEach(VideoSession.rates, id: \.self) { Text("\($0.formatted())×").tag($0) }
            }
            .pickerStyle(.menu)
            #if !os(tvOS)
            Toggle("Fill Screen", isOn: $fills)
            #endif
            if session.info.title?.season != nil { Toggle("Play Next Episode Automatically", isOn: $autoplayNext) }
        } label: {
            Label("Options", systemImage: "ellipsis.circle")
                #if !os(tvOS)
                .frame(width: 44, height: 44).contentShape(.rect)
                #endif
        }
        #if os(macOS)
        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        #endif
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center).frame(maxWidth: 460)
            HStack {
                Button("Close") { app.closeVideo() }
                Button("Try Again") { session.retry() }
            }
            .buttonStyle(.bordered)
        }
        .padding()
    }
}

/// Reads the clock on its own, so the rest of the screen isn't redrawn several times a second.
struct ClockScrubber: View {
    let clock: PlaybackClock
    var showsTimes = true
    let onSeek: (Double) -> Void
    var body: some View { Scrubber(value: clock.elapsed, total: clock.duration, showsTimes: showsTimes, onSeek: onSeek) }
}

struct SubtitleText: View {
    let overlay: SubtitleOverlay
    let raised: Bool
    #if os(tvOS)
    private let size: CGFloat = 46
    #elseif os(macOS)
    private let size: CGFloat = 26
    #else
    private let size: CGFloat = 20
    #endif
    var body: some View {
        VStack {
            Spacer()
            if let text = overlay.text {
                Text(text).font(.system(size: size, weight: .semibold)).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: .rect(cornerRadius: 7, style: .continuous))
                    .padding(.horizontal, 24).padding(.bottom, raised ? 110 : 28)
            }
        }
        .allowsHitTesting(false)
    }
}
