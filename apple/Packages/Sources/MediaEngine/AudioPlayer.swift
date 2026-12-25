import APIClient
import AVFoundation
import CoreModels
import Foundation
import Observation

/// Where a song or video is read from.
public struct MediaSource: Sendable {
    public var url: URL
    public var cookies: [HTTPCookie]
    public init(url: URL, cookies: [HTTPCookie] = []) {
        self.url = url
        self.cookies = cookies
    }
    public var isLocal: Bool { url.isFileURL }
    public var asset: AVURLAsset {
        AVURLAsset(url: url, options: cookies.isEmpty ? nil : [AVURLAssetHTTPCookiesKey: cookies])
    }
}

/// What the file of a song says about its sound.
public struct AudioQuality: Sendable, Equatable {
    public var kbps: Int?
    public var kHz: Double?
    public var channels: Int?

    @MainActor static func read(_ asset: AVAsset) async -> AudioQuality? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let (rate, formats) = try? await track.load(.estimatedDataRate, .formatDescriptions) else { return nil }
        let format = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        return AudioQuality(kbps: rate > 0 ? Int((rate / 1000).rounded()) : nil, kHz: format.map { $0.mSampleRate / 1000 }, channels: format.map { Int($0.mChannelsPerFrame) })
    }
}

@MainActor @Observable
public final class AudioPlayer: NowPlayingSource {
    public private(set) var queue = PlayQueue()
    public private(set) var isPlaying = false
    public private(set) var isLoading = false
    public private(set) var error: String?
    /// Of the current song, once it is known.
    public private(set) var quality: AudioQuality?
    /// Changes when the position jumps, for those who don't follow `clock`.
    public private(set) var seeks = 0
    /// Continue with similar music when the queue ends.
    public var autoplay: Bool { didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") } }
    public var volume: Double {
        didSet { player.volume = Float(volume) }
    }
    public let clock = PlaybackClock()

    // Provided by the app.
    /// Local file or address of a song. `compatible` asks for a version converted by the server.
    @ObservationIgnored public var source: (Track, _ compatible: Bool) async -> MediaSource? = { _, _ in nil }
    @ObservationIgnored public var artwork: (Track) async -> CGImage? = { _ in nil }
    @ObservationIgnored public var similar: (Track) async -> [Track] = { _ in [] }
    @ObservationIgnored public var onPlay: (Track) -> Void = { _ in }
    /// Another player must stop before this one starts.
    @ObservationIgnored public var willPlay: () -> Void = {}

    @ObservationIgnored private let player = AVQueuePlayer()
    /// Queue entry of each item given to the player: the current one and, at most, the next.
    @ObservationIgnored private var loaded: [(id: UUID, item: AVPlayerItem, compatible: Bool)] = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var preloading: Task<Void, Never>?
    @ObservationIgnored private var statusObservers: [NSKeyValueObservation] = []
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var counted: UUID?
    @ObservationIgnored private var failures = 0
    /// Where the song that is being loaded starts.
    @ObservationIgnored private var resumeAt: Double?

    public init() {
        autoplay = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true
        volume = 1
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        #if !os(watchOS)
        player.allowsExternalPlayback = false
        #endif
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        observeSystem()
    }

    public var current: Track? { queue.current?.track }
    public var hasQueue: Bool { queue.current != nil }

    // Commands ---------------------------------------------------------------------

    public func play(_ tracks: [Track], startAt index: Int = 0, shuffled: Bool = false, from seconds: Double = 0) {
        guard !tracks.isEmpty else { return }
        let mode = queue.repeatMode
        queue.replace(with: tracks, startAt: index, shuffled: shuffled)
        queue.repeatMode = mode
        load(play: true, from: seconds)
    }
    /// Asks the system for the sound now. In the background it only grants it while it runs the action of a widget.
    public func prepare() async { try? await Self.activateSession() }
    /// Where the song is, or where it will start once it is loaded.
    public var position: Double { resumeAt ?? clock.elapsed }
    public func playNext(_ tracks: [Track]) { edit { $0.playNext(tracks) } }
    public func playLast(_ tracks: [Track]) { edit { $0.append(tracks) } }
    public func remove(_ ids: Set<UUID>) { edit { $0.remove(ids) } }
    public func moveUpNext(from: IndexSet, to: Int) { edit { $0.moveUpNext(from: from, to: to) } }
    public func clearUpNext() { edit { $0.clearUpNext() } }
    public func toggleShuffle() { edit { $0.setShuffled(!$0.isShuffled) } }
    public func cycleRepeat() { edit { $0.repeatMode = $0.repeatMode.next } }
    private func edit(_ change: (inout PlayQueue) -> Void) {
        let wasEmpty = !hasQueue
        change(&queue)
        player.actionAtItemEnd = queue.repeatMode == .one ? .none : .advance
        if wasEmpty, hasQueue { load(play: true) } else { preload() }
    }
    public func jump(to id: UUID) { if queue.jump(to: id) { load(play: true) } }

    public func toggle() { isPlaying ? pause() : play() }
    public func play() {
        guard hasQueue else { return }
        guard loaded.first?.id == queue.current?.id, player.currentItem != nil else { return load(play: true) }
        start()
    }
    public func pause() {
        player.pause()
        isPlaying = false
        NowPlayingCenter.shared.update()
    }
    public func next() {
        if queue.advance(manually: true) { load(play: true) } else { reachedEnd() }
    }
    public func previous() {
        // As everywhere: first back to the beginning, then to the previous song.
        if clock.elapsed > 3 || !queue.goBack() { seek(to: 0) } else { load(play: true) }
    }
    public func seek(to seconds: Double) {
        let target = min(max(0, seconds), max(0, clock.duration - 0.5))
        clock.elapsed = target
        seeking = true
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.seeking = false
                self?.seeks += 1
                NowPlayingCenter.shared.update()
            }
        }
    }
    public func stop() {
        loading?.cancel()
        preloading?.cancel()
        player.pause()
        player.removeAllItems()
        loaded = []
        queue.clear()
        isPlaying = false
        isLoading = false
        clock.elapsed = 0
        NowPlayingCenter.shared.deactivate(self)
    }
    public func clearError() { error = nil }

    // Loading ---------------------------------------------------------------------

    private func start() {
        willPlay()
        isPlaying = true
        Task {
            do { try await Self.activateSession() } catch {
                // On the watch: the person closed the headphone picker.
                pause()
                return
            }
            guard isPlaying else { return }
            player.play()
            NowPlayingCenter.shared.activate(self)
        }
    }

    private static func activateSession() async throws {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        #elseif os(watchOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try await session.activate()
        #endif
    }

    private func load(play: Bool, compatible: Bool = false, from seconds: Double = 0) {
        guard let entry = queue.current else { return }
        resumeAt = seconds > 0 ? seconds : nil
        loading?.cancel()
        preloading?.cancel()
        error = nil
        clock.elapsed = 0
        clock.duration = entry.track.seconds
        // Skipping to the song that was already prepared is immediate.
        if !compatible, let i = loaded.firstIndex(where: { $0.id == entry.id }), i > 0, player.items().contains(loaded[i].item) {
            player.advanceToNextItem()
            loaded.removeFirst(i)
            began(entry, play: play)
            return
        }
        player.pause()
        player.removeAllItems()
        loaded = []
        isLoading = true
        isPlaying = play
        loading = Task {
            let needsConversion = compatible || !AudioFormat.isNative(entry.track.ext)
            guard let source = await source(entry.track, needsConversion) else {
                if !Task.isCancelled { failed(entry.id, "“\(entry.track.title)” isn't available without the server.") }
                return
            }
            guard !Task.isCancelled, queue.current?.id == entry.id else { return }
            let item = AVPlayerItem(asset: source.asset)
            insert(item, entry.id, needsConversion)
            began(entry, play: play)
        }
    }

    private func insert(_ item: AVPlayerItem, _ id: UUID, _ compatible: Bool) {
        item.preferredForwardBufferDuration = 0
        loaded.append((id, item, compatible))
        player.insert(item, after: nil)
        statusObservers = statusObservers.suffix(2)
        statusObservers.append(item.observe(\.status) { [weak self] item, _ in
            let (status, message) = (item.status, item.error?.localizedDescription)
            Task { @MainActor in self?.statusChanged(id, status, message) }
        })
    }

    private func began(_ entry: QueueItem, play: Bool) {
        clock.duration = entry.track.seconds
        clock.elapsed = 0
        player.actionAtItemEnd = queue.repeatMode == .one ? .none : .advance
        if let start = resumeAt {
            resumeAt = nil
            seek(to: start)
        }
        if play { start() }
        quality = nil
        if let asset = loaded.first?.item.asset {
            Task {
                let found = await AudioQuality.read(asset)
                if queue.current?.id == entry.id { quality = found }
            }
        }
        NowPlayingCenter.shared.activate(self)
        NowPlayingCenter.shared.setArtwork(nil, for: self)
        Task {
            let image = await artwork(entry.track)
            if queue.current?.id == entry.id { NowPlayingCenter.shared.setArtwork(image, for: self) }
        }
        preload()
    }

    /// Prepares the next song so that it starts without a gap.
    private func preload() {
        preloading?.cancel()
        guard let current = queue.current, loaded.first?.id == current.id else { return }
        let next = queue.following.flatMap { $0.id == current.id ? nil : $0 }
        if loaded.count > 1 {
            if loaded[1].id == next?.id { return }
            loaded.dropFirst().forEach { player.remove($0.item) }
            loaded.removeLast(loaded.count - 1)
        }
        guard let next else { return }
        preloading = Task(priority: .utility) {
            let convert = !AudioFormat.isNative(next.track.ext)
            guard let source = await source(next.track, convert), !Task.isCancelled,
                  queue.following?.id == next.id, loaded.count == 1 else { return }
            insert(AVPlayerItem(asset: source.asset), next.id, convert)
        }
    }

    private func statusChanged(_ id: UUID, _ status: AVPlayerItem.Status, _ message: String?) {
        guard queue.current?.id == id, let entry = loaded.first(where: { $0.id == id }) else { return }
        switch status {
        case .readyToPlay:
            isLoading = false
            failures = 0
        case .failed where !entry.compatible: load(play: isPlaying, compatible: true)
        case .failed: failed(id, message ?? "This song can't be played.")
        default: break
        }
    }

    private func failed(_ id: UUID, _ message: String) {
        guard queue.current?.id == id else { return }
        isLoading = false
        error = message
        failures += 1
        // Skips a damaged file, but doesn't run through the whole queue without a server.
        if failures < 3, isPlaying, queue.repeatMode != .one, queue.advance() { load(play: true) } else {
            isPlaying = false
            player.pause()
            NowPlayingCenter.shared.update()
        }
    }

    private func tick(_ seconds: Double) {
        guard !seeking, seconds.isFinite, loaded.first?.item === player.currentItem else { return }
        if abs(clock.elapsed - seconds) > 0.05 { clock.elapsed = seconds }
        if seconds > 0, isLoading { isLoading = false }
        if let entry = queue.current, counted != entry.id, seconds > min(20, clock.duration / 2) {
            counted = entry.id
            onPlay(entry.track)
        }
    }

    private func ended(_ item: AVPlayerItem) {
        guard loaded.first?.item === item else { return }
        if queue.repeatMode == .one {
            counted = nil
            seek(to: 0)
            player.play()
            return
        }
        guard queue.advance(), let entry = queue.current else { return reachedEnd() }
        if loaded.count > 1, loaded[1].id == entry.id {
            // The player already moved on by itself.
            loaded.removeFirst()
            began(entry, play: true)
        } else { load(play: true) }
    }

    private func reachedEnd() {
        guard autoplay, let last = queue.current?.track else { return finishQueue() }
        Task {
            let known = Set(queue.items.map(\.track.id))
            let more = await similar(last).filter { !known.contains($0.id) }.prefix(20)
            guard !more.isEmpty else { return finishQueue() }
            queue.append(Array(more))
            if queue.advance(manually: true) { load(play: true) }
        }
    }
    /// Leaves the last song ready to play again.
    private func finishQueue() {
        pause()
        if player.currentItem == nil { load(play: false) } else { seek(to: 0) }
    }

    // System -----------------------------------------------------------------------------

    private func observeSystem() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { if let item { self?.ended(item) } }
        }
        #if !os(macOS)
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self.resumeAfterInterruption = self.isPlaying
                    self.pause()
                } else if self.resumeAfterInterruption, AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    self.resumeAfterInterruption = false
                    self.play()
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            // Headphones unplugged.
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { if self?.isPlaying == true { self?.pause() } }
        }
        #endif
    }

    // Lock screen ---------------------------------------------------------------------------

    public var skipsBySeconds: Bool { false }
    public var nowPlaying: NowPlayingInfo? {
        current.map {
            NowPlayingInfo(title: $0.title, artist: $0.artist, album: $0.album, duration: clock.duration, elapsed: clock.elapsed,
                           rate: isPlaying ? 1 : 0, isVideo: false)
        }
    }
}
