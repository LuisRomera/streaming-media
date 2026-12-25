import APIClient
import CoreModels
import Foundation
import ImagePipeline
import MediaEngine
import Observation
import OfflineStore
import WatchConnectivity

/// Prepares songs and photos for the Apple Watch, sends them and lets the watch control the player.
///
/// The iPhone decides what the watch should have (the manifest) and the watch answers with what it
/// really has (the report), so interrupted transfers are noticed and repeated.
@Observable
final class WatchLink: NSObject {
    private(set) var items: [String: WatchItem] = [:]
    private(set) var collections: [WatchCollection] = []
    private(set) var isPaired = false
    private(set) var isInstalled = false
    private(set) var isReachable = false
    private(set) var report: WatchReport?
    private(set) var progress: [String: Double] = [:]
    /// Lets the watch show and play everything on the server by itself.
    var allowsDirect: Bool {
        didSet {
            UserDefaults.standard.set(allowsDirect, forKey: "watchDirect")
            sendManifest()
        }
    }

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var observations: [String: NSKeyValueObservation] = [:]
    /// When each file reached the watch, which may take a moment to report it.
    @ObservationIgnored private var delivered: [String: Date] = [:]
    @ObservationIgnored private var sentArtwork: MediaID?
    @ObservationIgnored private let folder = URL.cachesDirectory.appending(path: "WatchOutbox")

    init(app: AppModel) {
        self.app = app
        allowsDirect = UserDefaults.standard.object(forKey: "watchDirect") as? Bool ?? true
        super.init()
        collections = UserDefaults.standard.data(forKey: "watchCollections").flatMap { try? JSONDecoder().decode([WatchCollection].self, from: $0) } ?? []
    }

    var isAvailable: Bool { isPaired && isInstalled }
    var isBusy: Bool { items.values.contains { $0.state == .preparing } }
    var queue: [WatchItem] { items.values.filter { $0.state != .synced }.sorted { $0.id < $1.id } }
    var synced: [WatchItem] { items.values.filter { $0.state == .synced }.sorted { $0.entry.title.localizedStandardCompare($1.entry.title) == .orderedAscending } }
    var pendingBytes: Int64 { queue.reduce(0) { $0 + $1.bytes } }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        Task {
            for item in await app.store.watchItems() where items[item.id] == nil { items[item.id] = item }
            work()
        }
        observePlayer()
        observeServer()
    }

    // Choosing -------------------------------------------------------------------------

    func send(tracks: [Track], collection: WatchCollection?) {
        guard isAvailable else { return explain() }
        var new: [WatchItem] = []
        for t in tracks where items["audio-\(t.id)"] == nil || items["audio-\(t.id)"]?.state == .failed {
            // Most songs end up near 160 kbps. The real size replaces it once the file exists.
            new.append(WatchItem(entry: WatchEntry(track: t, ext: "m4a"), bytes: t.durationMs * 160 / 8))
        }
        if let collection {
            collections.removeAll { $0.id == collection.id }
            collections.append(collection)
            saveCollections()
        }
        add(new, "Sending \(Formatting.count(Int64(tracks.count), "song")) to Apple Watch")
    }
    /// Only small versions are sent: they are for a tiny screen.
    func send(photos ids: [MediaID]) {
        guard isAvailable else { return explain() }
        let batch = ids.prefix(100)
        add(batch.filter { items["photo-\($0)"]?.state != .synced }.map { WatchItem(entry: WatchEntry(photo: $0, title: "Photo"), bytes: 60_000) },
            ids.count > 100 ? "Sending the first 100 photos to Apple Watch" : "Sending \(Formatting.count(Int64(batch.count), "photo")) to Apple Watch")
    }
    private func add(_ new: [WatchItem], _ message: String) {
        for i in new { items[i.id] = i }
        app.toast = Toast(message: message, symbol: "applewatch")
        save(new)
        sendManifest()
        work()
    }
    private func explain() {
        app.toast = Toast(message: isPaired ? "Install the app on your Apple Watch first." : "Pair an Apple Watch with this iPhone first.", symbol: "applewatch.slash", isError: true)
    }
    func retry(_ item: WatchItem) {
        update(item.id) { $0.state = .preparing; $0.failure = nil }
        work()
    }
    func remove(_ ids: [String]) {
        for t in WCSession.default.outstandingFileTransfers where ids.contains(Self.entry(t.file.metadata)?.id ?? "") { t.cancel() }
        for id in ids {
            items[id] = nil
            progress[id] = nil
            observations[id] = nil
        }
        // A list without songs is of no use.
        collections.removeAll { c in !c.tracks.contains { items["audio-\($0)"] != nil } }
        saveCollections()
        Task { await app.store.deleteWatchItems(ids) }
        sendManifest()
    }
    func remove(_ collection: WatchCollection) {
        collections.removeAll { $0.id == collection.id }
        let kept = Set(collections.flatMap(\.tracks))
        saveCollections()
        remove(collection.tracks.filter { !kept.contains($0) }.map { "audio-\($0)" })
    }

    private func update(_ id: String, _ change: (inout WatchItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        guard item != items[id] else { return }
        items[id] = item
        save([item])
    }
    private func save(_ changed: [WatchItem]) { Task { await app.store.save(changed) } }
    private func saveCollections() { UserDefaults.standard.set(try? JSONEncoder().encode(collections), forKey: "watchCollections") }

    // Preparing and sending ---------------------------------------------------------------

    /// Prepares one file at a time: converting is expensive.
    private func work() {
        guard worker == nil, WCSession.default.activationState == .activated, isAvailable else { return }
        worker = Task {
            while let item = queue.first(where: { $0.state == .preparing }) {
                do {
                    let (file, entry) = try await prepare(item.entry)
                    guard items[item.id] != nil else { continue }
                    let bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    update(item.id) { $0.state = .transferring; $0.bytes = bytes; $0.entry = entry }
                    let transfer = WCSession.default.transferFile(file, metadata: WatchMessage.pack(WatchMessage.entry, entry))
                    follow(transfer, item.id)
                } catch { update(item.id) { $0.state = .failed; $0.failure = error.localizedDescription } }
            }
            worker = nil
            sendManifest()
        }
    }
    private func follow(_ transfer: WCSessionFileTransfer, _ id: String) {
        observations[id] = transfer.progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] p, _ in
            let value = p.fractionCompleted
            Task { @MainActor in self?.progress[id] = value }
        }
    }

    private func prepare(_ entry: WatchEntry) async throws -> (URL, WatchEntry) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if entry.kind == .photo {
            let request = ImageRequest(key: Art.thumb(entry.file, .medium)!, pixels: CGSize(width: 400, height: 400))
            let image = try await app.images.image(for: request).cgImage
            let target = folder.appending(path: entry.fileName)
            guard let data = await Task.detached(priority: .utility, operation: { JPEG.encode(image) }).value else { throw ImageError.unreadable }
            try data.write(to: target)
            return (target, entry)
        }
        guard let track = entry.track else { throw APIError.badResponse("missing song") }
        var source = app.downloads.localURL(track.id), temporary: URL?, ext = track.ext
        if source == nil {
            guard let connection = app.connection, !app.isOffline else { throw APIError.offline }
            let compatible = !AudioFormat.isNative(track.ext)
            if compatible { ext = "m4a" }
            let (file, response) = try await URLSession.shared.download(for: connection.request(connection.stream(track.id, compatible: compatible)))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.server(status: (response as? HTTPURLResponse)?.statusCode ?? 0, message: "The song couldn't be downloaded.") }
            // AVFoundation needs the extension.
            let named = folder.appending(path: "source-\(track.id).\(ext ?? "m4a")")
            try? FileManager.default.removeItem(at: named)
            try FileManager.default.moveItem(at: file, to: named)
            (source, temporary) = (named, named)
        } else { ext = source?.pathExtension }
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        guard let source else { throw APIError.offline }
        let bytes = Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let plan = WatchTransferPlan.make(ext: ext, bytes: bytes, durationMs: track.durationMs)
        let final = WatchEntry(track: track, ext: plan.fileExtension), target = folder.appending(path: final.fileName)
        try? FileManager.default.removeItem(at: target)
        switch plan {
        case .original: try FileManager.default.copyItem(at: source, to: target)
        case .convert(let kbps): try await AudioConverter.convertToAAC(source, to: target, kbps: kbps)
        }
        return (target, final)
    }

    private func sendManifest() {
        let session = WCSession.default
        guard session.activationState == .activated, isAvailable else { return }
        let direct = allowsDirect ? app.connection.map { WatchManifest.Direct(url: $0.baseURL, token: $0.token, others: app.servers.active?.urls, server: app.serverID) } : nil
        let manifest = WatchManifest(entries: items.values.map(\.entry), collections: collections, direct: direct)
        let message = WatchMessage.pack(WatchMessage.manifest, manifest)
        // The context is limited to 64 KB; a long list goes as a file.
        if let data = message[WatchMessage.manifest] as? Data, data.count > 55_000 {
            let file = folder.appending(path: "manifest-\(UUID().uuidString).json")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? data.write(to: file)) != nil { session.transferFile(file, metadata: [WatchMessage.manifest: true]) }
        } else { try? session.updateApplicationContext(message) }
    }

    /// The watch follows the server and the session of the iPhone.
    private func observeServer() {
        withObservationTracking {
            _ = app.connection
            _ = app.servers.active?.urls
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sendManifest()
                self?.observeServer()
            }
        }
    }

    private func received(_ new: WatchReport) {
        report = new
        if !new.removed.isEmpty { remove(new.removed) }
        let installed = Set(new.installed), moving = Set(WCSession.default.outstandingFileTransfers.compactMap { Self.entry($0.file.metadata)?.id })
        for item in items.values {
            if installed.contains(item.id) {
                update(item.id) { $0.state = .synced; $0.failure = nil }
                progress[item.id] = nil
                observations[item.id] = nil
            } else if item.state == .synced || (item.state == .transferring && !moving.contains(item.id) && Date.now.timeIntervalSince(delivered[item.id] ?? .distantPast) > 600) {
                // Deleted by the system or lost on the way.
                update(item.id) { $0.state = .preparing }
            }
        }
        work()
    }

    // Remote control ---------------------------------------------------------------------------

    private func perform(_ command: RemoteCommand) {
        switch command {
        case .refresh: sentArtwork = nil
        case .toggle: app.audio.toggle()
        case .next: app.audio.next()
        case .previous: app.audio.previous()
        case .volume(let v): app.audio.volume = min(1, max(0, v))
        }
        Task { await sendState() }
    }
    private func observePlayer() {
        withObservationTracking {
            _ = app.audio.current?.id
            _ = app.audio.isPlaying
            _ = app.audio.liveTitle
        } onChange: { [weak self] in
            Task { @MainActor in
                await self?.sendState()
                self?.observePlayer()
            }
        }
    }
    private func sendState() async {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        let audio = app.audio
        var state = RemoteState(title: audio.current?.title ?? "Not Playing", artist: audio.detail, isPlaying: audio.isPlaying,
                                elapsed: audio.clock.elapsed, duration: audio.clock.duration, volume: audio.volume, track: audio.current?.id ?? 0)
        if let track = audio.current, sentArtwork != track.id, let key = Art.artwork(track.cover) {
            sentArtwork = track.id
            if let image = try? await app.images.image(for: ImageRequest(key: key, pixels: CGSize(width: 240, height: 240))).cgImage {
                state.artwork = await Task.detached { JPEG.encode(image, quality: 0.6) }.value
            }
        }
        WCSession.default.sendMessage(WatchMessage.pack(WatchMessage.state, state), replyHandler: nil, errorHandler: nil)
    }

    private func refreshStatus() {
        let s = WCSession.default
        (isPaired, isInstalled, isReachable) = (s.isPaired, s.isWatchAppInstalled, s.isReachable)
        if isAvailable {
            sendManifest()
            work()
        }
        if isReachable {
            sentArtwork = nil
            Task { await sendState() }
        }
    }
    private nonisolated static func entry(_ metadata: [String: Any]?) -> WatchEntry? { metadata.flatMap { WatchMessage.unpack(WatchEntry.self, WatchMessage.entry, $0) } }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        let report = WatchMessage.unpack(WatchReport.self, WatchMessage.report, session.receivedApplicationContext)
        Task { @MainActor in
            refreshStatus()
            if let report { received(report) }
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// The person switched to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in refreshStatus() } }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { Task { @MainActor in refreshStatus() } }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let report = WatchMessage.unpack(WatchReport.self, WatchMessage.report, context) else { return }
        Task { @MainActor in received(report) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let command = WatchMessage.unpack(RemoteCommand.self, WatchMessage.command, message) else { return }
        Task { @MainActor in perform(command) }
    }
    nonisolated func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: (any Error)?) {
        let entry = Self.entry(transfer.file.metadata), url = transfer.file.fileURL, message = error?.localizedDescription
        try? FileManager.default.removeItem(at: url)
        guard let entry else { return }
        Task { @MainActor in
            if let message { update(entry.id) { $0.state = .failed; $0.failure = message } } else { delivered[entry.id] = .now }
        }
    }
}
