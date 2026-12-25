import CoreModels
import Foundation

public enum DownloadKind: String, Codable, Sendable, CaseIterable { case video, audio, photo }

public enum DownloadState: String, Codable, Sendable {
    case queued, downloading, paused, finished, failed

    public enum Event: Sendable { case start, pause, resume, finish, fail, retry }

    /// Next state, or nil when the event makes no sense now (such as a late callback).
    public func applying(_ event: Event) -> DownloadState? {
        switch (self, event) {
        case (.queued, .start), (.downloading, .start): .downloading
        case (.queued, .pause), (.downloading, .pause): .paused
        case (.paused, .resume), (.failed, .retry), (.failed, .resume): .queued
        // A transfer can end just before the pause reaches it.
        case (.queued, .finish), (.downloading, .finish), (.paused, .finish): .finished
        case (.queued, .fail), (.downloading, .fail): .failed
        default: nil
        }
    }
    public var isActive: Bool { self == .queued || self == .downloading }
}

/// One downloaded (or pending) file and everything needed to show and play it without the server.
public struct DownloadItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var server: UUID
    public var file: MediaID
    public var kind: DownloadKind
    public var title: String
    public var subtitle: String
    /// Image key, see the app's artwork references.
    public var artwork: String?
    public var state: DownloadState
    public var received: Int64
    public var expected: Int64
    /// Relative to the downloads folder: the container of an app moves with updates.
    public var path: String
    public var failure: String?
    public var added: Date
    /// `Track`, `Playback` or `PhotoDetail` as the server sent it.
    public var payload: Data
    /// Extra files (subtitles by track, artwork by key), relative like `path`.
    public var sidecars: [String: String]
    /// The server has to convert it; it is stored as HLS segments.
    public var converted: Bool

    public init(server: UUID, file: MediaID, kind: DownloadKind, title: String, subtitle: String, artwork: String?,
                expected: Int64, ext: String, payload: Data, converted: Bool = false) {
        id = Self.id(server: server, file: file)
        self.server = server
        self.file = file
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
        state = .queued
        received = 0
        self.expected = expected
        path = "\(server.uuidString)/\(file)/" + (converted ? "hls" : "media.\(ext)")
        failure = nil
        added = .now
        self.payload = payload
        sidecars = [:]
        self.converted = converted
    }
    public static func id(server: UUID, file: MediaID) -> String { "\(server.uuidString)/\(file)" }

    public var folder: String { "\(server.uuidString)/\(file)" }
    public var fraction: Double { state == .finished ? 1 : expected > 0 ? min(1, Double(received) / Double(expected)) : 0 }
    public func decoded<T: Decodable>(_ type: T.Type) -> T? { try? ServerJSON.decode(type, from: payload) }
}

/// An album, playlist, season... downloaded as a whole. Files may belong to several groups.
public struct DownloadGroup: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case album, playlist, season, movie, photoAlbum, photoFolder, photos, songs }
    public var id: String
    public var server: UUID
    public var kind: Kind
    public var title: String
    public var subtitle: String
    public var artwork: String?
    /// In playing order.
    public var files: [MediaID]
    public var added: Date

    public init(server: UUID, kind: Kind, key: String, title: String, subtitle: String, artwork: String?, files: [MediaID]) {
        id = "\(server.uuidString)/\(kind.rawValue):\(key)"
        self.server = server
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
        self.files = files
        added = .now
    }
}

public struct StorageUsage: Sendable, Equatable {
    public var video: Int64 = 0
    public var audio: Int64 = 0
    public var photo: Int64 = 0
    public var cache: Int64 = 0
    public var downloads: Int64 { video + audio + photo }
    public init() {}
}

/// Transfer of one song or photo to the Apple Watch.
public struct WatchItem: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case preparing, transferring, synced, failed }
    public var id: String
    public var state: State
    public var bytes: Int64
    public var failure: String?
    public var entry: WatchEntry
    public init(entry: WatchEntry, state: State = .preparing, bytes: Int64 = 0) {
        id = entry.id
        self.entry = entry
        self.state = state
        self.bytes = bytes
    }
}
