import APIClient
import AVFoundation
import CoreModels
import Foundation
import Observation

/// Text on screen, apart from the player so that a new line doesn't redraw the controls.
@MainActor @Observable
public final class SubtitleOverlay {
    public internal(set) var text: String?
}

public enum VideoQuality: Int, CaseIterable, Sendable, Identifiable {
    case original = 0, p1080 = 1080, p720 = 720, p480 = 480
    public var id: Int { rawValue }
    public var label: String { self == .original ? "Original" : "\(rawValue)p" }
}

/// Plays one video: the original file when the device can, else a conversion made by the server.
///
/// A conversion starts at any point and its clock begins at zero, so positions here are always
/// those of the file: `offset` plus the time of the player.
@MainActor @Observable
public final class VideoSession: NowPlayingSource {
    /// What the session needs from the app.
    public struct Environment {
        public var client: APIClient?
        public var connection: Connection?
        /// Downloaded copy: a file, or a playlist served from this device.
        public var local: (Playback) async -> URL?
        public var subtitles: (_ file: MediaID, _ track: String) async throws -> String
        /// Position in milliseconds; called every few seconds and when playback stops.
        public var report: (Playback, Int64) -> Void
        /// Something that the person didn't ask for and is good to know.
        public var notify: (String) -> Void
        /// For a tiny screen: the server always makes a version this tall.
        public var height: Int?
        public init(client: APIClient?, connection: Connection?, local: @escaping (Playback) async -> URL?,
                    subtitles: @escaping (MediaID, String) async throws -> String, report: @escaping (Playback, Int64) -> Void,
                    notify: @escaping (String) -> Void = { _ in }, height: Int? = nil) {
            self.client = client
            self.connection = connection
            self.local = local
            self.subtitles = subtitles
            self.report = report
            self.notify = notify
            self.height = height
        }
    }

    public enum Mode: Equatable, Sendable { case local, direct, converted(transcoding: Bool) }

    public let info: Playback
    public let player = AVPlayer()
    public let clock = PlaybackClock()
    public let overlay = SubtitleOverlay()
    public private(set) var isPlaying = false
    public private(set) var isLoading = true
    public private(set) var error: String?
    public private(set) var mode: Mode = .direct
    public private(set) var hasEnded = false
    public private(set) var audio: Int?
    public private(set) var subtitle: Playback.Subtitle?
    /// Those of the file and the ones downloaded while watching.
    public private(set) var subtitles: [Playback.Subtitle]
    public private(set) var quality: VideoQuality = .original
    public var rate: Float = 1 {
        didSet {
            player.defaultRate = rate
            if isPlaying { player.rate = rate }
        }
    }
    public static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var offset = 0.0
    @ObservationIgnored private var hls: HLSSession?
    @ObservationIgnored private var forceTranscode = false
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pinging: Task<Void, Never>?
    @ObservationIgnored private var cues: SubtitleTrack?
    @ObservationIgnored private var cueLoading: Task<Void, Never>?
    @ObservationIgnored private var downloading: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var lastReport = 0.0
    @ObservationIgnored private var wantsPlay = true
    @ObservationIgnored private var isClosed = false

    /// Lets the server replace this device's previous conversion instead of counting both.
    private static let playerID = UUID().uuidString
    private static var order: UInt64 = 0

    public init(_ info: Playback, environment: Environment, startAt seconds: Double? = nil) {
        self.info = info
        self.environment = environment
        subtitles = info.subtitles
        clock.duration = Double(info.durationMs) / 1000
        audio = (info.audio.first(where: \.default) ?? info.audio.first)?.index
        #if os(iOS) || os(tvOS)
        player.preventsDisplaySleepDuringVideoPlayback = true
        #endif
        #if os(iOS)
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        #endif
        observe()
        if let preferred = Self.preferredSubtitle(info) { select(subtitle: preferred, remember: false) }
        open(at: seconds ?? (info.watched ? 0 : Double(info.positionMs) / 1000))
        if info.subtitleSearch?.auto == true, let client = environment.client { downloading = Task { await findSubtitles(client) } }
    }

    /// Whether the system can decode the file as it is.
    public static func playsDirectly(_ info: Playback) -> Bool { AVURLAsset.isPlayableExtendedMIMEType(info.mime) }

    static func preferredSubtitle(_ info: Playback) -> Playback.Subtitle? {
        if let language = UserDefaults.standard.string(forKey: "subtitleLanguage") {
            let known = info.subtitles.filter { Formatting.sameLanguage($0.language, language) && !$0.burn }
            return known.first { !$0.forced } ?? known.first
        }
        return info.subtitles.first { $0.forced && $0.default && !$0.burn }
    }

    // Opening ---------------------------------------------------------------------------

    private var needsServer: Bool { environment.height != nil || quality != .original || forceTranscode || subtitle?.burn == true || !Self.playsDirectly(info) }

    private func open(at seconds: Double) {
        attempt += 1
        let turn = attempt
        opening?.cancel()
        isLoading = true
        hasEnded = false
        error = nil
        clock.elapsed = seconds
        opening = Task {
            await activateSession()
            if let local = await environment.local(info) {
                guard turn == attempt else { return }
                stopConversion()
                mode = .local
                offset = 0
                play(AVURLAsset(url: local), from: seconds, turn)
            } else if !needsServer, let connection = environment.connection {
                stopConversion()
                mode = .direct
                offset = 0
                play(MediaSource(url: connection.stream(info.id), cookies: connection.cookies).asset, from: seconds, turn)
            } else { await convert(from: seconds, turn) }
        }
    }

    private func convert(from seconds: Double, _ turn: Int) async {
        guard let client = environment.client else { return fail("Connect to your server to play this video.") }
        Self.order += 1
        let request = HLSRequest(start: seconds, audio: audio, height: environment.height ?? (quality == .original ? nil : quality.rawValue),
                                 burn: subtitle?.burn == true ? subtitle?.stream : nil, forceTranscode: forceTranscode,
                                 player: Self.playerID, order: Self.order)
        do {
            let session = try await client.startHLS(info.id, request)
            guard turn == attempt, !isClosed else { return await client.stopHLS(session.id) }
            pinging?.cancel()
            hls = session
            mode = .converted(transcoding: session.transcoding)
            offset = session.start
            // The address may have changed while waiting.
            let connection = await client.connection
            play(MediaSource(url: connection.url(session.url), cookies: connection.cookies).asset, from: seconds, turn)
            pinging = Task {
                // Paused videos don't request anything, and the server would end the session.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(25))
                    if !Task.isCancelled { try? await client.keepHLS(session.id) }
                }
            }
        } catch is CancellationError {
        } catch let error as APIError where error.status == 409 {
            // Replaced by a newer request of this same player.
        } catch { if turn == attempt { fail(error.localizedDescription) } }
    }

    private func stopConversion() {
        pinging?.cancel()
        guard let id = hls?.id, let client = environment.client else { return }
        hls = nil
        Task { await client.stopHLS(id) }
    }

    private func play(_ asset: AVURLAsset, from seconds: Double, _ turn: Int) {
        let item = AVPlayerItem(asset: asset)
        if case .converted = mode {
            // The playlist grows while the server converts, but it isn't a live broadcast.
            item.automaticallyPreservesTimeOffsetFromLive = false
        }
        observers = [item.observe(\.status) { [weak self] item, _ in
            let (status, message) = (item.status, item.error?.localizedDescription)
            Task { @MainActor in self?.statusChanged(status, message, from: seconds, turn) }
        }]
        isSeeking = true
        player.replaceCurrentItem(with: item)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, _ message: String?, from seconds: Double, _ turn: Int) {
        guard turn == attempt, !isClosed else { return }
        switch status {
        case .readyToPlay:
            if mode == .direct || mode == .local { applyAudioSelection() }
            let time = CMTime(seconds: max(0, seconds - offset), preferredTimescale: 600)
            begin(at: time, turn)
        case .failed: recover(message, from: seconds)
        default: break
        }
    }

    private func begin(at time: CMTime, _ turn: Int, tries: Int = 3) {
        // A playlist that is still growing starts at its end, and with a wide tolerance the player stays there.
        let isGrowing = if case .converted = mode { true } else { false }
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: isGrowing ? CMTime(seconds: 1, preferredTimescale: 600) : .positiveInfinity) { [weak self] _ in
            Task { @MainActor in
                guard let self, turn == self.attempt else { return }
                // The Apple Watch may go back to the end while it loads the playlist.
                if isGrowing, tries > 0, abs(self.player.currentTime().seconds - time.seconds) > 2 {
                    try? await Task.sleep(for: .milliseconds(200))
                    if turn == self.attempt { self.begin(at: time, turn, tries: tries - 1) }
                    return
                }
                self.isSeeking = false
                self.isLoading = false
                if self.wantsPlay { self.play() }
            }
        }
    }

    /// Falls back from the original to a remuxed copy, and from there to a full conversion.
    private func recover(_ message: String?, from seconds: Double) {
        switch mode {
        case .direct, .converted(transcoding: false):
            forceTranscode = true
            open(at: max(seconds, clock.elapsed))
        default: fail(message ?? "This video can't be played.")
        }
    }
    private func fail(_ message: String) {
        isLoading = false
        isPlaying = false
        error = message
    }
    public func retry() { open(at: clock.elapsed) }

    private func activateSession() async {
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        #if !os(iOS)
        // The watch also plays videos on its speaker, unlike music.
        try? session.setCategory(.playback, mode: .moviePlayback)
        #else
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        #endif
        try? session.setActive(true)
        #endif
    }

    // Commands ----------------------------------------------------------------------------

    public func play() {
        wantsPlay = true
        guard !isLoading else { return }
        if hasEnded { return seek(to: 0) }
        player.rate = rate
        NowPlayingCenter.shared.activate(self)
    }
    public func pause() {
        wantsPlay = false
        player.pause()
        report(force: true)
        NowPlayingCenter.shared.update()
    }
    public func toggle() { isPlaying ? pause() : play() }

    public func seek(to seconds: Double) {
        let target = min(max(0, seconds), max(0, clock.duration - 1))
        let wasAt = clock.elapsed
        clock.elapsed = target
        hasEnded = false
        updateOverlay()
        if case .converted = mode, !isAvailable(target, from: wasAt) { return open(at: target) }
        guard !isLoading else { return open(at: target) }
        isSeeking = true
        let turn = attempt
        player.seek(to: CMTime(seconds: target - offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in
                guard let self, done, turn == self.attempt else { return }
                self.isSeeking = false
                if self.wantsPlay { self.play() }
                self.report(force: true)
            }
        }
    }
    public func skip(_ seconds: Double) { seek(to: clock.elapsed + seconds) }

    /// The server only keeps two minutes behind the position, and hasn't produced what is far ahead.
    private func isAvailable(_ target: Double, from position: Double) -> Bool {
        guard target > position - 90, let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue else { return false }
        return target - offset >= 0 && target - offset < range.end.seconds - 1
    }

    public func select(audio index: Int) {
        guard index != audio else { return }
        audio = index
        if case .converted = mode { return open(at: clock.elapsed) }
        applyAudioSelection()
    }
    private func applyAudioSelection() {
        guard info.audio.count > 1, let item = player.currentItem, let position = info.audio.firstIndex(where: { $0.index == audio }) else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
            if group.options.count == info.audio.count { item.select(group.options[position], in: group) } else if mode == .direct {
                forceTranscode = false
                await convert(from: clock.elapsed, attempt)
            }
        }
    }

    public func select(subtitle new: Playback.Subtitle?, remember: Bool = true) {
        guard new != subtitle else { return }
        let burned = subtitle?.burn == true
        subtitle = new
        if remember { UserDefaults.standard.set(new?.language, forKey: "subtitleLanguage") }
        cueLoading?.cancel()
        cues = nil
        overlay.text = nil
        if attempt > 0, burned || new?.burn == true { open(at: clock.elapsed) }
        guard let new, !new.burn else { return }
        cueLoading = Task {
            do {
                let track = try await Self.parse(environment.subtitles(info.id, new.track))
                guard !Task.isCancelled, subtitle == new else { return }
                cues = track
                updateOverlay()
            } catch is CancellationError {
            } catch {
                if subtitle == new { subtitle = nil }
            }
        }
    }
    /// The video has none: the server looks for them while it plays.
    private func findSubtitles(_ client: APIClient) async {
        // Nobody asked for them. Searching by hand explains what is wrong.
        guard let found = try? await client.downloadSubtitles(for: info.id), !isClosed else { return }
        add(found)
        if subtitle == nil, Formatting.sameLanguage(found.language, UserDefaults.standard.string(forKey: "subtitleLanguage")) {
            select(subtitle: found, remember: false)
        } else { environment.notify("Subtitles in \(Formatting.language(found.language) ?? "your language") are now available") }
    }
    public func add(_ new: Playback.Subtitle) {
        subtitles.removeAll { $0.track == new.track }
        subtitles.append(new)
    }
    public func remove(_ old: Playback.Subtitle) {
        if subtitle == old { select(subtitle: nil, remember: false) }
        subtitles.removeAll { $0.track == old.track }
    }
    private nonisolated static func parse(_ text: String) async -> SubtitleTrack { SubtitleTrack(text) }

    public func select(quality new: VideoQuality) {
        guard new != quality else { return }
        quality = new
        open(at: clock.elapsed)
    }
    /// Sizes smaller than the original.
    public var qualities: [VideoQuality] {
        mode == .local ? [] : VideoQuality.allCases.filter { $0 == .original || $0.rawValue < (info.video?.height ?? 0) }
    }

    /// Stops everything and saves the position.
    public func close() {
        guard !isClosed else { return }
        report(force: true)
        isClosed = true
        attempt += 1
        opening?.cancel()
        cueLoading?.cancel()
        downloading?.cancel()
        stopConversion()
        player.pause()
        observers = []
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
        NowPlayingCenter.shared.deactivate(self)
    }

    // Following the player ----------------------------------------------------------------------

    private func observe() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        tokens.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { if let item, item === self?.player.currentItem { self?.ended() } }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let item, item === self.player.currentItem else { return }
                // The session ended on the server, or the network changed.
                self.open(at: self.clock.elapsed)
            }
        })
        tokens.append(NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let playing = self.player.rate > 0
                if playing != self.isPlaying { self.isPlaying = playing }
                NowPlayingCenter.shared.update()
            }
        })
    }

    private func tick(_ seconds: Double) {
        guard !isSeeking, !isLoading, seconds.isFinite else { return }
        let position = offset + seconds
        if abs(clock.elapsed - position) > 0.05 { clock.elapsed = min(position, max(clock.duration, position)) }
        updateOverlay()
        report(force: false)
    }
    private func updateOverlay() {
        let text = cues?.text(at: clock.elapsed)
        if overlay.text != text { overlay.text = text }
    }
    private func ended() {
        // A conversion that broke off isn't the end of the video.
        if clock.duration > 0, clock.elapsed < clock.duration * 0.9, case .converted = mode { return open(at: clock.elapsed) }
        clock.elapsed = clock.duration
        wantsPlay = false
        report(force: true)
        hasEnded = true
    }
    private func report(force: Bool) {
        let position = clock.elapsed
        guard !isClosed, position > 5 || force && position > 1, force || abs(position - lastReport) >= 10 else { return }
        lastReport = position
        environment.report(info, Int64(position * 1000))
    }

    // Lock screen ---------------------------------------------------------------------------------

    public var skipsBySeconds: Bool { true }
    public var nowPlaying: NowPlayingInfo? {
        NowPlayingInfo(title: info.displayTitle, artist: info.displaySubtitle ?? "", album: "", duration: clock.duration,
                       elapsed: clock.elapsed, rate: isPlaying ? Double(rate) : 0, isVideo: true)
    }
    public func next() { skip(15) }
    public func previous() { skip(-15) }
}
