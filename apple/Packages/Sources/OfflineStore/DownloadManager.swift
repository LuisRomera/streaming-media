import APIClient
import CoreModels
import Foundation
import Observation

/// Progress of one item, apart from the list so that a change only redraws its own row.
@MainActor @Observable
public final class DownloadProgress {
    public var fraction: Double
    public var received: Int64
    init(_ item: DownloadItem) {
        fraction = item.fraction
        received = item.received
    }
}

@MainActor @Observable
public final class DownloadManager {
    public enum Failure: LocalizedError {
        case unsupported, overLimit(Int64), noSpace, offline
        public var errorDescription: String? {
            switch self {
            case .unsupported: "Apple TV can't keep downloads."
            case .overLimit(let limit): "This would exceed your download limit of \(Formatting.bytes(limit)). Change it in Settings › Storage."
            case .noSpace: "There isn't enough free space on this device."
            case .offline: "Connect to your server to download."
            }
        }
    }

    public static var isSupported: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    public private(set) var items: [String: DownloadItem] = [:]
    public private(set) var groups: [DownloadGroup] = []
    /// A conversion needs the app to stay awake.
    public private(set) var isConverting = false

    public var wifiOnly: Bool { didSet { defaults.set(wifiOnly, forKey: "downloadsWifiOnly") } }
    /// 0 means no limit.
    public var limit: Int64 { didSet { defaults.set(limit, forKey: "downloadsLimit") } }

    @ObservationIgnored public let root: URL
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let delegate: DownloadSession
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var progress: [String: DownloadProgress] = [:]
    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var server: UUID?
    @ObservationIgnored private var conversion: (id: String, task: Task<Void, Never>)?
    @ObservationIgnored private var sidecarFiles: [String: String] = [:]
    @ObservationIgnored private var onIdle: [() -> Void] = []
    @ObservationIgnored private var loaded: Task<Void, Never>?
    @ObservationIgnored private let player = "offline-" + UUID().uuidString.prefix(8)

    public static let sessionIdentifier = (Bundle.main.bundleIdentifier ?? "media") + ".downloads"

    public init(store: LibraryStore, root: URL? = nil, defaults: UserDefaults = .standard, background: Bool = true) {
        self.store = store
        self.defaults = defaults
        self.root = root ?? URL.applicationSupportDirectory.appending(path: "Downloads")
        wifiOnly = defaults.object(forKey: "downloadsWifiOnly") as? Bool ?? true
        limit = defaults.object(forKey: "downloadsLimit") as? Int64 ?? 0
        delegate = DownloadSession(root: self.root)
        let configuration: URLSessionConfiguration
        if background, Self.isSupported {
            configuration = .background(withIdentifier: Self.sessionIdentifier)
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
        } else {
            configuration = .default
        }
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        prepareRoot()
        let events = delegate.events
        loaded = Task { [weak self] in await self?.load() }
        Task { [weak self] in
            await self?.loaded?.value
            for await event in events { await self?.handle(event) }
        }
    }

    /// Media can be downloaded again, so it doesn't belong in backups.
    private func prepareRoot() {
        guard Self.isSupported else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func load() async {
        var all = await store.downloads()
        let running = Set(await session.allTasks.compactMap { DownloadSession.tag($0)?.id })
        for i in all.indices {
            let exists = FileManager.default.fileExists(atPath: root.appending(path: all[i].path).path)
            if all[i].state == .finished, !exists {
                all[i].state = .failed
                all[i].failure = "The file is missing."
            } else if all[i].state.isActive, !running.contains(all[i].id), !all[i].converted {
                // Finished or lost while the app was closed and its events didn't arrive.
                all[i].state = .paused
            } else if all[i].state == .downloading, all[i].converted {
                all[i].state = .queued
            }
        }
        items = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for item in all { index(item) }
        groups = await store.groups()
        convertNext()
    }
    public func ready() async { await loaded?.value }

    /// Two servers may use the same names, so keys include the server.
    private func index(_ item: DownloadItem) {
        for (key, path) in item.sidecars { sidecarFiles["\(item.server.uuidString)/\(key)"] = path }
    }

    /// Server that new downloads come from.
    public func use(client: APIClient?, connection: Connection?, server: UUID?) {
        self.client = client
        self.connection = connection
        self.server = server
        convertNext()
    }
    /// Continues what the network interrupted, for example after coming home.
    public func resumeInterrupted() {
        for item in items.values where item.state == .failed && item.failure == Self.interrupted { resume(item.id) }
    }
    private static let interrupted = "Interrupted. It continues when the server can be reached."

    // Queries ---------------------------------------------------------------------

    public func item(_ file: MediaID, server: UUID? = nil) -> DownloadItem? {
        (server ?? self.server).flatMap { items[DownloadItem.id(server: $0, file: file)] }
    }
    public func isDownloaded(_ file: MediaID) -> Bool { item(file)?.state == .finished }
    public func localURL(_ file: MediaID) -> URL? {
        guard let item = item(file), item.state == .finished else { return nil }
        return root.appending(path: item.path)
    }
    /// Saved artwork or subtitles by key.
    public func sidecar(_ key: String) -> URL? {
        server.flatMap { sidecarFiles["\($0.uuidString)/\(key)"] }.map { root.appending(path: $0) }
    }
    public static func subtitleKey(_ file: MediaID, _ track: String) -> String { "subtitles/\(file)/\(track)" }

    public func progress(of id: String) -> DownloadProgress {
        if let p = progress[id] { return p }
        let p = DownloadProgress(items[id] ?? DownloadItem(server: UUID(), file: 0, kind: .photo, title: "", subtitle: "", artwork: nil, expected: 0, ext: "", payload: Data()))
        progress[id] = p
        return p
    }
    public func items(in group: DownloadGroup) -> [DownloadItem] {
        group.files.compactMap { items[DownloadItem.id(server: group.server, file: $0)] }
    }
    public var usage: StorageUsage {
        var u = StorageUsage()
        for item in items.values {
            let bytes = item.received
            switch item.kind { case .video: u.video += bytes; case .audio: u.audio += bytes; case .photo: u.photo += bytes }
        }
        return u
    }

    // Commands ---------------------------------------------------------------------

    public func add(_ new: [DownloadItem], group: DownloadGroup?) async throws {
        guard Self.isSupported else { throw Failure.unsupported }
        guard let connection, let client else { throw Failure.offline }
        await ready()
        let fresh = new.filter { items[$0.id] == nil }
        let needed = fresh.reduce(0) { $0 + $1.expected }
        if limit > 0, items.values.reduce(needed, { $0 + max($1.expected, $1.received) }) > limit { throw Failure.overLimit(limit) }
        if let free = Self.freeSpace(root), needed > free - (200 << 20) { throw Failure.noSpace }
        for item in fresh { items[item.id] = item }
        await store.save(fresh)
        if var group {
            if let old = groups.firstIndex(where: { $0.id == group.id }) {
                group.added = groups[old].added
                groups[old] = group
            } else { groups.insert(group, at: 0) }
            await store.save(group)
        }
        for item in fresh where !item.converted { start(item, connection) }
        convertNext()
        for item in fresh { await saveSidecars(item, client) }
        // Tapping "download" again retries what failed.
        for item in new { if let old = items[item.id], old.state == .failed || old.state == .paused { resume(old.id) } }
    }

    public static func freeSpace(_ url: URL) -> Int64? {
        #if os(tvOS) || os(watchOS)
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
        #else
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #endif
    }

    private func request(_ item: DownloadItem, _ connection: Connection) -> URLRequest {
        let compatible = item.kind == .audio && !AudioFormat.isNative(item.decoded(Track.self)?.ext)
        var r = connection.request(connection.stream(item.file, compatible: compatible))
        r.allowsExpensiveNetworkAccess = !wifiOnly
        r.allowsConstrainedNetworkAccess = !wifiOnly
        r.allowsCellularAccess = !wifiOnly
        return r
    }

    private func start(_ item: DownloadItem, _ connection: Connection, resume: Data? = nil) {
        let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request(item, connection))
        task.taskDescription = (try? JSONEncoder().encode(DownloadSession.Tag(id: item.id, path: item.path))).map { String(decoding: $0, as: UTF8.self) }
        task.countOfBytesClientExpectsToReceive = item.expected > 0 ? item.expected : NSURLSessionTransferSizeUnknown
        task.resume()
    }

    /// The server has new details and thumbnails for a file.
    public func refresh(_ file: MediaID, payload: Data) async {
        guard var item = item(file), let client else { return }
        item.payload = payload
        for (key, path) in item.sidecars where key.hasPrefix("thumb/\(file)/") {
            try? FileManager.default.removeItem(at: root.appending(path: path))
            item.sidecars[key] = nil
            sidecarFiles["\(item.server.uuidString)/\(key)"] = nil
        }
        items[item.id] = item
        await store.save([item])
        await saveSidecars(item, client)
    }

    /// Artwork and subtitles, so that nothing is missing without the server.
    private func saveSidecars(_ item: DownloadItem, _ client: APIClient) async {
        var wanted: [(key: String, path: String, target: String, query: [URLQueryItem])] = []
        let shared = "\(item.server.uuidString)/artwork"
        var keys = [item.artwork].compactMap(\.self)
        if item.kind == .photo { keys += ["thumb/\(item.file)/sm", "thumb/\(item.file)/lg"] }
        for key in keys {
            let parts = key.split(separator: "/")
            let path = parts.first == "thumb" && parts.count == 3 ? "/files/\(parts[1])/thumb/\(parts[2])" : "/" + key
            wanted.append((key, path, "\(shared)/" + key.replacingOccurrences(of: "/", with: "_"), []))
        }
        if item.kind == .video, let info = item.decoded(Playback.self) {
            for s in info.subtitles where !s.burn {
                wanted.append((Self.subtitleKey(item.file, s.track), "/files/\(item.file)/subtitles/\(s.track)", "\(item.folder)/subtitles-\(s.track).vtt", []))
            }
        }
        var saved: [String: String] = [:]
        for w in wanted {
            let target = root.appending(path: w.target)
            if !FileManager.default.fileExists(atPath: target.path) {
                guard let data = try? await client.data("GET", w.path, query: w.query, timeout: 60) else { continue }
                try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard (try? data.write(to: target, options: .atomic)) != nil else { continue }
            }
            saved[w.key] = w.target
        }
        guard var current = items[item.id], !saved.isEmpty else { return }
        current.sidecars.merge(saved) { $1 }
        items[item.id] = current
        index(current)
        await store.save([current])
    }

    @discardableResult
    private func apply(_ event: DownloadState.Event, to id: String, _ change: (inout DownloadItem) -> Void = { _ in }) -> Bool {
        guard var item = items[id], let next = item.state.applying(event) else { return false }
        item.state = next
        change(&item)
        items[id] = item
        let saved = item
        Task { await store.save([saved]) }
        return true
    }

    private func handle(_ event: DownloadSession.Event) async {
        switch event {
        case .progress(let id, let received, let expected):
            guard let item = items[id] else { return }
            if item.state == .queued { apply(.start, to: id) }
            let total = expected > 0 ? expected : item.expected
            let p = progress(of: id)
            p.received = received
            p.fraction = total > 0 ? min(1, Double(received) / Double(total)) : 0
        case .finished(let id, let bytes):
            let done = apply(.finish, to: id) {
                $0.received = bytes
                $0.expected = bytes
                $0.failure = nil
            }
            if done { progress(of: id).fraction = 1 } else if items[id] == nil {
                // Deleted while its last bytes were arriving.
                try? FileManager.default.removeItem(at: root.appending(path: id))
            }
        case .failed(let id, let message, let resume, let transient):
            await store.setResumeData(resume, for: id)
            apply(.fail, to: id) { $0.failure = transient && resume != nil ? Self.interrupted : message }
        case .idle:
            onIdle.forEach { $0() }
            onIdle = []
        }
    }
    /// The system relaunched the app to deliver finished downloads.
    public func whenIdle(_ completion: @escaping () -> Void) { onIdle.append(completion) }

    public func pause(_ id: String) {
        guard let item = items[id], item.state.isActive else { return }
        let received = progress(of: id).received
        apply(.pause, to: id) { $0.received = received }
        if item.converted {
            if conversion?.id == id { conversion?.task.cancel() }
            return
        }
        Task {
            guard let task = await task(id) else { return }
            let data = await task.cancelByProducingResumeData()
            // Resumed again in the meantime.
            if items[id]?.state == .paused { await store.setResumeData(data, for: id) }
        }
    }
    private func task(_ id: String) async -> URLSessionDownloadTask? {
        await session.allTasks.first { DownloadSession.tag($0)?.id == id } as? URLSessionDownloadTask
    }

    public func resume(_ id: String) {
        guard let connection, apply(.resume, to: id, { $0.failure = nil }), let item = items[id] else { return }
        if item.converted { return convertNext() }
        Task { start(item, connection, resume: await store.takeResumeData(for: id)) }
    }

    public func remove(_ ids: [String]) async {
        let gone = ids.compactMap { items.removeValue(forKey: $0) }
        guard !gone.isEmpty else { return }
        for id in ids {
            progress[id] = nil
            if conversion?.id == id { conversion?.task.cancel() }
        }
        let set = Set(ids)
        for task in await session.allTasks { if let tag = DownloadSession.tag(task), set.contains(tag.id) { task.cancel() } }
        // Artwork may be shared with other items.
        sidecarFiles = [:]
        items.values.forEach(index)
        let used = Set(sidecarFiles.values)
        let paths = gone.map(\.folder) + gone.flatMap(\.sidecars.values).filter { !used.contains($0) }
        let root = root
        await Task.detached(priority: .utility) {
            for p in paths { try? FileManager.default.removeItem(at: root.appending(path: p)) }
        }.value
        await store.deleteDownloads(ids)
        let files = Set(items.values.map(\.id))
        for g in groups where !g.files.contains(where: { files.contains(DownloadItem.id(server: g.server, file: $0)) }) {
            groups.removeAll { $0.id == g.id }
            await store.deleteGroup(g.id)
        }
        convertNext()
    }

    /// Deletes a group and the files that no other group needs.
    public func remove(_ group: DownloadGroup) async {
        groups.removeAll { $0.id == group.id }
        await store.deleteGroup(group.id)
        let kept = Set(groups.filter { $0.server == group.server }.flatMap(\.files))
        await remove(group.files.filter { !kept.contains($0) }.map { DownloadItem.id(server: group.server, file: $0) })
    }
    public func removeAll() async { await remove(Array(items.keys)) }
    public func removeAll(server: UUID) async { await remove(items.values.filter { $0.server == server }.map(\.id)) }

    // Conversions ---------------------------------------------------------------------

    /// One at a time: the server limits how many it runs.
    private func convertNext() {
        guard conversion == nil, let client, let server else { return }
        let waiting = items.values.filter { $0.converted && $0.state == .queued && $0.server == server }
        guard let item = waiting.min(by: { $0.added < $1.added }) else {
            isConverting = false
            return
        }
        isConverting = true
        apply(.start, to: item.id)
        let (id, folder, player) = (item.id, root.appending(path: item.path), player)
        let duration = Double(item.decoded(Playback.self)?.durationMs ?? 0) / 1000
        let task = Task { [weak self] in
            do {
                try await HLSArchive.save(file: item.file, duration: duration, client: client, folder: folder, player: player) { fraction, bytes in
                    Task { @MainActor in
                        let p = self?.progress(of: id)
                        p?.fraction = fraction
                        p?.received = bytes
                    }
                }
                let bytes = HLSArchive.folderSize(folder)
                self?.apply(.finish, to: id) {
                    $0.received = bytes
                    $0.expected = bytes
                }
                self?.progress(of: id).fraction = 1
            } catch is CancellationError {
            } catch {
                let text = (error as? APIError) == .offline ? Self.interrupted : error.localizedDescription
                self?.apply(.fail, to: id) { $0.failure = text }
            }
            self?.conversion = nil
            self?.convertNext()
        }
        conversion = (id, task)
    }
}
