import APIClient
import Foundation
import Observation

/// Files on their way to the server. They go one after another and survive leaving the screen.
@Observable
final class UploadCenter {
    @Observable final class Upload: Identifiable {
        enum State: Equatable { case waiting, uploading, done, failed(String) }
        let id = UUID()
        let url: URL
        let folder: String
        var progress = 0.0
        var state = State.waiting
        var name: String { url.lastPathComponent }
        init(_ url: URL, _ folder: String) {
            self.url = url
            self.folder = folder
        }
    }
    private(set) var uploads: [Upload] = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    var isActive: Bool { uploads.contains { $0.state == .waiting || $0.state == .uploading } }

    func add(_ urls: [URL], to folder: String, _ app: AppModel) {
        uploads += urls.map { Upload($0, folder) }
        run(app)
    }
    func retry(_ upload: Upload, _ app: AppModel) {
        upload.state = .waiting
        run(app)
    }
    func cancel(_ upload: Upload, _ app: AppModel) {
        let wasRunning = upload.state == .uploading
        uploads.removeAll { $0.id == upload.id }
        guard wasRunning else { return }
        worker?.cancel()
        worker = nil
        run(app)
    }
    func clearFinished() { uploads.removeAll { $0.state != .waiting && $0.state != .uploading } }

    private func run(_ app: AppModel) {
        guard worker == nil else { return }
        worker = Task {
            while !Task.isCancelled, let next = uploads.first(where: { $0.state == .waiting }) {
                await send(next, app)
                app.contentsChanged()
            }
            if !Task.isCancelled { worker = nil }
        }
    }
    private func send(_ upload: Upload, _ app: AppModel) async {
        guard let client = app.client, !app.isOffline else { return upload.state = .failed(APIError.offline.localizedDescription) }
        upload.state = .uploading
        let scoped = upload.url.startAccessingSecurityScopedResource()
        defer { if scoped { upload.url.stopAccessingSecurityScopedResource() } }
        do {
            try await client.upload(upload.url, to: upload.folder, name: upload.name) { value in Task { @MainActor in upload.progress = value } }
            upload.state = .done
        } catch is CancellationError {} catch { upload.state = .failed(error.localizedDescription) }
    }
}
