import APIClient
import CoreModels
import Foundation
import ImagePipeline
import MediaEngine
import Observation
import ServerConfig
import WatchConnectivity

/// Songs and photos on the watch, and the link with the iPhone.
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

    @ObservationIgnored private var removed: Set<String> = []
    @ObservationIgnored private var direct: Task<Void, Never>?
    @ObservationIgnored private let tokens = KeychainTokenStore(service: "media-server-watch")
    private nonisolated static let tokenID = UUID(uuidString: "3E0B5D1E-6D0B-4C53-9E61-7B0E1F1D2A40")!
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
        images = ImagePipeline(configuration: .init(memoryLimit: 12 << 20, diskLimit: 10 << 20)) { key in
            .file(WatchModel.folder.appending(path: key))
        }
        super.init()
        if let data = try? Data(contentsOf: Self.manifestFile), let saved = try? JSONDecoder().decode(WatchManifest.self, from: data) { manifest = saved }
        audio.autoplay = false
        audio.source = { [weak self] track, _ in
            guard let self, let entry = manifest.entries.first(where: { $0.kind == .audio && $0.file == track.id }), installed.contains(entry.id) else { return nil }
            return MediaSource(url: Self.folder.appending(path: entry.fileName))
        }
        measure()
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // Contents ------------------------------------------------------------------------

    var songs: [WatchEntry] { manifest.entries.filter { $0.kind == .audio && installed.contains($0.id) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
    var photos: [WatchEntry] { manifest.entries.filter { $0.kind == .photo && installed.contains($0.id) }.sorted { $0.file > $1.file } }
    var waiting: [WatchEntry] { manifest.entries.filter { !installed.contains($0.id) }.sorted { $0.title < $1.title } }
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
        guard let server = manifest.direct else { return }
        let connection = Connection(baseURL: server.url, token: tokens.token(for: Self.tokenID))
        direct = Task { [weak self] in
            guard let self, (try? await APIClient.probe(server.url, timeout: 4)) != nil else { return }
            for entry in waiting {
                guard !Task.isCancelled else { return }
                let url = entry.kind == .photo ? connection.thumb(entry.file, .small) : connection.stream(entry.file, compatible: !(entry.track.map { ["mp3", "m4a", "aac"].contains($0.ext ?? "") } ?? false))
                downloading[entry.id] = 0
                defer { downloading[entry.id] = nil }
                guard let (file, response) = try? await URLSession.shared.download(for: connection.request(url), delegate: ProgressDelegate { value in
                    Task { @MainActor in if self.downloading[entry.id] != nil { self.downloading[entry.id] = value } }
                }), (response as? HTTPURLResponse)?.statusCode == 200, manifest.entries.contains(where: { $0.id == entry.id }), !installed.contains(entry.id) else { continue }
                var final = entry
                if let track = entry.track {
                    let native = ["mp3", "m4a", "aac"].contains(track.ext ?? "")
                    final = WatchEntry(track: track, ext: native ? track.ext! : "m4a")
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

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let action: @Sendable (Double) -> Void
    init(_ action: @escaping @Sendable (Double) -> Void) { self.action = action }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite total: Int64) {
        if total > 0 { action(Double(totalBytesWritten) / Double(total)) }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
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
