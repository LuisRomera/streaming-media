import APIClient
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// A file of this device that can be sent.
nonisolated struct UploadSource: Identifiable, Sendable, Hashable {
    let id = UUID()
    let url: URL
    /// With the folders inside the chosen one.
    let name: String
    let size: Int64
    /// When it was made, for photos that don't say it themselves.
    var date: Date?
    /// The folder that gives access to it, if it was chosen whole.
    var folder: URL?
    /// A copy made for this, deleted once it is sent.
    var isCopy = false

    func discard() { if isCopy { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }

    /// The files chosen in the file picker or dropped, with those inside the folders.
    @concurrent static func read(_ urls: [URL]) async -> [UploadSource] { urls.flatMap(files) }
    private static func files(_ url: URL) -> [UploadSource] {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return [] }
        func source(_ file: URL, _ name: String, _ values: URLResourceValues, in folder: URL?) -> UploadSource {
            UploadSource(url: file, name: name, size: Int64(values.fileSize ?? 0), date: values.contentModificationDate, folder: folder)
        }
        guard values.isDirectory == true else { return [source(url, url.lastPathComponent, values, in: nil)] }
        guard let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let start = url.standardizedFileURL.pathComponents.count - 1
        return all.compactMap { item in
            guard let file = item as? URL, let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return source(file, file.standardizedFileURL.pathComponents.dropFirst(start).joined(separator: "/"), values, in: url)
        }
    }

    /// Where the copies are. Those of an earlier run are of no use.
    static let copies = URL.temporaryDirectory.appending(path: "Uploads", directoryHint: .isDirectory)
}

/// Files on their way to the server. They go one after another and survive leaving the screen.
@Observable
final class UploadCenter {
    @Observable final class Upload: Identifiable {
        enum State: Equatable { case waiting, uploading, done, failed(String) }
        let id = UUID()
        let source: UploadSource
        let folder: String
        /// Below the folder, with the folders to create.
        let path: String
        let modified: Date?
        var progress = 0.0
        var state = State.waiting
        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
        init(_ source: UploadSource, folder: String, path: String, modified: Date?) {
            self.source = source
            self.folder = folder
            self.path = path
            self.modified = modified
        }
    }
    private(set) var uploads: [Upload] = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    var isActive: Bool { uploads.contains { $0.state == .waiting || $0.state == .uploading } }

    init() { try? FileManager.default.removeItem(at: UploadSource.copies) }

    func add(_ urls: [URL], to folder: String, _ app: AppModel) {
        add(urls.map { Upload(UploadSource(url: $0, name: $0.lastPathComponent, size: 0), folder: folder, path: $0.lastPathComponent, modified: nil) }, app)
    }
    func add(_ new: [Upload], _ app: AppModel) {
        uploads += new
        run(app)
    }
    func retry(_ upload: Upload, _ app: AppModel) {
        upload.state = .waiting
        run(app)
    }
    func cancel(_ upload: Upload, _ app: AppModel) {
        let wasRunning = upload.state == .uploading
        remove { $0.id == upload.id }
        guard wasRunning else { return }
        worker?.cancel()
        worker = nil
        run(app)
    }
    func clearFinished() { remove { $0.state != .waiting && $0.state != .uploading } }

    private func remove(where isGone: (Upload) -> Bool) {
        uploads.filter(isGone).forEach { $0.source.discard() }
        uploads.removeAll(where: isGone)
    }
    private func run(_ app: AppModel) {
        guard worker == nil else { return }
        keepAwake()
        worker = Task {
            while !Task.isCancelled, let next = uploads.first(where: { $0.state == .waiting }) {
                await send(next, app)
                app.contentsChanged()
            }
            if !Task.isCancelled { worker = nil; keepAwake() }
        }
    }
    /// The system stops the app soon after the screen turns off.
    private func keepAwake() {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = isActive
        #endif
    }
    private func send(_ upload: Upload, _ app: AppModel) async {
        guard let client = app.client, !app.isOffline else { return upload.state = .failed(APIError.offline.localizedDescription) }
        upload.state = .uploading
        let scope = upload.source.folder ?? upload.source.url
        let scoped = scope.startAccessingSecurityScopedResource()
        defer { if scoped { scope.stopAccessingSecurityScopedResource() } }
        do {
            try await client.upload(upload.source.url, to: upload.folder, name: upload.path, modified: upload.modified) { value in
                Task { @MainActor in upload.progress = value }
            }
            upload.state = .done
            upload.source.discard()
        } catch is CancellationError {} catch { upload.state = .failed(error.localizedDescription) }
    }
}
