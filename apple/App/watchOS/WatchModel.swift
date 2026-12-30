import APIClient
import CoreModels
import Foundation
import ImagePipeline
import MediaEngine
import Observation
import ServerConfig
import WatchConnectivity

/// Everything on the server, what is kept on the watch, and the link with the iPhone.
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    let audio = AudioPlayer()
    let images: ImagePipeline
    private(set) var manifest = WatchManifest()
    /// Entries whose file is here.
    private(set) var installed: Set<String> = []
    private(set) var downloading: [String: Double] = [:]
    private(set) var remote: RemoteState?
    private(set) var remoteArtwork: Data?
    private(set) var isReachable = false
    private(set) var used: Int64 = 0
    private(set) var free: Int64 = 0
    /// The server set on this watch, which goes before the one of the iPhone. Its session is in the Keychain.
    private(set) var own = UserDefaults.standard.data(forKey: "ownServer").flatMap { try? JSONDecoder().decode(WatchManifest.Direct.self, from: $0) }
    /// Whether the server answers, in words.
    private(set) var check: String?
    /// The server. Without it, only what is on the watch is shown.
    private(set) var client: APIClient?
    let favorites = Favorites()
    /// How much of each song that is on its way has arrived.
    private(set) var arriving: [MediaID: Double] = [:]
    @ObservationIgnored private var streamed: Set<MediaID> = []
    @ObservationIgnored private var fetching: [MediaID: Task<URL?, Never>] = [:]
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var using: WatchManifest.Direct?

    @ObservationIgnored private var removed: Set<String> = []
    @ObservationIgnored private var direct: Task<Void, Never>?
    @ObservationIgnored private let tokens = KeychainTokenStore(service: "media-server-watch")
    private nonisolated static let tokenID = UUID(uuidString: "3E0B5D1E-6D0B-4C53-9E61-7B0E1F1D2A40")!
    private nonisolated static let ownID = UUID(uuidString: "9C1B7A52-4F0E-4C7B-8B0B-5B9C1E6F2D11")!
    /// Kept until the owner deletes it, and out of backups.
    private nonisolated static let folder: URL = {
        var url = URL.applicationSupportDirectory.appending(path: "Media", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    private static let manifestFile = folder.appending(path: "manifest.json")

    private override init() {
        images = ImagePipeline(configuration: .init(memoryLimit: 16 << 20, diskLimit: 100 << 20)) { key in await WatchModel.shared.locate(key) }
        super.init()
        if let data = try? Data(contentsOf: Self.manifestFile), let saved = try? JSONDecoder().decode(WatchManifest.self, from: data) { manifest = saved }
        audio.autoplay = false
        audio.source = { [weak self] track, isRetry in
            guard let self else { return nil }
            if isSynced, let entry = manifest.entries.first(where: { $0.kind == .audio && $0.file == track.id }), installed.contains(entry.id) {
                return MediaSource(url: Self.folder.appending(path: entry.fileName))
            }
            // What failed in pieces is fetched whole.
            let failed = isRetry && streamed.contains(track.id)
            if !failed, let source = await pieces(track) {
                streamed.insert(track.id)
                return source
            }
            streamed.remove(track.id)
            return await song(track).map { MediaSource(url: $0) }
        }
        audio.artwork = { [weak self] track in
            guard let self, client != nil, let key = Art.artwork(track.cover) else { return nil }
            return try? await images.image(for: ImageRequest(key: key, pixels: CGSize(width: 300, height: 300))).cgImage
        }
        audio.onPlay = { [weak self] in self?.played($0) }
        connect()
        measure()
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // Server ------------------------------------------------------------------------------

    private nonisolated static let pages = URL.cachesDirectory.appending(path: "Pages", directoryHint: .isDirectory)

    /// Without the iPhone near, the watch takes a moment to join a network by itself.
    nonisolated static let network: URLSessionConfiguration = {
        let c = APIClient.configuration()
        c.waitsForConnectivity = true
        c.timeoutIntervalForResource = 30
        return c
    }()

    var address: URL? { connection?.baseURL }
    /// Whether what the iPhone sends belongs to the server in use. The numbers of the songs of another one mean other songs.
    var isSynced: Bool { own.map { $0.isSame(as: manifest.direct) } ?? true }

    func use(server url: URL, token: String?) {
        if let own, own.url != url { signOut() }
        tokens.setToken(token, for: Self.ownID)
        // The same one keeps what was already shown.
        setOwn(own?.url == url ? own : WatchManifest.Direct(url: url, token: nil, server: UUID()))
        connect()
        fetchDirectly()
    }
    func forgetServer() {
        signOut()
        tokens.setToken(nil, for: Self.ownID)
        setOwn(nil)
        connect()
        fetchDirectly()
    }
    /// The session of this watch isn't needed any more in the server.
    private func signOut() {
        if own != nil, let client { Task { await client.signOut() } }
    }
    private func setOwn(_ new: WatchManifest.Direct?) {
        own = new
        UserDefaults.standard.set(new.flatMap { try? JSONEncoder().encode($0) }, forKey: "ownServer")
    }
    /// The server may know where it can be reached from outside, so nobody has to write it.
    private func learnRemoteAddress(_ client: APIClient) async {
        guard own != nil, let text = try? await client.load(.system).remoteUrl, let url = try? ServerAddress.normalize(text),
              var new = own, self.client === client, url != new.url, new.others?.contains(url) != true else { return }
        new.others = [new.url, url]
        setOwn(new)
        using?.others = all(new)
        await client.add(alternative: url)
    }
    /// Its addresses, and those that the iPhone knows.
    private func all(_ server: WatchManifest.Direct) -> [URL] {
        var urls = server.others ?? [server.url]
        if server.isSame(as: manifest.direct), let other = manifest.direct { for url in other.urls where !urls.contains(url) { urls.append(url) } }
        return urls
    }
    func checkServer() async {
        guard let client else { return check = nil }
        check = "Connecting…"
        guard await client.reconnect() != nil else { return check = "It doesn't answer" }
        do {
            _ = try await client.load(.system)
            check = "Connected"
        } catch { check = WatchFailure.text(error) }
    }

    private func connect() {
        var direct = own ?? manifest.direct
        direct?.token = tokens.token(for: own == nil ? Self.tokenID : Self.ownID)
        if let own { direct?.others = all(own) }
        guard direct != using else { return }
        if let old = using, old.server != direct?.server {
            // Nothing of the other server stays.
            audio.stop()
            try? FileManager.default.removeItem(at: Self.pages)
            try? FileManager.default.removeItem(at: Self.songs)
            UserDefaults.standard.removeObject(forKey: "plays")
            Task { await images.clear() }
        }
        using = direct
        favorites.clear()
        guard let direct else {
            (client, connection) = (nil, nil)
            return
        }
        let new = Connection(baseURL: direct.url, token: direct.token)
        let client = APIClient(connection: new, alternatives: direct.others ?? [], configuration: Self.network)
        connection = new
        self.client = client
        Task {
            // The model lasts as long as the app.
            await client.onConnectionChange { new in Task { @MainActor in if self.client === client { self.connection = new } } }
            await sendPlays()
            await loadFavorites()
            await learnRemoteAddress(client)
        }
    }
    func loadFavorites() async { await favorites.load { try await fetch(.favoriteSongs) } }

    /// watchOS can't read WebP. Servers from before this send it anyway, and the pictures aren't seen.
    private static let jpeg = [URLQueryItem(name: "format", value: "jpeg")]

    private func locate(_ key: String) -> ImageLocation? {
        guard key.contains("/") else { return .file(Self.folder.appending(path: key)) }
        let parts = key.split(separator: "/")
        guard let connection, parts.count >= 2 else { return nil }
        switch parts[0] {
        case "artwork": return .remote(connection.request(connection.url("/" + key, Self.jpeg)))
        case "thumb" where parts.count >= 3: return .remote(connection.request(connection.url("/files/\(parts[1])/thumb/\(parts[2])", Self.jpeg)))
        default: return nil
        }
    }

    /// Asks the server, and keeps the answer to show it at once the next time.
    func fetch<T>(_ r: Resource<T>) async throws -> T {
        guard let client else { throw APIError.offline }
        let data = try await client.data("GET", r.path, query: r.query), file = Self.page(r.key)
        return try await Task.detached {
            let value = try APIClient.decode(T.self, data)
            try? FileManager.default.createDirectory(at: Self.pages, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return value
        }.value
    }
    func cached<T>(_ r: Resource<T>) async -> T? {
        guard client != nil else { return nil }
        let file = Self.page(r.key)
        return await Task.detached { (try? Data(contentsOf: file)).flatMap { try? APIClient.decode(T.self, $0) } }.value
    }
    private nonisolated static func page(_ key: String) -> URL {
        // FNV-1a: the address may have characters that a file can't.
        pages.appending(path: String(key.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 36))
    }

    /// Formats that a watch can receive comfortably. The server converts the others to AAC.
    private static func isSmall(_ ext: String?) -> Bool { ["mp3", "m4a", "aac"].contains(ext?.lowercased() ?? "") }
    /// The last songs played, so that they don't have to arrive again.
    private nonisolated static let songs = URL.cachesDirectory.appending(path: "Songs", directoryHint: .isDirectory)
    /// The song in pieces, which sounds at once. Older servers don't have it.
    private func pieces(_ track: Track) async -> MediaSource? {
        guard let connection, !FileManager.default.fileExists(atPath: Self.target(track).path) else { return nil }
        let url = connection.song(track.id)
        var request = connection.request(url)
        // The first time, the server has to convert it.
        request.timeoutInterval = 60
        guard let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return MediaSource(url: url, cookies: connection.cookies)
    }
    private static func target(_ track: Track) -> URL { songs.appending(path: "\(track.id).\(isSmall(track.ext) ? track.ext!.lowercased() : "m4a")") }
    /// The whole song, which is fetched before it sounds. The player of the watch often loses the connection
    /// with files that aren't in pieces, while downloads go on. The next one arrives meanwhile.
    private func song(_ track: Track) async -> URL? {
        let isSmall = Self.isSmall(track.ext), target = Self.target(track)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        // Those that were skipped would only delay this one.
        for (id, task) in fetching where id != track.id && id != audio.current?.id { task.cancel() }
        if let task = fetching[track.id], !task.isCancelled { return await task.value }
        guard let connection else { return nil }
        let request = connection.request(connection.stream(track.id, compatible: !isSmall))
        let task = Task { () -> URL? in
            // Lets it go on for a while if the wrist is lowered before it sounds.
            let hold = DispatchSemaphore(value: 0)
            ProcessInfo.processInfo.performExpiringActivity(withReason: "Song") { isExpired in if isExpired { hold.signal() } else { hold.wait() } }
            defer { hold.signal() }
            guard let file = await download(request, progress: { value in Task { @MainActor in if self.arriving[track.id] != nil { self.arriving[track.id] = value } } }) else { return nil }
            Self.trimSongs()
            try? FileManager.default.createDirectory(at: Self.songs, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            return (try? FileManager.default.moveItem(at: file, to: target)) != nil ? target : nil
        }
        fetching[track.id] = task
        arriving[track.id] = 0
        let file = await task.value
        if fetching[track.id] == task { (fetching[track.id], arriving[track.id]) = (nil, nil) }
        return file
    }
    /// Goes on where it was if the connection is lost.
    private func download(_ request: URLRequest, progress: @escaping @Sendable (Double) -> Void) async -> URL? {
        var request = request, resume: Data?
        // The server may have to convert the song first.
        request.timeoutInterval = 90
        for attempt in 0..<5 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
            guard !Task.isCancelled else { return nil }
            do {
                let delegate = ProgressDelegate(progress)
                let (file, response) = if let resume { try await URLSession.shared.download(resumeFrom: resume, delegate: delegate) } else { try await URLSession.shared.download(for: request, delegate: delegate) }
                return [200, 206].contains((response as? HTTPURLResponse)?.statusCode ?? 0) ? file : nil
            } catch { resume = (error as? URLError)?.downloadTaskResumeData }
        }
        return nil
    }
    private static func trimSongs() {
        let date = { (f: URL) in (try? f.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        let files = (try? FileManager.default.contentsOfDirectory(at: songs, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
        for file in files.sorted(by: { date($0) > date($1) }).dropFirst(40) { try? FileManager.default.removeItem(at: file) }
    }

    /// Every song in a random order. A watch doesn't need more than some thousands.
    func shuffleAll() async throws {
        var all: [Track] = [], next: String?
        repeat {
            let page = try await fetch(.tracks(cursor: next, limit: 500))
            all += page.items
            next = page.next
        } while next != nil && all.count < 5000
        if !all.isEmpty { audio.play(all, startAt: 0, shuffled: true) }
    }

    /// For the history of the server. What is heard without a connection waits for the next time.
    private func played(_ track: Track) {
        guard !track.isLive else { return }
        var waiting = UserDefaults.standard.dictionary(forKey: "plays") as? [String: Double] ?? [:]
        waiting["\(track.id) \(UUID().uuidString)"] = Date.now.timeIntervalSince1970
        if waiting.count <= 1000 { UserDefaults.standard.set(waiting, forKey: "plays") }
        Task { await sendPlays() }
    }
    private func sendPlays() async {
        let waiting = UserDefaults.standard.dictionary(forKey: "plays") as? [String: Double] ?? [:]
        guard let client, !waiting.isEmpty else { return }
        let plays = waiting.compactMap { key, at in key.split(separator: " ").first.flatMap { MediaID($0) }.map { APIClient.Play(id: $0, at: Date(timeIntervalSince1970: at)) } }
        do { try await client.addPlays(plays) } catch let error as APIError where error.status == 404 {
            // An older server doesn't have a history.
        } catch { return }
        let left = (UserDefaults.standard.dictionary(forKey: "plays") as? [String: Double] ?? [:]).filter { waiting[$0.key] == nil }
        UserDefaults.standard.set(left, forKey: "plays")
    }

    /// Opens a video made small by the server.
    func video(_ info: Playback, tracksProgress: Bool, isPortrait: Bool) -> VideoSession {
        audio.pause()
        return VideoSession(info, environment: .init(
            client: client, connection: connection, local: { _ in nil },
            subtitles: { [weak self] file, track in
                guard let client = self?.client else { throw APIError.offline }
                return try await client.subtitles(file, track: track)
            },
            report: { [weak self] info, position in
                guard tracksProgress, let client = self?.client else { return }
                Task { try? await client.reportProgress(info.id, positionMs: position, durationMs: info.durationMs) }
            },
            // The screen is at most 422 pixels wide.
            height: isPortrait ? 480 : 240), startAt: tracksProgress ? nil : 0)
    }

    // Kept on the watch ----------------------------------------------------------------

    private var entries: [WatchEntry] { isSynced ? manifest.entries : [] }
    var collections: [WatchCollection] { isSynced ? manifest.collections : [] }
    var songs: [WatchEntry] { entries.filter { $0.kind == .audio && installed.contains($0.id) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
    var photos: [WatchEntry] { entries.filter { $0.kind == .photo && installed.contains($0.id) }.sorted { $0.file > $1.file } }
    var waiting: [WatchEntry] { entries.filter { !installed.contains($0.id) }.sorted { $0.title < $1.title } }
    func tracks(of collection: WatchCollection) -> [Track] {
        let byID = Dictionary(songs.compactMap { e in e.track.map { ($0.id, $0) } }) { a, _ in a }
        return collection.tracks.compactMap { byID[$0] }
    }
    func size(of entry: WatchEntry) -> Int64 {
        Int64((try? Self.folder.appending(path: entry.fileName).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func measure() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let names = Set(files.map(\.lastPathComponent))
        installed = Set(manifest.entries.filter { names.contains($0.fileName) }.map(\.id))
        used = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        free = (try? FileManager.default.attributesOfFileSystem(forPath: Self.folder.path)[.systemFreeSize] as? Int64) ?? 0
    }

    func delete(_ entries: [WatchEntry]) {
        for e in entries {
            if audio.current?.id == e.file, e.kind == .audio { audio.stop() }
            try? FileManager.default.removeItem(at: Self.folder.appending(path: e.fileName))
            removed.insert(e.id)
        }
        let ids = Set(entries.map(\.id))
        manifest.entries.removeAll { ids.contains($0.id) }
        save()
        measure()
        report()
    }

    private func save() {
        var copy = manifest
        // The session belongs in the Keychain, not in a file.
        copy.direct?.token = nil
        try? JSONEncoder().encode(copy).write(to: Self.manifestFile, options: .atomic)
    }

    private func apply(_ new: WatchManifest) {
        guard new.version > manifest.version || manifest.entries.isEmpty else { return }
        tokens.setToken(new.direct?.token, for: Self.tokenID)
        var next = new
        next.direct?.token = nil
        // Not yet known by the iPhone.
        removed.formIntersection(new.entries.map(\.id))
        next.entries.removeAll { removed.contains($0.id) }
        let names = Set(next.entries.map(\.fileName))
        for old in manifest.entries where !names.contains(old.fileName) {
            // A song may change its extension once converted.
            if audio.current?.id == old.file, !next.entries.contains(where: { $0.id == old.id }) { audio.stop() }
            try? FileManager.default.removeItem(at: Self.folder.appending(path: old.fileName))
        }
        manifest = next
        save()
        connect()
        measure()
        report()
        fetchDirectly()
    }

    private func arrived(_ entry: WatchEntry) {
        if let i = manifest.entries.firstIndex(where: { $0.id == entry.id }) { manifest.entries[i] = entry } else { manifest.entries.append(entry) }
        downloading[entry.id] = nil
        save()
        measure()
        report()
    }

    private func report() {
        guard WCSession.default.activationState == .activated else { return }
        let r = WatchReport(installed: installed.sorted(), used: used, free: free, removed: removed.sorted())
        try? WCSession.default.updateApplicationContext(WatchMessage.pack(WatchMessage.report, r))
    }

    // Straight from the server --------------------------------------------------------------

    /// Fetches what is missing over Wi-Fi. Whatever fails still comes from the iPhone.
    private func fetchDirectly() {
        direct?.cancel()
        guard let client, !waiting.isEmpty else { return }
        direct = Task { [weak self] in
            guard let self, await client.reconnect() != nil else { return }
            let connection = await client.connection
            for entry in waiting {
                guard !Task.isCancelled else { return }
                let url = entry.kind == .photo ? connection.url("/files/\(entry.file)/thumb/md", Self.jpeg) : connection.stream(entry.file, compatible: !Self.isSmall(entry.track?.ext))
                downloading[entry.id] = 0
                defer { downloading[entry.id] = nil }
                guard let (file, response) = try? await URLSession.shared.download(for: connection.request(url), delegate: ProgressDelegate { value in
                    Task { @MainActor in if self.downloading[entry.id] != nil { self.downloading[entry.id] = value } }
                }), (response as? HTTPURLResponse)?.statusCode == 200, entry.kind != .photo || response.mimeType == "image/jpeg", manifest.entries.contains(where: { $0.id == entry.id }), !installed.contains(entry.id) else { continue }
                var final = entry
                if let track = entry.track {
                    final = WatchEntry(track: track, ext: Self.isSmall(track.ext) ? track.ext!.lowercased() : "m4a")
                }
                let target = Self.folder.appending(path: final.fileName)
                try? FileManager.default.removeItem(at: target)
                if (try? FileManager.default.moveItem(at: file, to: target)) != nil { arrived(final) }
            }
        }
    }

    // iPhone player ----------------------------------------------------------------------------

    func send(_ command: RemoteCommand) {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        if case .volume(let v) = command { remote?.volume = v }
        if command == .toggle { remote?.isPlaying.toggle() }
        WCSession.default.sendMessage(WatchMessage.pack(WatchMessage.command, command), replyHandler: nil, errorHandler: nil)
    }
    private func received(_ state: RemoteState) {
        if state.artwork != nil { remoteArtwork = state.artwork } else if state.track != remote?.track { remoteArtwork = nil }
        remote = state
    }
}

/// The methods for downloads aren't called when waiting for them with `await`.
private final class ProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let action: @Sendable (Double) -> Void
    /// Only written when the task is made, before it starts.
    private nonisolated(unsafe) var observation: NSKeyValueObservation?
    init(_ action: @escaping @Sendable (Double) -> Void) { self.action = action }
    nonisolated func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [action] p, _ in action(p.fractionCompleted) }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        let saved = WatchMessage.unpack(WatchManifest.self, WatchMessage.manifest, session.receivedApplicationContext), reachable = session.isReachable
        Task { @MainActor in
            isReachable = reachable
            if let saved { apply(saved) }
            report()
            send(.refresh)
        }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            isReachable = reachable
            if reachable { send(.refresh) }
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let new = WatchMessage.unpack(WatchManifest.self, WatchMessage.manifest, context) else { return }
        Task { @MainActor in apply(new) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let state = WatchMessage.unpack(RemoteState.self, WatchMessage.state, message) else { return }
        Task { @MainActor in received(state) }
    }
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file disappears when this method returns.
        if file.metadata?[WatchMessage.manifest] != nil {
            guard let data = try? Data(contentsOf: file.fileURL), let new = try? JSONDecoder().decode(WatchManifest.self, from: data) else { return }
            Task { @MainActor in apply(new) }
            return
        }
        guard let entry = file.metadata.flatMap({ WatchMessage.unpack(WatchEntry.self, WatchMessage.entry, $0) }),
              entry.fileName == URL(fileURLWithPath: entry.fileName).lastPathComponent else { return }
        let target = Self.folder.appending(path: entry.fileName)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: file.fileURL, to: target)) != nil else { return }
        Task { @MainActor in arrived(entry) }
    }
}
