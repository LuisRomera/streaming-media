import APIClient
import BackgroundTasks
import CoreModels
import Observation
import OfflineStore
import Photos
import UIKit
import UniformTypeIdentifiers

/// Copies the photos of this device to the server. One way: nothing is deleted on either side.
@Observable
final class PhotoBackupModel: NSObject {
    /// Each server has its own.
    struct Settings: Codable, Equatable {
        var isOn = false
        /// Always chosen by the person: nothing is sent before.
        var folder: String?
        var videos = true
        /// The clips of Live Photos.
        var motion = true
        var wifiOnly = true
        var byMonth = true
        /// What already exists on the server is skipped unless this is on. The name isn't the one of earlier versions, which replaced by default.
        var replacesExisting = false

        init() {}
        /// Options added later are missing in what earlier versions saved.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? isOn
            folder = try c.decodeIfPresent(String.self, forKey: .folder)
            // The first version chose a folder by itself, always with a subfolder.
            let old = try decoder.container(keyedBy: OldKeys.self)
            if let sub = try old.decodeIfPresent(String.self, forKey: .subfolder), !sub.isEmpty { (folder, isOn) = (nil, false) }
            videos = try c.decodeIfPresent(Bool.self, forKey: .videos) ?? videos
            motion = try c.decodeIfPresent(Bool.self, forKey: .motion) ?? motion
            wifiOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? wifiOnly
            byMonth = try c.decodeIfPresent(Bool.self, forKey: .byMonth) ?? byMonth
            replacesExisting = try c.decodeIfPresent(Bool.self, forKey: .replacesExisting) ?? replacesExisting
        }
        private enum OldKeys: CodingKey { case subfolder }
    }
    enum State: Equatable {
        case idle, checking, sending
        case waiting(String)
        case failed(String)
    }
    struct Failure: Identifiable { let id: String; let name: String; let reason: String }

    var settings = Settings() { didSet { if settings != oldValue, !isLoading { changed(from: oldValue) } } }
    private(set) var state = State.idle
    private(set) var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    /// Of the photos on this device.
    private(set) var total = 0
    private(set) var saved = 0
    private(set) var current: (name: String, progress: Double)?
    private(set) var failures: [Failure] = []
    private(set) var lastFinished: Date?

    @ObservationIgnored private unowned let app: AppModel
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var server: UUID?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var runID = 0
    /// Cancelled, but still finishing its photo.
    @ObservationIgnored private var previous: Task<Void, Never>?
    @ObservationIgnored private var forgets = false
    /// Photo that broke the connection. Twice in a row is the photo's fault.
    @ObservationIgnored private var suspect: String?
    /// Something changed while it was working.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var isObserving = false
    private static let task = (Bundle.main.bundleIdentifier ?? "media") + ".photobackup"

    init(app: AppModel) { self.app = app }

    var isWorking: Bool { worker != nil }
    var hasAccess: Bool { access == .authorized || access == .limited }
    var summary: String {
        guard settings.isOn else { return "Off" }
        guard settings.folder != nil else { return "Choose Folder" }
        switch state {
        case .checking: return "Checking…"
        case .sending: return "\(max(0, total - saved)) left"
        case .waiting: return "Waiting"
        case .failed: return "Stopped"
        case .idle: return failures.isEmpty ? "On" : "\(failures.count) failed"
        }
    }

    /// At launch, because the system only accepts background work registered before it ends.
    func start() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.task, using: .main) { task in
            MainActor.assumeIsolated { AppModel.shared.backup.runInBackground(task) }
        }
        load()
    }
    /// Reads what was chosen for the current server.
    func load() {
        guard server != app.serverID else { return }
        stop()
        server = app.serverID
        isLoading = true
        settings = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        isLoading = false
        lastFinished = UserDefaults.standard.object(forKey: key + ".finished") as? Date
        (state, total, saved, failures) = (.idle, 0, 0, [])
    }
    private var key: String { "photoBackup.\(server?.uuidString ?? "")" }
    private var logFile: URL { URL.applicationSupportDirectory.appending(path: "Backup/\(server?.uuidString ?? "none").json") }

    private func changed(from old: Settings) {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: key)
        if !settings.isOn {
            stop()
            state = .idle
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.task)
        } else {
            // What was being sent may no longer be wanted there.
            stop()
            wake()
        }
    }

    func requestAccess() async {
        access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        wake()
    }

    // Work ---------------------------------------------------------------------------

    /// Starts if there is a reason to. Called when the server answers, the network changes or there are new photos.
    func wake() {
        load()
        access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard settings.isOn, hasAccess else { return }
        if !isObserving {
            isObserving = true
            PHPhotoLibrary.shared().register(self)
        }
        guard let folder = settings.folder else { return }
        if let reason = obstacle {
            stop()
            state = .waiting(reason)
            return
        }
        guard worker == nil else { return again = true }
        guard let client = app.client else { return }
        let destination = BackupDestination(folder: folder, subfolder: "", byMonth: settings.byMonth, replaces: settings.replacesExisting)
        let backup = PhotoBackup(destination, log: logFile, server: BackupServer(client) { [weak self] value in Task { @MainActor in self?.current?.progress = value } })
        runID += 1
        let id = runID
        worker = Task { [previous, logFile] in
            // Two at once would write the same record.
            await previous?.value
            if forgets, !Task.isCancelled {
                forgets = false
                try? FileManager.default.removeItem(at: logFile)
            }
            if !Task.isCancelled { await run(backup, client) }
            await backup.save()
            // Another one may have replaced it.
            guard id == runID else { return }
            worker = nil
            current = nil
            if again {
                again = false
                wake()
            }
        }
    }
    func stop() {
        runID += 1
        if let worker {
            worker.cancel()
            previous = worker
        }
        worker = nil
        current = nil
        again = false
    }
    private var obstacle: String? {
        if app.isOffline { return "Waiting for the server" }
        if settings.wifiOnly, app.isMetered { return "Waiting for Wi-Fi" }
        return nil
    }

    private func run(_ backup: PhotoBackup, _ client: APIClient) async {
        state = .checking
        failures = []
        try? FileManager.default.removeItem(at: PhotoLibrary.temporary)
        let ids = await PhotoLibrary.ids(videos: settings.videos), replaces = settings.replacesExisting
        let log = await backup.log
        // Servers from before Live Photos, which are also from before the trash, would show the clips as loose videos.
        let motion = settings.motion && ids.contains { $0.isLive } ? (try? await client.load(.trash)) != nil : false
        let pending = ids.filter { log.needs($0.id, changed: $0.changed, replaces: replaces) || motion && $0.isLive && log.needsMotion($0.id) }.map(\.id)
        guard !Task.isCancelled else { return }
        (total, saved) = (ids.count, ids.count - pending.count)
        var sent = 0, inARow = 0
        if !pending.isEmpty { state = .sending }
        for id in pending {
            let found = await PhotoLibrary.item(id)
            guard !Task.isCancelled else { return }
            guard var item = found else {
                // Deleted in the meantime.
                total -= 1
                continue
            }
            current = (item.name, 0)
            if !motion { item.motion = nil }
            do {
                if try await backup.send(item, export: { try await PhotoLibrary.export(id) }, motion: { try await PhotoLibrary.exportMotion(id) }) != .alreadyThere { sent += 1 }
                guard !Task.isCancelled else { return }
                saved += 1
                inARow = 0
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if error as? APIError == .offline, suspect != id {
                    suspect = id
                    state = .waiting("Waiting for the server")
                    // Looks for another address and, when one answers, starts again.
                    Task { await app.checkServer() }
                    return
                }
                failures.append(Failure(id: id, name: item.name, reason: error.localizedDescription))
                inARow += 1
                // It isn't about one photo: a full disk, a folder without permission, a closed session...
                if inARow == 5 || (error as? APIError)?.status == 401 { return state = .failed(error.localizedDescription) }
            }
            PhotoLibrary.clean()
        }
        state = .idle
        lastFinished = .now
        UserDefaults.standard.set(lastFinished, forKey: key + ".finished")
        if sent > 0 { app.contentsChanged() }
    }

    /// Compares every photo with the server again. For when they were deleted there.
    func forget() {
        stop()
        forgets = true
        wake()
    }

    // Background ---------------------------------------------------------------------

    /// The system chooses when, normally at night while charging.
    func schedule() {
        guard settings.isOn, settings.folder != nil, hasAccess else { return }
        let request = BGProcessingTaskRequest(identifier: Self.task)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(request)
    }
    private func runInBackground(_ task: BGTask) {
        schedule()
        let work = Task {
            await app.checkServer()
            wake()
            while let worker { await worker.value }
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { @Sendable in
            Task { @MainActor in
                work.cancel()
                AppModel.shared.backup.stop()
            }
        }
    }
}

extension PhotoBackupModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        Task { @MainActor in
            // Several notices arrive for each photo taken.
            try? await Task.sleep(for: .seconds(3))
            AppModel.shared.backup.wake()
        }
    }
}

/// Reads the photo library outside the main thread.
nonisolated enum PhotoLibrary {
    static let temporary = FileManager.default.temporaryDirectory.appending(path: "PhotoBackup")

    /// Newest first.
    @concurrent static func ids(videos: Bool) async -> [(id: String, changed: Date?, isLive: Bool)] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // Not the shared albums of other people.
        options.includeAssetSourceTypes = .typeUserLibrary
        let kinds = [PHAssetMediaType.image] + (videos ? [.video] : [])
        options.predicate = NSPredicate(format: "mediaType IN %@", kinds.map(\.rawValue))
        var ids: [(id: String, changed: Date?, isLive: Bool)] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in ids.append((asset.localIdentifier, asset.modificationDate, asset.mediaSubtypes.contains(.photoLive))) }
        return ids
    }

    private static func find(_ id: String) -> (asset: PHAsset, original: PHAssetResource, version: PHAssetResource)? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let all = PHAssetResource.assetResources(for: asset)
        func first(_ types: PHAssetResourceType...) -> PHAssetResource? { types.lazy.compactMap { t in all.first { $0.type == t } }.first }
        let isVideo = asset.mediaType == .video
        guard let original = isVideo ? first(.video, .fullSizeVideo) : first(.photo, .fullSizePhoto) else { return nil }
        // With changes made in Photos, the copy is as it is seen there.
        return (asset, original, (isVideo ? first(.fullSizeVideo) : first(.fullSizePhoto)) ?? original)
    }

    /// Clip of a Live Photo, with the changes made in Photos.
    private static func findMotion(_ id: String) -> PHAssetResource? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject, asset.mediaSubtypes.contains(.photoLive) else { return nil }
        let all = PHAssetResource.assetResources(for: asset)
        return all.first { $0.type == .fullSizePairedVideo } ?? all.first { $0.type == .pairedVideo }
    }

    @concurrent static func item(_ id: String) async -> BackupItem? {
        guard let (asset, original, version) = find(id) else { return nil }
        let ext = (version.originalFilename as NSString).pathExtension
        return BackupItem(id: id, original: original.originalFilename,
                          ext: ext.isEmpty ? UTType(version.uniformTypeIdentifier)?.preferredFilenameExtension ?? "" : ext,
                          date: asset.creationDate ?? asset.modificationDate ?? .now, changed: asset.modificationDate,
                          motion: findMotion(id).map { ($0.originalFilename as NSString).pathExtension }.map { $0.isEmpty ? "MOV" : $0 })
    }

    /// Downloads it first if it is only in iCloud.
    @concurrent static func export(_ id: String) async throws -> URL {
        guard let (_, _, version) = find(id) else { throw CocoaError(.fileNoSuchFile) }
        return try await write(version)
    }
    @concurrent static func exportMotion(_ id: String) async throws -> URL {
        guard let clip = findMotion(id) else { throw CocoaError(.fileNoSuchFile) }
        return try await write(clip)
    }
    private static func write(_ resource: PHAssetResource) async throws -> URL {
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let file = temporary.appending(path: UUID().uuidString)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options)
        return file
    }
    static func clean() { try? FileManager.default.removeItem(at: temporary) }
}
