import CoreModels
import Foundation

/// A change made while the server couldn't be reached.
public struct PendingChange: Codable, Sendable, Hashable, Identifiable {
    public enum Action: Codable, Sendable, Hashable {
        case progress(positionMs: Int64, durationMs: Int64)
        case watched(Bool, title: MediaID, episode: MediaID?)
    }
    /// What the server knew about the file when the change was made.
    public struct Baseline: Codable, Sendable, Hashable {
        public var positionMs: Int64
        public var watched: Bool
        public init(positionMs: Int64, watched: Bool) {
            self.positionMs = positionMs
            self.watched = watched
        }
    }
    public var server: UUID
    public var file: MediaID
    public var action: Action
    public var baseline: Baseline?
    public var changedAt: Date
    /// One change per file: only its latest state matters.
    public var id: String { DownloadItem.id(server: server, file: file) }

    public init(server: UUID, file: MediaID, action: Action, baseline: Baseline?, changedAt: Date = .now) {
        self.server = server
        self.file = file
        self.action = action
        self.baseline = baseline
        self.changedAt = changedAt
    }
}

public enum SyncQueue {
    /// Combines a new change with the one already waiting for the same file.
    public static func merge(_ old: PendingChange?, _ new: PendingChange) -> PendingChange {
        guard let old else { return new }
        var result = new.changedAt >= old.changedAt ? new : old
        // The server hasn't seen either change, so what it knew is what the first one recorded.
        result.baseline = old.baseline ?? new.baseline
        return result
    }

    public enum Decision: Equatable, Sendable { case send, discard }

    /// Whether a change is still valid given the current state on the server, which may have
    /// moved on from another device in the meantime. `updatedAt` is only known for unfinished videos.
    public static func decide(_ change: PendingChange, server: PendingChange.Baseline, updatedAt: Date?) -> Decision {
        if case .watched(let watched, _, _) = change.action, watched == server.watched, server.positionMs == 0 { return .discard }
        if let updatedAt { return change.changedAt > updatedAt ? .send : .discard }
        if let base = change.baseline, base.watched == server.watched, abs(base.positionMs - server.positionMs) < 2000 { return .send }
        // Changed elsewhere at an unknown time: never lose progress.
        switch change.action {
        case .progress(let position, let duration):
            return !server.watched && (position > server.positionMs || isFinished(position, duration)) ? .send : .discard
        case .watched(let watched, _, _): return watched ? .send : .discard
        }
    }

    /// Same rule as the server: the last minutes are credits.
    public static func isFinished(_ positionMs: Int64, _ durationMs: Int64) -> Bool {
        durationMs > 0 && Double(positionMs) >= Double(durationMs) * 0.93
    }
}
