import APIClient
import CoreModels
import Foundation
import ImagePipeline
import MediaEngine
import Network
import Observation
import OfflineStore
import ServerConfig
import SwiftUI

struct Toast: Equatable, Identifiable {
    let id = UUID()
    var message: String
    var symbol = "checkmark.circle.fill"
    var isError = false
}

/// State shared by every screen. One per process.
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Phase { case setup, signIn, ready }
    enum Reach { case unknown, online, offline }

    let servers: ServerStore
    let store: LibraryStore
    let downloads: DownloadManager
    let audio = AudioPlayer()
    let uploads = UploadCenter()
    let rotator = Rotator()
    let favorites = Favorites()
    private(set) var images: ImagePipeline
    private(set) var client: APIClient?
    private(set) var connection: Connection?
    private(set) var reach = Reach.unknown
    private(set) var needsSignIn = false
    /// Changes when the contents of the server do, so that screens load again.
    private(set) var revision = 0
    private(set) var jobs: [MediaID: ScanJob] = [:]
    private(set) var operations: [String: FileOperation] = [:]
    private(set) var pendingChanges = 0
    var toast: Toast?
    var video: VideoSession?
    @ObservationIgnored private var videoRequest = 0
    /// The person chose to use only what is on this device.
    var offlineMode: Bool {
        didSet {
            UserDefaults.standard.set(offlineMode, forKey: "offlineMode")
            if offlineMode { listener?.cancel() } else { Task { await checkServer() } }
        }
    }
    #if os(iOS)
    @ObservationIgnored private(set) lazy var watch = WatchLink(app: self)
    @ObservationIgnored private(set) lazy var backup = PhotoBackupModel(app: self)
    @ObservationIgnored private(set) lazy var widgets = WidgetFeed(app: self)
    #endif

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var recheck: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var isSendingPlays = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var isActive = true
    /// Mobile data, a shared connection, or Low Data Mode.
    private(set) var isMetered = false
    @ObservationIgnored let loopback: LoopbackServer

    private init() {
        // Without a database there is nothing to show, but memory still lets the app work.
        store = (try? LibraryStore.open()) ?? (try! LibraryStore.open(inMemory: true))
        servers = ServerStore()
        let downloads = DownloadManager(store: store)
        self.downloads = downloads
        loopback = LoopbackServer(root: downloads.root)
        images = ImagePipeline { _ in nil }
        offlineMode = UserDefaults.standard.bool(forKey: "offlineMode")
        configureAudio()
        connect()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied, metered = path.isExpensive || path.isConstrained
            Task { @MainActor in
                self?.isMetered = metered
                await self?.networkChanged(available)
            }
        }
        monitor.start(queue: DispatchQueue(label: "network"))
        let store = store
        Task(priority: .background) { await store.trimCache() }
    }

    var phase: Phase { servers.active == nil ? .setup : needsSignIn ? .signIn : .ready }
    var isOffline: Bool { offlineMode || reach == .offline }
    var serverID: UUID { servers.active?.id ?? UUID(uuid: UUID_NULL) }

    // Server ---------------------------------------------------------------------

    /// Points everything at the active server.
    func connect() {
        listener?.cancel()
        jobs = [:]
        operations = [:]
        reach = .unknown
        needsSignIn = false
        favorites.clear()
        #if os(iOS)
        defer { backup.load() }
        #endif
        guard let profile = servers.active else {
            client = nil
            connection = nil
            downloads.use(client: nil, connection: nil, server: nil)
            return
        }
        let connection = Connection(baseURL: profile.baseURL, token: servers.token(for: profile.id))
        let client = APIClient(connection: connection, alternatives: profile.urls)
        self.client = client
        self.connection = connection
        downloads.use(client: client, connection: connection, server: profile.id)
        images = makePipeline(profile.id)
        Task { [weak self] in
            await client.onConnectionChange { [weak self] new in
                Task { @MainActor in
                    guard let self, self.client === client else { return }
                    self.connection = new
                    self.downloads.use(client: client, connection: new, server: profile.id)
                }
            }
            await self?.checkServer()
        }
        revision += 1
        Task { await loadFavorites() }
    }

    private func makePipeline(_ server: UUID) -> ImagePipeline {
        let folder = URL.cachesDirectory.appending(path: "Images/\(server.uuidString)")
        #if os(tvOS)
        let limit = 300 << 20
        #else
        let limit = (UserDefaults.standard.object(forKey: "imageCacheMB") as? Int ?? 500) << 20
        #endif
        return ImagePipeline(configuration: .init(diskLimit: limit, directory: folder)) { [weak self] key in await self?.locate(key) }
    }

    /// Finds an image on this device first, then on the server.
    private func locate(_ key: String) -> ImageLocation? {
        if let file = downloads.sidecar(key) { return .file(file) }
        // Radio stations have no cover: a sign with their name is drawn.
        let sign = "artwork/" + Radio.sign
        if key.hasPrefix(sign) {
            let name = String(key.dropFirst(sign.count))
            return .drawn { StationSign.draw(name, $0) }
        }
        let parts = key.split(separator: "/")
        guard parts.count >= 2 else { return nil }
        // Rotation asked for, and the one that the saved copy has.
        let wanted = parts.count == 4 ? Int(parts[3].dropFirst().prefix { $0 != "-" }) : nil
        if let wanted, let id = MediaID(parts[1]), let file = downloads.sidecar(parts.prefix(3).joined(separator: "/")) {
            return .file(file, rotation: wanted - (savedRotation(id) ?? 0))
        }
        if parts[0] == "original", let id = MediaID(parts[1]), let file = downloads.localURL(id) { return .file(file) }
        if isOffline, parts[0] == "thumb", let id = MediaID(parts[1]), let item = downloads.item(id), item.kind == .photo {
            // Without the server, sizes that weren't saved come from the original.
            return downloads.localURL(id).map { .file($0, rotation: wanted ?? savedRotation(id) ?? 0) }
        }
        guard !offlineMode, let connection else { return nil }
        switch parts[0] {
        case "artwork": return .remote(connection.request(connection.url("/" + key)))
        case "thumb" where parts.count >= 3: return .remote(connection.request(connection.url("/files/\(parts[1])/thumb/\(parts[2])")))
        case "original": return .remote(connection.request(connection.url("/files/\(parts[1])/stream")))
        default: return nil
        }
    }

    private func savedRotation(_ id: MediaID) -> Int? { downloads.item(id)?.decoded(PhotoDetail.self)?.rotation }

    /// A photo or video was turned: what is kept on this device follows.
    func rotated(_ id: MediaID) async {
        await images.remove(Connection.ThumbSize.allCases.map { Art.thumb(id, $0, rotation: nil) })
        guard let item = downloads.item(id) else { return }
        let payload: Data? = switch item.kind {
        case .photo: try? await ServerJSON.encode(fetch(.photo(id)))
        case .video: try? await ServerJSON.encode(fetch(.playback(id)))
        default: nil
        }
        if let payload { await downloads.refresh(id, payload: payload) }
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active { Task { await checkServer() } } else {
            listener?.cancel()
            recheck?.cancel()
        }
    }

    private func networkChanged(_ available: Bool) async {
        guard client != nil else { return }
        if available { await checkServer() } else { setReach(.offline) }
    }

    /// Looks for the best address and the state of the session.
    func checkServer() async {
        guard let client, !offlineMode else { return }
        guard await client.reconnect() != nil else { return setReach(.offline) }
        guard self.client === client else { return }
        do {
            let status = try await client.get("/auth/me", as: AuthStatus.self)
            needsSignIn = !status.authenticated
            setReach(.online)
            if status.authenticated {
                listen()
                downloads.resumeInterrupted()
                await syncPending()
                await sendPlays()
                await loadFavorites()
                #if os(iOS)
                backup.wake()
                #endif
                await learnRemoteAddress(client)
            }
        } catch { note(error) }
    }

    /// The server knows its address in Tailscale: nobody has to write it.
    private func learnRemoteAddress(_ client: APIClient) async {
        guard var profile = servers.active, profile.fallbackURL == nil,
              let text = try? await client.load(.system).remoteUrl, let url = try? ServerAddress.normalize(text),
              url != profile.baseURL, self.client === client else { return }
        profile.fallbackURL = url
        servers.save(profile)
        await client.add(alternative: url)
    }

    private func setReach(_ new: Reach) {
        if new != reach { reach = new }
        recheck?.cancel()
        guard new == .offline, isActive else { return }
        listener?.cancel()
        recheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { await self?.checkServer() }
        }
    }

    private func note(_ error: Error) {
        switch error as? APIError {
        case .offline: setReach(.offline)
        case .unauthorized: needsSignIn = true
        default: break
        }
    }

    func signedIn(token: String) {
        guard let profile = servers.active else { return }
        servers.save(profile, token: token)
        connect()
    }
    func signOut() {
        guard let profile = servers.active else { return }
        let client = client
        Task { await client?.signOut() }
        servers.signOut(profile.id)
        audio.stop()
        connect()
        needsSignIn = true
    }
    func select(server id: UUID) {
        guard id != servers.active?.id else { return }
        audio.stop()
        servers.select(id)
        connect()
    }
    func remove(server id: UUID) async {
        let wasActive = id == servers.active?.id
        if wasActive { audio.stop() }
        await downloads.removeAll(server: id)
        await store.forget(server: id)
        servers.remove(id)
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "Images/\(id.uuidString)"))
        if wasActive { connect() }
    }

    // Loading ------------------------------------------------------------------------

    private func key(_ path: String) -> String { "\(serverID.uuidString)\(path)" }

    /// Last known answer, for showing something at once.
    func cached<T>(_ resource: Resource<T>) async -> T? { await store.cached(T.self, key(resource.key)) }

    /// Current answer, which is kept for the next time.
    func fetch<T>(_ resource: Resource<T>) async throws -> T {
        guard let client, !offlineMode else { throw APIError.offline }
        do {
            let (key, store) = (key(resource.key), store)
            let value: T = try await Self.fetch(resource, client, store, key)
            if reach != .online { setReach(.online) }
            return value
        } catch {
            if self.client === client { note(error) }
            throw error
        }
    }
    @concurrent private nonisolated static func fetch<T>(_ r: Resource<T>, _ client: APIClient, _ store: LibraryStore, _ key: String) async throws -> T {
        let data = try await client.data("GET", r.path, query: r.query)
        let value = try APIClient.decode(T.self, data)
        // The screen doesn't wait until it is saved.
        Task(priority: .utility) { await store.cache(data, key) }
        return value
    }
    /// Server first, else what was saved.
    func fetchOrCached<T>(_ resource: Resource<T>) async throws -> T {
        do { return try await fetch(resource) } catch {
            if let old = await cached(resource) { return old }
            throw error
        }
    }

    /// Runs an action of the person and tells how it went.
    @discardableResult
    func attempt(_ success: String? = nil, _ action: (APIClient) async throws -> Void) async -> Bool {
        do {
            guard let client, !offlineMode else { throw APIError.offline }
            try await action(client)
            if let success { toast = Toast(message: success) }
            return true
        } catch is CancellationError { return false } catch {
            note(error)
            show(error)
            return false
        }
    }
    /// Moves photos or videos to the trash of the server. Returns those that are gone; the caller reloads.
    func delete(_ files: [MediaID]) async -> Set<MediaID> {
        var gone = Set<MediaID>(), failure: String?
        let done = await attempt { client in
            for start in stride(from: 0, to: files.count, by: 200) {
                let result = try await client.deleteMedia(Array(files[start..<min(start + 200, files.count)]))
                gone.formUnion(result.deleted)
                failure = failure ?? result.failed.first?.error
            }
        }
        if let failure { show(APIError.server(status: 409, message: failure)) } else if done { toast = Toast(message: "Moved to the trash", symbol: "trash.fill") }
        return gone
    }
    func show(_ error: Error) { toast = Toast(message: error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true) }
    func contentsChanged() {
        revision += 1
        Task { await loadFavorites() }
    }

    // Live events ------------------------------------------------------------------------

    private func listen() {
        listener?.cancel()
        guard let client, isActive else { return }
        listener = Task { [weak self] in
            while !Task.isCancelled {
                do { for try await event in await client.events() { self?.handle(event) } } catch {}
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func handle(_ event: ServerEvent) {
        switch event {
        case .job(let job):
            jobs[job.libraryId] = job
            if !job.isRunning { forget(\.jobs, job.libraryId, after: 4) }
        case .fileOperation(let op):
            operations[op.id] = op
            guard op.status != "running" else { return }
            if op.status == "error" { toast = Toast(message: op.message ?? "The operation failed.", symbol: "exclamationmark.triangle.fill", isError: true) }
            forget(\.operations, op.id, after: 3)
            scheduleRefresh()
        case .libraryChanged: scheduleRefresh()
        case .enrich, .unknown: break
        }
    }
    private func forget<K: Hashable, V: Equatable>(_ path: ReferenceWritableKeyPath<AppModel, [K: V]>, _ key: K, after seconds: Double) {
        let value = self[keyPath: path][key]
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if self[keyPath: path][key] == value { self[keyPath: path][key] = nil }
        }
    }
    /// Scans report many changes in a row.
    private func scheduleRefresh() {
        guard refresh == nil else { return }
        refresh = Task {
            try? await Task.sleep(for: .seconds(1.5))
            refresh = nil
            revision += 1
        }
    }

    // Music ----------------------------------------------------------------------------------

    /// Radio stations, and if they can be changed. They also sound when this server can't be reached, or is an older one without them.
    func stations() async -> (list: [Radio], canEdit: Bool) {
        if let list = try? await fetch(.radios) { return (list, true) }
        return (await cached(.radios) ?? Radio.builtIn, false)
    }

    func loadFavorites() async {
        guard servers.active != nil else { return }
        await favorites.load { try await fetchOrCached(.favoriteSongs) }
    }
    func setFavorite(_ tracks: [Track], _ favorite: Bool, isQuiet: Bool = false) {
        let ids = tracks.filter { !$0.isLive }.map(\.id)
        Task {
            guard await attempt(nil, { try await favorites.set(ids, favorite, $0) }) else { return }
            if !isQuiet { toast = Toast(message: favorite ? "Added to Favorites" : "Removed from Favorites", symbol: favorite ? "heart.fill" : "heart.slash.fill") }
            contentsChanged()
        }
    }

    private func configureAudio() {
        audio.source = { [weak self] track, compatible in
            guard let self else { return nil }
            if let file = downloads.localURL(track.id) { return MediaSource(url: file) }
            guard !offlineMode, let connection else { return nil }
            return MediaSource(url: connection.stream(track.id, compatible: compatible), cookies: connection.cookies)
        }
        audio.artwork = { [weak self] track in
            guard let key = Art.artwork(track.cover), let images = self?.images else { return nil }
            return try? await images.image(for: ImageRequest(key: key, pixels: CGSize(width: 600, height: 600))).cgImage
        }
        audio.onPlay = { [weak self] track in
            guard let self else { return }
            let (store, server) = (store, serverID)
            Task {
                await store.recordPlay(track, server: server)
                await sendPlays()
            }
        }
        audio.similar = { [weak self] track in
            guard let self else { return [] }
            if isOffline {
                return downloads.items.values.filter { $0.kind == .audio && $0.state == .finished }.compactMap { $0.decoded(Track.self) }.shuffled()
            }
            var found: [Track] = []
            if let genre = track.genre { found += (try? await fetch(.tracks(genre: genre, limit: 200)))?.items ?? [] }
            if found.count < 20 { found += (try? await fetch(.artist(track.artistId)))?.tracks ?? [] }
            return found.shuffled()
        }
        audio.willPlay = { [weak self] in self?.video?.pause() }
    }

    /// Adds to the history of the server what was heard here, also without a connection.
    private func sendPlays() async {
        guard !isSendingPlays, let client, !isOffline else { return }
        isSendingPlays = true
        defer { isSendingPlays = false }
        let server = serverID, key = "playsShared.\(server.uuidString)"
        if !UserDefaults.standard.bool(forKey: key) {
            await store.queueOldPlays(server: server)
            UserDefaults.standard.set(true, forKey: key)
        }
        while serverID == server {
            let plays = await store.pendingPlays(server: server)
            // Kept for later if it fails. Older servers don't have a history.
            guard !plays.isEmpty, (try? await client.addPlays(plays)) != nil else { return }
            await store.sent(plays, server: server)
        }
    }

    // Video ------------------------------------------------------------------------------------

    func play(video file: MediaID, startAt seconds: Double? = nil) async {
        videoRequest += 1
        let request = videoRequest
        do {
            var info: Playback
            if let item = downloads.item(file), item.state == .finished, let saved = item.decoded(Playback.self) {
                // The copy on the device plays at once, with the most recent position there is.
                info = (try? await fetch(.playback(file))) ?? saved
            } else { info = try await fetchOrCached(.playback(file)) }
            if let change = await store.pending(server: serverID).first(where: { $0.file == file }) {
                switch change.action {
                case .progress(let position, let duration):
                    info.positionMs = position
                    info.watched = SyncQueue.isFinished(position, duration)
                case .watched(let watched, _, _):
                    info.positionMs = 0
                    info.watched = watched
                }
            }
            // Closed, or another one chosen, while this one was loading.
            guard request == videoRequest else { return }
            open(info, startAt: seconds)
        } catch { show(error) }
    }

    func open(_ info: Playback, startAt seconds: Double? = nil, tracksProgress: Bool = true) {
        audio.pause()
        video?.close()
        video = VideoSession(info, environment: videoEnvironment(tracksProgress: tracksProgress), startAt: seconds)
    }
    func closeVideoIfOpen() { if video != nil { closeVideo() } }
    func closeVideo() {
        videoRequest += 1
        video?.close()
        video = nil
        // The position changed, and with it "Continue Watching".
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            revision += 1
        }
    }

    func videoEnvironment(tracksProgress: Bool) -> VideoSession.Environment {
        VideoSession.Environment(
            client: offlineMode ? nil : client, connection: offlineMode ? nil : connection,
            local: { [weak self] info in
                guard let self, let item = downloads.item(info.id), item.state == .finished else { return nil }
                return item.converted ? try? await loopback.url(for: item.path + "/index.m3u8") : downloads.localURL(info.id)
            },
            subtitles: { [weak self] file, track in
                guard let self else { throw CancellationError() }
                if let saved = downloads.sidecar(DownloadManager.subtitleKey(file, track)) { return try String(contentsOf: saved, encoding: .utf8) }
                guard let client, !offlineMode else { throw APIError.offline }
                return try await client.subtitles(file, track: track)
            },
            report: { [weak self] info, position in if tracksProgress { self?.report(info, position) } },
            notify: { [weak self] message in self?.toast = Toast(message: message, symbol: "captions.bubble.fill") })
    }

    // Progress ------------------------------------------------------------------------------------

    private func report(_ info: Playback, _ position: Int64) {
        let change = PendingChange(server: serverID, file: info.id, action: .progress(positionMs: position, durationMs: info.durationMs),
                                   baseline: .init(positionMs: info.positionMs, watched: info.watched))
        Task { await submit(change) }
    }
    func setWatched(_ watched: Bool, title: TitleDetail, episode: Episode? = nil, season: Int? = nil) async {
        // Every file affected is queued on its own when there is no connection.
        let files = title.files.filter { file in
            guard let e = title.episode(for: file) else { return episode == nil && season == nil }
            return (episode == nil || e.id == episode?.id) && (season == nil || e.season == season)
        }
        do {
            guard let client, !isOffline else { throw APIError.offline }
            try await client.setWatched(watched, title: title.id, season: season, episode: episode?.id)
        } catch APIError.offline {
            for file in files {
                await store.enqueue(PendingChange(server: serverID, file: file.id, action: .watched(watched, title: title.id, episode: file.episodeId),
                                                  baseline: .init(positionMs: file.positionMs, watched: file.watched)))
            }
            pendingChanges = await store.pending(server: serverID).count
            toast = Toast(message: "Saved. It will sync when the server is available.", symbol: "arrow.triangle.2.circlepath")
        } catch { show(error) }
        revision += 1
    }

    /// Sends a position, or keeps it until the server can be reached.
    private func submit(_ change: PendingChange) async {
        if !isOffline, let client, case .progress(let position, let duration) = change.action {
            do {
                try await client.reportProgress(change.file, positionMs: position, durationMs: duration)
                // An older position must not be sent afterwards.
                await store.resolve(change)
                return
            } catch { note(error) }
        }
        await store.enqueue(change)
        pendingChanges = await store.pending(server: serverID).count
    }

    /// Sends what happened offline, unless something newer happened on another device.
    func syncPending() async {
        guard !isSyncing, let client else { return }
        isSyncing = true
        defer { isSyncing = false }
        let server = serverID
        let changes = await store.pending(server: server)
        pendingChanges = changes.count
        guard !changes.isEmpty else { return }
        let unfinished = (try? await client.load(.home))?.continue ?? []
        for change in changes {
            do {
                let current = try await client.load(.playback(change.file))
                let state = PendingChange.Baseline(positionMs: current.positionMs, watched: current.watched)
                let time = unfinished.first { $0.fileId == change.file }?.updatedAt.flatMap(ServerDate.instant)
                if SyncQueue.decide(change, server: state, updatedAt: time) == .send {
                    switch change.action {
                    case .progress(let position, let duration): try await client.reportProgress(change.file, positionMs: position, durationMs: duration)
                    case .watched(let watched, let title, let episode): try await client.setWatched(watched, title: title, episode: episode)
                    }
                }
                await store.resolve(change)
            } catch let error as APIError where error.status == 404 {
                // The file is gone, and its progress with it.
                await store.resolve(change)
            } catch { break }
        }
        pendingChanges = await store.pending(server: server).count
        revision += 1
    }
}
