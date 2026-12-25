import Foundation

/// The system's background transfer service. Files keep arriving while the app is suspended or closed.
final class DownloadSession: NSObject, URLSessionDownloadDelegate, Sendable {
    /// Travels with the task, because the app may have been closed in between.
    struct Tag: Codable, Sendable {
        var id: String
        var path: String
    }
    enum Event: Sendable {
        case progress(id: String, received: Int64, expected: Int64)
        case finished(id: String, bytes: Int64)
        case failed(id: String, message: String, resume: Data?, transient: Bool)
        /// All events of a relaunch in the background were delivered.
        case idle
    }

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let root: URL
    private let throttle = Throttle()

    private final class Throttle: @unchecked Sendable {
        private let lock = NSLock()
        private var last: [Int: ContinuousClock.Instant] = [:]
        func allows(_ task: Int) -> Bool {
            lock.withLock {
                let now = ContinuousClock.now
                if let t = last[task], now - t < .milliseconds(250) { return false }
                last[task] = now
                return true
            }
        }
        func forget(_ task: Int) { lock.withLock { last[task] = nil } }
    }

    init(root: URL) {
        self.root = root
        (events, continuation) = AsyncStream.makeStream()
    }

    static func tag(_ task: URLSessionTask) -> Tag? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Tag.self, from: Data($0.utf8)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard throttle.allows(downloadTask.taskIdentifier), let tag = Self.tag(downloadTask) else { return }
        continuation.yield(.progress(id: tag.id, received: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    /// The temporary file disappears when this returns, so it is moved here.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let tag = Self.tag(downloadTask) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 206 else {
            let message = status == 401 ? "Sign in again to continue." : status == 404 ? "The file is no longer on the server." : "The server answered with error \(status)."
            continuation.yield(.failed(id: tag.id, message: message, resume: nil, transient: status >= 500 || status == 401))
            return
        }
        let target = root.appending(path: tag.path)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: location, to: target)
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            continuation.yield(.finished(id: tag.id, bytes: Int64(size)))
        } catch {
            continuation.yield(.failed(id: tag.id, message: error.localizedDescription, resume: nil, transient: false))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        throttle.forget(task.taskIdentifier)
        guard let error, let tag = Self.tag(task) else { return }
        let e = error as NSError
        // Pausing and deleting cancel the task on purpose.
        guard e.code != NSURLErrorCancelled else { return }
        continuation.yield(.failed(id: tag.id, message: error.localizedDescription,
                                   resume: e.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, transient: e.domain == NSURLErrorDomain))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { continuation.yield(.idle) }
}
