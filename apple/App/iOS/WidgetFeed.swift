import APIClient
import CoreModels
import Foundation
import ImagePipeline
import MediaEngine
import Observation
import WidgetData
import WidgetKit
#if os(iOS)
import UIKit
#endif

/// Leaves for the widgets what they show, and does what their buttons ask.
final class WidgetFeed {
    private let app: AppModel
    private let store: WidgetStore?
    private var playerTask: Task<Void, Never>?
    private var libraryTask: Task<Void, Never>?
    private var isStale = false
    private var savedServer: UUID?

    init(app: AppModel, store: WidgetStore? = .shared) {
        self.app = app
        self.store = store
    }

    func start() {
        PlayerActions.perform = { [weak self] in await self?.perform($0) }
        guard store != nil else { return }
        // The app was closed by the system in the middle of a song.
        Task { await savePlayer() }
        followPlayer()
        followLibrary()
        libraryChanged()
    }

    // Player ---------------------------------------------------------------------------

    private func followPlayer() {
        withObservationTracking {
            let audio = app.audio
            _ = (audio.queue, audio.isPlaying, audio.isLoading, audio.seeks, audio.quality, audio.liveTitle)
        } onChange: { [weak self] in
            // The new value is there afterwards.
            Task { @MainActor in
                self?.followPlayer()
                self?.playerTask?.cancel()
                self?.playerTask = Task {
                    // A new song changes several things in a row, and what the widgets asked for is already there.
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { await self?.savePlayer() }
                }
            }
        }
    }

    private func savePlayer(waitsForCover: Bool = true) async {
        guard let store else { return }
        let audio = app.audio, items = audio.queue.items
        // Closed from the app: what was playing stays, to go on with it from the widget.
        guard let index = audio.queue.index else {
            if let old: WidgetPlayer = store.load(.player), old.isPlaying { savePlayer(old.stopped(at: .now), store) }
            return
        }
        let entry = items[index], key = Art.artwork(entry.track.cover), cover = key.map { Self.name($0, Self.coverSize) }
        // While a song loads, what was asked for is shown: it is corrected if it takes long.
        func state() -> WidgetPlayer {
            let range = max(0, index - 20)..<min(items.count, index + 80)
            return WidgetPlayer(
                server: app.serverID, queue: items[range].map { .init(id: $0.id, track: $0.track) }, index: index - range.lowerBound, offset: range.lowerBound, total: items.count,
                isPlaying: audio.isPlaying, elapsed: audio.position, isShuffled: audio.queue.isShuffled, repeatMode: audio.queue.repeatMode.rawValue,
                cover: cover.flatMap { store.hasImage($0) ? $0 : nil }, note: audio.liveTitle, kbps: audio.quality?.kbps, kHz: audio.quality?.kHz, channels: audio.quality?.channels)
        }
        let first = state()
        guard waitsForCover, let key, first.cover == nil else { return savePlayer(first, store) }
        // If the song is already there, what is known of it waits for its cover, to draw everything once.
        let shown: WidgetPlayer? = store.load(.player)
        if shown.map({ $0.queue.indices.contains($0.index) && $0.queue[$0.index].id == entry.id && $0.isPlaying == first.isPlaying }) != true { savePlayer(first, store) }
        _ = await save(key, Self.coverSize, store)
        guard audio.queue.items == items, audio.queue.index == index else { return }
        savePlayer(state(), store)
    }
    private func savePlayer(_ state: WidgetPlayer, _ store: WidgetStore) {
        let shown: WidgetPlayer? = store.load(.player)
        if let shown, state.looksLike(shown, at: .now) { return }
        try? store.save(state, .player)
        for kind in [WidgetKind.music, WidgetKind.nowPlaying] { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        // It has no cover.
        if var shown {
            shown.cover = state.cover
            if state.looksLike(shown, at: .now) { return }
        }
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.retro)
    }

    /// Runs with the app in the background, maybe just started by the system.
    func perform(_ action: PlayerAction) async {
        let audio = app.audio
        // The widget is drawn again when this returns, so nothing here waits for the server. Until it sounds, the app stays awake.
        let finish = keepAwake()
        Task {
            for _ in 0..<100 where audio.isLoading || audio.current == nil { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            finish()
        }
        if action != .pause, action != .stop, !audio.isPlaying { await audio.prepare() }
        if !audio.hasQueue {
            guard action != .pause, action != .stop, let saved: WidgetPlayer = store?.load(.player), saved.server == app.serverID, saved.current != nil else { return }
            // The app has just started: which address of the server answers. It is already being looked for.
            for _ in 0..<10 where app.reach == .unknown && !app.offlineMode { try? await Task.sleep(for: .milliseconds(100)) }
            var index = saved.index, from = saved.elapsed(at: saved.date)
            if case .jump(let id) = action, let i = saved.queue.firstIndex(where: { $0.id == id }) { (index, from) = (i, 0) }
            if case .seek(let fraction) = action { from = saved.duration * fraction }
            audio.play(saved.queue.map(\.track), startAt: index, from: from >= saved.duration - 1 ? 0 : from)
            while audio.queue.repeatMode.rawValue != saved.repeatMode, audio.queue.repeatMode != RepeatMode.allCases.last { audio.cycleRepeat() }
            switch action {
            case .next: audio.next()
            case .previous: audio.previous()
            case .shuffle: audio.toggleShuffle()
            case .repeatMode: audio.cycleRepeat()
            default: break
            }
        } else {
            switch action {
            case .toggle: audio.toggle()
            case .play: audio.play()
            case .pause: audio.pause()
            case .stop:
                audio.pause()
                audio.seek(to: 0)
            case .next: audio.next()
            case .previous: audio.previous()
            case .shuffle: audio.toggleShuffle()
            case .repeatMode: audio.cycleRepeat()
            case .jump(let id): audio.jump(to: id)
            case .seek(let fraction): audio.seek(to: audio.clock.duration * fraction)
            }
        }
        await savePlayer(waitsForCover: false)
        followCover()
    }

    /// The cover arrives later, and only then Now Playing is drawn again.
    private func followCover() {
        playerTask?.cancel()
        playerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await self?.savePlayer() }
        }
    }

    // Library ----------------------------------------------------------------------------

    private func followLibrary() {
        withObservationTracking { _ = (app.revision, app.phase, app.reach, app.serverID) } onChange: { [weak self] in
            Task { @MainActor in
                self?.followLibrary()
                self?.libraryChanged()
            }
        }
    }
    /// Soon after a change, and then at most once a minute: a scan or a photo backup report changes for hours.
    private func libraryChanged() {
        isStale = true
        if app.phase != .ready || app.serverID != savedServer {
            // What belongs to another server doesn't wait.
            libraryTask?.cancel()
            libraryTask = nil
            savedServer = app.serverID
        }
        guard libraryTask == nil else { return }
        let delay = app.phase == .ready ? 1 : 0
        libraryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            while !Task.isCancelled, let self, isStale {
                isStale = false
                let isSaved = await saveLibrary()
                // Without the server, what comes next is usually that it answers.
                try? await Task.sleep(for: .seconds(isSaved ? 60 : 3))
            }
            if !Task.isCancelled { self?.libraryTask = nil }
        }
    }

    /// False if the server didn't answer.
    @discardableResult
    func saveLibrary() async -> Bool {
        guard let store else { return true }
        guard app.phase == .ready else {
            // Signed out: nothing of that server stays in sight.
            store.clear()
            WidgetCenter.shared.reloadAllTimelines()
            return true
        }
        let server = app.serverID
        if let player: WidgetPlayer = store.load(.player), player.server != server {
            store.clear()
            WidgetCenter.shared.reloadAllTimelines()
        }
        guard !app.isOffline, let home = try? await app.fetch(.home) else { return false }
        // Leaving the app right after opening it must not leave the widgets empty.
        let finish = keepAwake()
        defer { finish() }
        let playable = Array((home.continue + home.nextUp).prefix(6)), titles = Self.mix([home.movies, home.shows, home.documentaries], 9)
        var library = WidgetLibrary(unfinished: playable.map { WidgetVideo(id: $0.fileId, title: $0.title, detail: $0.subtitle, fraction: $0.fraction) },
                                    recent: titles.map { WidgetTitle(id: $0.id, title: $0.title) })
        let stills = playable.map { Art.artwork($0.still ?? $0.backdrop) ?? Art.thumb($0.fileId, .large) }, posters = titles.map { Art.artwork($0.poster) ?? Art.thumb($0.thumbFile, .medium) }
        func illustrate() {
            for (i, key) in stills.enumerated() { library.unfinished[i].image = saved(key, Self.stillSize, store) }
            for (i, key) in posters.enumerated() { library.recent[i].image = saved(key, Self.posterSize, store) }
        }
        // First the words, with the images that are already there.
        illustrate()
        keep(library, .library, [WidgetKind.unfinished, WidgetKind.recent], store)
        await save(stills, Self.stillSize, store)
        await save(posters, Self.posterSize, store)
        guard !Task.isCancelled, server == app.serverID, app.phase == .ready else { return true }
        illustrate()
        keep(library, .library, [WidgetKind.unfinished, WidgetKind.recent], store)

        let latest = home.photos.filter { !$0.isVideo }.prefix(12).map(key)
        await save(latest, Self.photoSize, store)
        var photos = store.load(.photos) ?? WidgetPhotos()
        photos.latest = latest.compactMap { saved($0, Self.photoSize, store) }
        keep(photos, .photos, [WidgetKind.memories, WidgetKind.rotatingPhotos], store)
        var years: [(day: String, memory: Memory, key: String)] = []
        for days in 0..<7 {
            let day = Memory.day(Date.now.addingTimeInterval(Double(days) * 86_400))
            // Older servers don't have them.
            guard let found = try? await app.fetch(.memories(day)) else { break }
            for memory in found.prefix(4) { if let photo = memory.items.first(where: { !$0.isVideo }) ?? memory.items.first { years.append((day, memory, key(photo))) } }
        }
        await save(years.map(\.key), Self.photoSize, store)
        guard !Task.isCancelled, server == app.serverID, app.phase == .ready else { return true }
        photos.memories = years.compactMap { y in saved(y.key, Self.photoSize, store).map { .init(day: y.day, year: y.memory.year, count: y.memory.count, image: $0) } }
        keep(photos, .photos, [WidgetKind.memories, WidgetKind.rotatingPhotos], store)
        let cover = (store.load(.player) as WidgetPlayer?)?.cover
        store.prune(keeping: Set(library.unfinished.compactMap(\.image) + library.recent.compactMap(\.image) + photos.memories.map(\.image) + photos.latest + [cover].compactMap(\.self)))
        return true
    }

    // Enough for the largest widget.
    private static let coverSize = CGSize(width: 1000, height: 1000), stillSize = CGSize(width: 1100, height: 620), posterSize = CGSize(width: 400, height: 600), photoSize = CGSize(width: 1600, height: 1600)
    /// The first of each list, then the second ones...
    private static func mix(_ lists: [[TitleCard]], _ limit: Int) -> [TitleCard] {
        Array((0..<limit).flatMap { i in lists.compactMap { $0.indices.contains(i) ? $0[i] : nil } }.prefix(limit))
    }
    private func key(_ photo: Photo) -> String { Art.thumb(app.rotator.photo(photo), .large) ?? "" }

    /// Saves it if it changed, and only then draws its widgets again.
    private func keep<T: Codable & Equatable>(_ value: T, _ part: WidgetStore.Part, _ kinds: [String], _ store: WidgetStore) {
        guard store.load(part) != value, (try? store.save(value, part)) != nil else { return }
        for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }
    /// Name of an image that is already there.
    private func saved(_ key: String?, _ size: CGSize, _ store: WidgetStore) -> String? { key.map { Self.name($0, size) }.flatMap { store.hasImage($0) ? $0 : nil } }
    /// With the size: a version that saves them larger doesn't keep the old ones.
    private static func name(_ key: String, _ size: CGSize) -> String { WidgetStore.name("\(key)/\(Int(size.width))") }
    /// Several at once: one that takes long doesn't stop the others.
    private func save(_ keys: [String?], _ size: CGSize, _ store: WidgetStore) async {
        await withTaskGroup(of: Void.self) { group in for key in keys { group.addTask { _ = await self.save(key, size, store) } } }
    }
    /// Asks for some time after the app is closed. Returns how to give it back.
    private func keepAwake() -> () -> Void {
        #if os(iOS)
        var id = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask(withName: "Widgets") { end() }
        return end
        #else
        return {}
        #endif
    }

    /// Name of the saved image, already reduced: a widget has little memory.
    private func save(_ key: String?, _ size: CGSize, _ store: WidgetStore) async -> String? {
        guard let key else { return nil }
        let name = Self.name(key, size)
        if store.hasImage(name) { return name }
        guard let image = try? await app.images.image(for: ImageRequest(key: key, pixels: size)), let data = JPEG.encode(image.cgImage) else { return nil }
        return (try? store.save(image: data, as: name)) != nil ? name : nil
    }

    /// Something was tapped.
    func open(_ url: URL, _ nav: Navigator) {
        guard let link = WidgetLink(url), app.phase == .ready else { return }
        nav.viewer = nil
        nav.slideshow = nil
        switch link {
        case .player:
            nav.retroPlayer = false
            if app.audio.hasQueue { nav.showsPlayer = true } else { nav.place = .listenNow }
        case .retroPlayer:
            nav.retroPlayer = true
            if app.audio.hasQueue { nav.showsPlayer = true } else { nav.place = .listenNow }
        case .video(let id): Task { await app.play(video: id) }
        case .title(let id): show(.title(id), in: .movies, nav)
        case .memories(let day): show(.memories(day), in: .photos, nav)
        case .photos: show(nil, in: .photos, nav)
        }
    }
    private func show(_ route: Route?, in place: Place, _ nav: Navigator) {
        app.closeVideoIfOpen()
        nav.showsPlayer = false
        nav.place = place
        nav.paths[place] = route.map { [$0] } ?? []
    }
}
