import APIClient
import AVFoundation
import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import OfflineStore
import SwiftUI

typealias OfflineKind = DownloadGroup.Kind

/// Full screen photo viewer with swipe, zoom, details and video.
struct PhotoScreen: View {
    @Bindable var viewer: PhotoViewer
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.imagePipeline) private var pipeline
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag = CGSize.zero
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @State private var baseZoom: CGFloat = 1
    @State private var basePan = CGSize.zero
    @State private var showsChrome = true
    @State private var showsDetails = false
    @State private var favorites: [MediaID: Bool] = [:]
    @State private var size = CGSize.zero
    @State private var clip = ClipPlayer()
    @State private var live = LivePlayer()
    @State private var deleting: PendingDeletion?

    private var photo: Photo? { photo(at: viewer.index) }
    private func photo(at index: Int) -> Photo? { viewer.photo(index).map(app.rotator.photo) }

    var body: some View {
        GeometryReader { g in
            ZStack {
                ForEach([viewer.index - 1, viewer.index, viewer.index + 1].filter { (0..<viewer.count).contains($0) }, id: \.self) { i in
                    PhotoPage(photo: photo(at: i), size: g.size, clip: clip, live: live, zoom: i == viewer.index ? zoom : 1)
                        .scaleEffect(i == viewer.index ? zoom : 1)
                        .offset(i == viewer.index ? pan : .zero)
                        .offset(x: CGFloat(i - viewer.index) * (g.size.width + 24) + drag.width, y: i == viewer.index ? drag.height : 0)
                        .accessibilityHidden(i != viewer.index)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .contentShape(.rect)
            .modifier(Gestures(screen: self, size: g.size))
            .onChange(of: g.size, initial: true) { _, new in size = new }
        }
        .ignoresSafeArea()
        .background { Color.black.opacity(1 - min(0.6, drag.height / 600)).ignoresSafeArea() }
        // Outside the picture: its gestures would take the taps of these buttons.
        .overlay { if let photo, photo.isVideo, drag == .zero { ClipControls(clip: clip, photo: photo, showsAll: showsChrome) } }
        .overlay { if showsChrome, drag == .zero { chrome.transition(.opacity) } }
        .background { KeyActions(actions: [(.leftArrow, { step(-1) }), (.rightArrow, { step(1) }), (.escape, close), ("i", { showsDetails.toggle() })]) }
        .environment(\.colorScheme, .dark).foregroundStyle(.white)
        .onChange(of: viewer.index, initial: true) { settleOnPhoto() }
        .onChange(of: viewer.count) { _, count in
            // Deleted here or somewhere else.
            if count == 0 { close() } else if viewer.index >= count { viewer.index = count - 1 }
        }
        #if !os(tvOS)
        .confirmDeletion($deleting) { gone in
            gone.forEach { viewer.onDelete?($0) }
            // The next one takes its place, with the same position.
            settleOnPhoto()
        }
        #endif
        .onDisappear { clip.close(); live.stop() }
        #if os(iOS)
        .statusBarHidden(!showsChrome)
        #endif
        #if os(tvOS)
        .focusable()
        .onMoveCommand { switch $0 { case .left: step(-1); case .right: step(1); case .up, .down: showsDetails.toggle(); default: break } }
        .onTapGesture { withAnimation { showsChrome.toggle() } }
        .onPlayPauseCommand { if let photo { if photo.isVideo { clip.toggle(photo.id, app) } else { live.toggle(photo, app) } } }
        .onExitCommand { if showsDetails { showsDetails = false } else { close() } }
        .overlay(alignment: .trailing) { if showsDetails, let photo { PhotoDetails(id: photo.id).frame(width: 620).background(.regularMaterial) } }
        #elseif os(macOS)
        .overlay(alignment: .trailing) { if showsDetails, let photo { PhotoDetails(id: photo.id).frame(width: 300).background(.regularMaterial).transition(.move(edge: .trailing)) } }
        #else
        .sheet(isPresented: $showsDetails) { if let photo { PhotoDetails(id: photo.id).presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)) } }
        #endif
    }

    private func settleOnPhoto() {
        let index = viewer.index
        resetZoom()
        clip.close()
        live.stop()
        for i in [index, index + 1, index - 1] where (0..<viewer.count).contains(i) { viewer.appeared(i) }
        prefetch(index)
    }
    /// The neighbours are ready before they are needed.
    private func prefetch(_ index: Int) {
        let requests = [index + 1, index - 1, index + 2].compactMap { photo(at: $0) }.filter { !$0.isVideo }.compactMap { p in
            Art.thumb(p, .large).map { ImageRequest(key: $0, points: size, scale: displayScale) }
        }
        Task { await pipeline?.prefetch(requests) }
    }
    fileprivate func step(_ by: Int) {
        let target = viewer.index + by
        guard (0..<viewer.count).contains(target) else { return withAnimation(Theme.quick) { drag = .zero } }
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.92)) {
            viewer.index = target
            drag = .zero
        }
    }
    private func close() { nav.viewer = nil }
    private func resetZoom() {
        zoom = 1
        pan = .zero
        baseZoom = 1
        basePan = .zero
    }
    private func rotate() {
        guard let photo, let listed = viewer.photo(viewer.index) else { return }
        withAnimation(Theme.quick) { resetZoom() }
        app.rotator.turnRight(photo.id, listed: listed.rotation, app) { [pipeline, size, displayScale] rotation in
            _ = try? await pipeline?.image(for: ImageRequest(key: Art.thumb(photo.id, .large, rotation: rotation), points: size, scale: displayScale))
        }
    }

    #if os(tvOS)
    private struct Gestures: ViewModifier {
        let screen: PhotoScreen
        let size: CGSize
        func body(content: Content) -> some View { content }
    }
    #else
    private struct Gestures: ViewModifier {
        let screen: PhotoScreen
        let size: CGSize
        func body(content: Content) -> some View {
            content
                .gesture(DragGesture(minimumDistance: 8).onChanged { screen.dragging($0.translation) }.onEnded { screen.dropped($0, size) })
                // As in Photos.
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in screen.playLive() })
                .simultaneousGesture(MagnifyGesture().onChanged { screen.magnify($0.magnification, $0.startAnchor, size) }.onEnded { _ in screen.settle(size) })
                .gesture(SpatialTapGesture(count: 2).onEnded { screen.doubleTap($0.location, size) }
                    .exclusively(before: TapGesture().onEnded { withAnimation(.easeInOut(duration: 0.2)) { screen.showsChrome.toggle() } }))
        }
    }
    fileprivate func playLive() { if let photo, photo.motion != nil, live.photo == nil { live.toggle(photo, app) } }
    fileprivate func dragging(_ t: CGSize) {
        if zoom > 1 { pan = CGSize(width: basePan.width + t.width, height: basePan.height + t.height) } else if abs(t.height) > abs(t.width), t.height > 0, drag.width == 0 || drag.height > 0 {
            drag = CGSize(width: 0, height: t.height)
        } else { drag = CGSize(width: t.width, height: 0) }
    }
    fileprivate func dropped(_ g: DragGesture.Value, _ size: CGSize) {
        if zoom > 1 { return settle(size) }
        if drag.height > 110 { return close() }
        let projected = g.predictedEndTranslation.width
        if drag.height == 0, projected < -size.width / 3 { step(1) } else if drag.height == 0, projected > size.width / 3 { step(-1) } else { withAnimation(Theme.quick) { drag = .zero } }
    }
    fileprivate func magnify(_ m: CGFloat, _ anchor: UnitPoint, _ size: CGSize) {
        guard photo?.isVideo == false else { return }
        let new = min(8, max(0.8, baseZoom * m)), ratio = new / baseZoom
        // Keeps what is under the fingers in place.
        let point = CGSize(width: (anchor.x - 0.5) * size.width, height: (anchor.y - 0.5) * size.height)
        zoom = new
        pan = CGSize(width: point.width - (point.width - basePan.width) * ratio, height: point.height - (point.height - basePan.height) * ratio)
    }
    fileprivate func settle(_ size: CGSize) {
        withAnimation(reduceMotion ? nil : Theme.quick) {
            if zoom < 1.05 {
                zoom = 1
                pan = .zero
            } else {
                let limit = CGSize(width: size.width * (zoom - 1) / 2, height: size.height * (zoom - 1) / 2)
                pan = CGSize(width: min(limit.width, max(-limit.width, pan.width)), height: min(limit.height, max(-limit.height, pan.height)))
            }
        }
        baseZoom = zoom
        basePan = pan
    }
    fileprivate func doubleTap(_ at: CGPoint, _ size: CGSize) {
        guard photo?.isVideo == false else { return }
        withAnimation(reduceMotion ? nil : Theme.spring) {
            if zoom > 1 {
                zoom = 1
                pan = .zero
            } else {
                zoom = 2.6
                pan = CGSize(width: (size.width / 2 - at.x) * 1.6, height: (size.height / 2 - at.y) * 1.6)
            }
        }
        settle(size)
    }
    #endif

    private var isFavorite: Bool { photo.map { favorites[$0.id] ?? $0.favorite } ?? false }

    private var chrome: some View {
        VStack {
            HStack {
                #if !os(tvOS)
                Button("Close", systemImage: "xmark", action: close).buttonStyle(.icon).floatingSurface(Circle(), interactive: true)
                #endif
                Spacer()
                VStack(spacing: 1) {
                    if let taken = photo?.taken, let date = ServerDate.capture(taken) {
                        Text(date.formatted(date: .abbreviated, time: .omitted)).font(.subheadline.weight(.semibold))
                        Text(date.formatted(date: .omitted, time: .shortened)).font(.caption).opacity(0.75)
                    } else { Text("No Date").font(.subheadline.weight(.semibold)) }
                }
                .padding(.horizontal, 16).padding(.vertical, 6).floatingSurface()
                Spacer()
                #if !os(tvOS)
                Text("\(viewer.index + 1) / \(viewer.count)").font(.caption.monospacedDigit()).opacity(0.75).frame(minWidth: 44)
                #endif
            }
            if let photo, photo.motion != nil, !photo.isVideo {
                #if os(tvOS)
                LiveBadge(isPlaying: live.photo == photo.id)
                #else
                Button { live.toggle(photo, app) } label: { LiveBadge(isPlaying: live.photo == photo.id).frame(minHeight: 44).contentShape(.rect) }
                    .buttonStyle(.touch).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(live.photo == photo.id ? "Stop Live Photo" : "Play Live Photo")
                #endif
            }
            Spacer()
            #if !os(tvOS)
            HStack(spacing: 4) {
                Button(isFavorite ? "Remove from Favorites" : "Favorite", systemImage: isFavorite ? "heart.fill" : "heart") { favorite() }
                    .foregroundStyle(isFavorite ? Theme.favorite : .white).contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isFavorite).animation(Theme.quick, value: isFavorite)
                Button("Add to Album", systemImage: "rectangle.stack.badge.plus") { if let photo { nav.sheet = .addToAlbum([photo.id]) } }
                Button("Rotate", systemImage: "rotate.right", action: rotate)
                Button("Details", systemImage: "info.circle") { withAnimation(Theme.spring) { showsDetails.toggle() } }
                if viewer.onDelete != nil {
                    Button("Delete", systemImage: "trash") { if let photo { deleting = .photos([photo]) } }.disabled(app.isOffline)
                }
                Menu {
                    if let photo { PhotoMenu(ids: [photo.id], favorite: isFavorite) { mark(photo.id, $0) } }
                    Button("Slideshow", systemImage: "play.rectangle") {
                        Task {
                            let first = photo?.id, all = await viewer.references()
                            nav.slideshow = SlideshowController(all, startAt: first)
                        }
                    }
                } label: { Label("More", systemImage: "ellipsis.circle").frame(width: 44, height: 44).contentShape(.rect) }
                    #if os(macOS)
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    #endif
            }
            .font(.title3).padding(.horizontal, 12).padding(.vertical, 2).floatingSurface()
            #endif
        }
        #if !os(tvOS)
        .buttonStyle(.icon)
        #endif
        .labelStyle(.iconOnly).padding(.horizontal, 16).padding(.vertical, 8)
    }
    private func favorite() {
        guard let photo else { return }
        let new = !isFavorite
        mark(photo.id, new)
        Task { if await !app.attempt(nil, { try await $0.setFavorite([photo.id], new) }) { mark(photo.id, !new) } }
    }
    private func mark(_ id: MediaID, _ on: Bool) {
        favorites[id] = on
        viewer.onFavorite(id, on)
    }
}

private struct PhotoPage: View {
    let photo: Photo?
    let size: CGSize
    let clip: ClipPlayer
    let live: LivePlayer
    let zoom: CGFloat
    @Environment(AppModel.self) private var app
    var body: some View {
        if let photo {
            let turn = app.rotator.pending[photo.id] ?? 0
            if photo.isVideo { InlineVideo(photo: photo, clip: clip, size: size, turn: turn) } else {
                let fitted = Self.fit(photo.aspect, size, turn: turn)
                ZStack {
                    // The thumbnail of the grid is usually ready while the large one loads.
                    Artwork(Art.thumb(photo), points: CGSize(width: 150, height: 150), symbol: "", preview: photo.placeholder)
                    LoadedImage(key: Art.thumb(photo, .large), size: size)
                    if zoom > 1.8 { LoadedImage(key: Art.original(photo), size: CGSize(width: size.width * 2.5, height: size.height * 2.5), rotation: photo.rotation ?? 0) }
                }
                .frame(width: fitted.width, height: fitted.height).rotationEffect(.degrees(Double(turn)))
                .overlay {
                    if live.photo == photo.id {
                        let turned = turn % 180 != 0
                        PlayerSurface(player: live.player, fills: true, rotation: (photo.rotation ?? 0) + turn)
                            .frame(width: turned ? fitted.height : fitted.width, height: turned ? fitted.width : fitted.height).clipped()
                            .opacity(live.isReady ? 1 : 0).allowsHitTesting(false)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: live.isReady).animation(.easeInOut(duration: 0.25), value: live.photo)
                .frame(width: size.width, height: size.height)
                .accessibilityElement().accessibilityLabel("Photo").accessibilityAddTraits(.isImage)
            }
        } else { ProgressView().frame(width: size.width, height: size.height) }
    }
    /// Size of an image that will be turned afterwards.
    static func fit(_ aspect: Double, _ size: CGSize, turn: Int) -> CGSize {
        guard turn % 180 != 0, aspect > 0 else { return fit(aspect, size) }
        let outer = fit(1 / aspect, size)
        return CGSize(width: outer.height, height: outer.width)
    }
    static func fit(_ aspect: Double, _ size: CGSize) -> CGSize {
        guard aspect > 0, size.height > 0 else { return size }
        return size.width / size.height > aspect ? CGSize(width: size.height * aspect, height: size.height) : CGSize(width: size.width, height: size.width / aspect)
    }
}

/// An image that draws nothing until it is there, to put over a smaller version.
struct LoadedImage: View {
    let key: String?
    let size: CGSize
    var rotation = 0
    @Environment(\.imagePipeline) private var pipeline
    @Environment(\.displayScale) private var scale
    @State private var loaded: DecodedImage?
    var body: some View {
        let request = key.map { ImageRequest(key: $0, points: size, scale: scale, rotation: rotation) }
        let image = request.flatMap { pipeline?.cached($0) } ?? loaded
        Color.clear.overlay { if let image { Image(decorative: image.cgImage, scale: 1).resizable().aspectRatio(contentMode: .fill) } }.clipped()
            .task(id: request) {
                loaded = nil
                guard let request, let image = try? await pipeline?.image(for: request), !Task.isCancelled else { return }
                loaded = image
            }
    }
}

/// Plays the clip of a Live Photo once, over the still picture.
@Observable
private final class LivePlayer {
    let player = AVPlayer()
    private(set) var photo: MediaID?
    /// Until then the still picture stays.
    private(set) var isReady = false
    @ObservationIgnored private var following: Task<Void, Never>?

    func toggle(_ p: Photo, _ app: AppModel) {
        let wasOn = photo == p.id
        stop()
        guard !wasOn, let motion = p.motion else { return }
        guard let connection = app.connection, !app.isOffline else { return app.show(APIError.offline) }
        photo = p.id
        // Doesn't interrupt the music.
        player.isMuted = app.audio.isPlaying
        let item = AVPlayerItem(asset: MediaSource(url: connection.stream(motion), cookies: connection.cookies).asset)
        player.replaceCurrentItem(with: item)
        player.play()
        following = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                if item.status == .failed {
                    stop()
                    return app.show(item.error ?? APIError.offline)
                }
                if !isReady, item.currentTime().seconds > 0 { isReady = true }
                if isReady, item.currentTime() >= item.duration || player.rate == 0 && player.timeControlStatus == .paused { return stop() }
            }
        }
    }
    func stop() {
        following?.cancel()
        photo = nil
        isReady = false
        player.replaceCurrentItem(with: nil)
    }
}

private struct LiveBadge: View {
    let isPlaying: Bool
    var body: some View {
        Label("LIVE", systemImage: isPlaying ? "livephoto.play" : "livephoto").labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold)).foregroundStyle(isPlaying ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white))
            .padding(.horizontal, 12).padding(.vertical, 7).floatingSurface(Capsule(), interactive: true)
    }
}

/// Plays one of the videos of the viewer.
@Observable
private final class ClipPlayer {
    private(set) var id: MediaID?
    private(set) var session: VideoSession?

    func toggle(_ photo: MediaID, _ app: AppModel) {
        if id == photo {
            if let session { session.error == nil ? session.toggle() : session.retry() }
            return
        }
        close()
        id = photo
        Task {
            do {
                let info = try await app.fetchOrCached(.playback(photo))
                // Another photo, or the viewer was closed.
                guard id == photo, session == nil else { return }
                app.audio.pause()
                session = VideoSession(info, environment: app.videoEnvironment(tracksProgress: false), startAt: 0)
            } catch {
                guard id == photo else { return }
                id = nil
                app.show(error)
            }
        }
    }
    func close() {
        session?.close()
        session = nil
        id = nil
    }
}

/// A video among the photos, played in place.
private struct InlineVideo: View {
    let photo: Photo
    let clip: ClipPlayer
    let size: CGSize
    let turn: Int
    var body: some View {
        let fitted = PhotoPage.fit(photo.aspect, size, turn: turn)
        ZStack {
            Artwork(Art.thumb(photo, .large), points: fitted, symbol: "video", preview: photo.placeholder).frame(width: fitted.width, height: fitted.height).rotationEffect(.degrees(Double(turn)))
            if clip.id == photo.id, let session = clip.session {
                PlayerSurface(player: session.player, rotation: (photo.rotation ?? 0) + turn).frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement().accessibilityLabel("Video")
    }
}

private struct ClipControls: View {
    let clip: ClipPlayer
    let photo: Photo
    let showsAll: Bool
    @Environment(AppModel.self) private var app
    var body: some View {
        let session = clip.id == photo.id ? clip.session : nil
        let isLoading = clip.id == photo.id && session?.isLoading != false && session?.error == nil
        ZStack {
            if let error = session?.error {
                VStack(spacing: 12) {
                    Text(error).multilineTextAlignment(.center)
                    #if !os(tvOS)
                    Button("Try Again") { session?.retry() }.buttonStyle(.bordered)
                    #endif
                }
                .padding().background(.black.opacity(0.6), in: .rect(cornerRadius: 10)).padding(.horizontal, 30)
            } else if isLoading {
                ProgressView().tint(.white).frame(width: 76, height: 76).floatingSurface(Circle()).allowsHitTesting(false)
            } else if session?.isPlaying != true {
                #if os(tvOS)
                symbol
                #else
                Button { clip.toggle(photo.id, app) } label: { symbol.contentShape(.circle) }.buttonStyle(.touch).accessibilityLabel("Play Video")
                #endif
            }
            #if !os(tvOS)
            if showsAll, let session, session.error == nil {
                VStack {
                    Spacer()
                    HStack(spacing: 14) {
                        Button(session.isPlaying ? "Pause" : "Play", systemImage: session.isPlaying ? "pause.fill" : "play.fill") { session.toggle() }.font(.title2).buttonStyle(.icon)
                        ClockScrubber(clock: session.clock) { session.seek(to: $0) }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 76).frame(maxWidth: 640)
                }
            }
            #endif
        }
    }
    private var symbol: some View { Image(systemName: "play.fill").font(.system(size: 30)).frame(width: 76, height: 76).floatingSurface(Circle(), interactive: true) }
}

struct PhotoDetails: View {
    let id: MediaID
    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var app
    @State private var isEditing = false
    var body: some View {
        ResourceView(.photo(id)) { d, _ in
            List {
                Section {
                    if let title = d.title { Text(title).font(.headline) }
                    if let text = d.description { Text(text).font(.footnote) }
                    #if !os(tvOS)
                    Button("Edit Details…", systemImage: "pencil") { isEditing = true }.disabled(app.isOffline)
                    #endif
                }
                Section {
                    row("Name", d.name)
                    if !d.undated, let date = ServerDate.capture(d.correctedAt ?? d.takenAt) { row("Taken", date.formatted(date: .long, time: .shortened)) }
                    row("Size", "\(d.width) × \(d.height) · \(Formatting.bytes(d.size))")
                    if d.durationMs > 0 { row("Length", Formatting.clock(Double(d.durationMs) / 1000)) }
                    if d.motion != nil { row("Kind", "Live Photo") }
                    row("Folder", d.dir)
                }
                if d.camera != nil || d.lens != nil || d.iso != nil {
                    Section("Camera") {
                        if let c = d.camera { row("Camera", c) }
                        if let l = d.lens { row("Lens", l) }
                        if let f = d.focalLength { row("Focal length", "\(f.formatted(.number.precision(.fractionLength(0...1)))) mm") }
                        if let a = d.aperture { row("Aperture", "ƒ/\(a.formatted(.number.precision(.fractionLength(0...1))))") }
                        if let e = d.exposure { row("Exposure", "\(e) s") }
                        if let i = d.iso { row("ISO", "\(i)") }
                    }
                }
                if let lat = d.latitude, let lon = d.longitude {
                    Section("Location") {
                        let precision = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5)).locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
                        row("Coordinates", "\(lat.formatted(precision)), \(lon.formatted(precision))")
                        #if !os(tvOS)
                        Button("Open in Maps", systemImage: "map") {
                            if let url = URL(string: "https://maps.apple.com/?ll=\(lat.formatted(precision)),\(lon.formatted(precision))&q=Photo") { openURL(url) }
                        }
                        #endif
                    }
                }
                if !d.albums.isEmpty { Section("Albums") { ForEach(d.albums) { Text($0.name) } } }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            .sheet(isPresented: $isEditing) { DetailsEditor(target: .file(id)) }
            #endif
        }
    }
    private func row(_ name: String, _ value: String) -> some View { LabeledContent(name) { Text(value).multilineTextAlignment(.trailing) }.font(.footnote) }
}

/// Slideshow with crossfades, slow pan and zoom, and music.
struct SlideshowScreen: View {
    @Bindable var show: SlideshowController
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.imagePipeline) private var pipeline
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsControls = true
    @State private var showsSettings = false
    @State private var activity = 0
    /// Slide whose image is ready: the previous one stays until then.
    @State private var visible: PhotoReference?
    #if os(tvOS)
    @FocusState private var controlsFocused: Bool
    #endif

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if let visible {
                    Slide(id: visible.id, image: image(visible), size: g.size, seconds: show.settings.seconds, moves: show.settings.motion && !reduceMotion, isPlaying: show.isPlaying)
                        .id(visible.id).transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 1.2), value: visible)
            .contentShape(.rect)
            #if os(tvOS)
            .focusable(!showsControls)
            .onMoveCommand { switch $0 { case .left: show.previous(); case .right: show.next(); default: reveal() } }
            .onTapGesture { reveal() }
            #else
            .onTapGesture { showsControls ? (showsControls = false) : reveal() }
            #endif
            .task(id: show.current) { await prepare(g.size) }
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) { if showsControls { controls.transition(.opacity) } }
        .overlay { if show.slides.isEmpty { ContentUnavailableView("No Photos to Show", systemImage: "photo") } }
        .animation(.easeInOut(duration: 0.25), value: showsControls)
        .background { KeyActions(actions: keys) }
        .environment(\.colorScheme, .dark).foregroundStyle(.white)
        .sheet(isPresented: $showsSettings) { SlideshowOptions(show: show) }
        .task(id: activity) {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, show.isPlaying, !showsSettings { showsControls = false }
        }
        .onAppear { show.play(); keepAwake(true) }
        .onDisappear { show.pause(); keepAwake(false) }
        .onChange(of: show.isFinished) { _, finished in if finished { showsControls = true } }
        #if os(iOS)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        #elseif os(tvOS)
        .onPlayPauseCommand { show.toggle(); reveal() }
        .onExitCommand { nav.slideshow = nil }
        #endif
    }

    private var keys: [(KeyEquivalent, () -> Void)] {
        var k: [(KeyEquivalent, () -> Void)] = [(.leftArrow, { show.previous() }), (.rightArrow, { show.next() }), (.escape, { nav.slideshow = nil })]
        #if os(iOS)
        k.append((.space, { show.toggle(); reveal() }))
        #endif
        return k
    }
    private func reveal() {
        showsControls = true
        activity += 1
        #if os(tvOS)
        controlsFocused = true
        #endif
    }
    private func image(_ p: PhotoReference) -> String { Art.thumb(p.id, .large, rotation: p.rotation.map { app.rotator.current(p.id, $0) }) }
    private func request(_ p: PhotoReference, _ size: CGSize) -> ImageRequest { ImageRequest(key: image(p), points: size, scale: displayScale) }
    private func prepare(_ size: CGSize) async {
        guard let current = show.current, let pipeline else { return }
        _ = try? await pipeline.image(for: request(current, size))
        guard !Task.isCancelled else { return }
        visible = current
        await pipeline.prefetch(show.upcoming.map { request($0, size) })
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Close", systemImage: "xmark") { nav.slideshow = nil }
            Button("Previous", systemImage: "backward.fill") { show.previous(); reveal() }
            Button(show.isPlaying ? "Pause" : "Play", systemImage: show.isPlaying ? "pause.fill" : "play.fill") { show.toggle(); reveal() }.font(.title)
                #if os(tvOS)
                .focused($controlsFocused)
                #endif
            Button("Next", systemImage: "forward.fill") { show.next(); reveal() }
            Button("Options", systemImage: "slider.horizontal.3") { showsSettings = true }
        }
        .labelStyle(.iconOnly).font(.title3)
        #if !os(tvOS)
        .buttonStyle(.icon)
        #endif
        .padding(.horizontal, 14).padding(.vertical, 4).floatingSurface().padding(.bottom, 30)
    }

    private func keepAwake(_ on: Bool) {
        #if !os(macOS)
        UIApplication.shared.isIdleTimerDisabled = on || AppModel.shared.uploads.isActive
        #else
        DisplaySleep.shared.prevent(on)
        #endif
    }
}

#if os(macOS)
final class DisplaySleep {
    static let shared = DisplaySleep()
    private var activity: (any NSObjectProtocol)?
    func prevent(_ on: Bool) {
        if on, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Slideshow") } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}
#endif

private struct Slide: View {
    let id: MediaID
    let image: String
    let size: CGSize
    let seconds: Double
    let moves: Bool
    let isPlaying: Bool
    @State private var moved = false
    var body: some View {
        // Each photo moves its own way, always the same.
        let direction = CGFloat(id % 2 == 0 ? 1 : -1), zoomsIn = id % 3 != 0
        Artwork(image, points: size, symbol: "", mode: .fit).frame(width: size.width, height: size.height)
        .scaleEffect(moves ? (moved == zoomsIn ? 1.1 : 1) : 1)
        .offset(x: moves ? (moved ? 1 : -1) * direction * size.width * 0.018 : 0)
        .onAppear { withAnimation(.linear(duration: seconds + 2)) { moved = true } }
    }
}

private struct SlideshowOptions: View {
    @Bindable var show: SlideshowController
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [Playlist] = []
    var body: some View {
        NavigationStack {
            Form {
                Picker("Time per Photo", selection: $show.settings.seconds) { ForEach(SlideshowSettings.durations, id: \.self) { Text("\(Int($0)) seconds").tag($0) } }
                Picker("Order", selection: $show.settings.order) { ForEach(SlideshowSettings.Order.allCases, id: \.self) { Text($0.label).tag($0) } }
                Toggle("Pan and Zoom", isOn: $show.settings.motion)
                Toggle("Repeat", isOn: $show.settings.loop)
                Section("Music") {
                    if let track = app.audio.current {
                        Button { app.audio.toggle() } label: { Label("\(track.title) · \(track.artist)", systemImage: app.audio.isPlaying ? "pause.fill" : "play.fill").lineLimit(1) }
                    }
                    ForEach(playlists) { list in
                        Button(list.name, systemImage: "music.note.list") {
                            Task {
                                guard let detail = try? await app.fetchOrCached(.playlist(list.id)) else { return app.show(APIError.offline) }
                                app.audio.play(detail.tracks.map(\.track))
                            }
                        }
                    }
                    let saved = app.downloads.items.values.filter { $0.kind == .audio && $0.state == .finished && $0.server == app.serverID }
                    if !saved.isEmpty { Button("Downloaded Songs", systemImage: "arrow.down.circle") { app.audio.play(saved.compactMap { $0.decoded(Track.self) }, shuffled: true) } }
                }
            }
            .formStyle(.grouped).navigationTitle("Slideshow").inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 420, height: 460)
        #elseif os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .task { playlists = (try? await app.fetchOrCached(.playlists)) ?? [] }
    }
}
