import Foundation

/// A song or photo kept on the Apple Watch. Travels as metadata of its file.
public struct WatchEntry: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case audio, photo }
    public var kind: Kind
    public var file: MediaID
    public var title: String
    public var subtitle: String
    public var track: Track?
    /// Name of the file on the watch.
    public var fileName: String
    public var id: String { "\(kind.rawValue)-\(file)" }

    public init(track: Track, ext: String) {
        kind = .audio
        file = track.id
        title = track.title
        subtitle = track.artist
        self.track = track
        fileName = "audio-\(track.id).\(ext)"
    }
    public init(photo: MediaID, title: String) {
        kind = .photo
        file = photo
        self.title = title
        subtitle = ""
        fileName = "photo-\(photo).jpg"
    }
}

public struct WatchCollection: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var subtitle: String
    public var tracks: [MediaID]
    public init(id: String, name: String, subtitle: String, tracks: [MediaID]) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.tracks = tracks
    }
}

/// Everything the watch should have. Sent by the iPhone whenever it changes; the watch deletes the rest.
public struct WatchManifest: Codable, Sendable, Hashable {
    /// Address and session for using the server without the iPhone, when the owner allows it.
    public struct Direct: Codable, Sendable, Hashable {
        public var url: URL
        public var token: String?
        /// Every address of the server, the one for home and the one for elsewhere.
        public var others: [URL]?
        public var server: UUID?
        public init(url: URL, token: String?, others: [URL]? = nil, server: UUID? = nil) {
            self.url = url
            self.token = token
            self.others = others
            self.server = server
        }
        public var urls: [URL] { [url] + (others ?? []).filter { $0 != url } }
        /// The iPhone and the watch may know the same server, each with its own session.
        public func isSame(as other: Direct?) -> Bool {
            guard let other else { return false }
            return server != nil && server == other.server || !Set(urls).isDisjoint(with: other.urls)
        }
    }
    public var entries: [WatchEntry]
    public var collections: [WatchCollection]
    public var direct: Direct?
    public var version: Date
    public init(entries: [WatchEntry] = [], collections: [WatchCollection] = [], direct: Direct? = nil, version: Date = .now) {
        self.entries = entries
        self.collections = collections
        self.direct = direct
        self.version = version
    }
}

/// What the watch tells the iPhone about itself.
public struct WatchReport: Codable, Sendable, Hashable {
    public var installed: [String]
    public var used: Int64
    public var free: Int64
    /// Entries the owner deleted on the watch.
    public var removed: [String]
    public init(installed: [String], used: Int64, free: Int64, removed: [String]) {
        self.installed = installed
        self.used = used
        self.free = free
        self.removed = removed
    }
}

/// State of the iPhone's player shown on the watch.
public struct RemoteState: Codable, Sendable, Hashable {
    public var title: String
    public var artist: String
    public var isPlaying: Bool
    public var elapsed: Double
    public var duration: Double
    public var volume: Double
    /// Small JPEG, only sent when the song changes.
    public var artwork: Data?
    public var track: MediaID
    public init(title: String, artist: String, isPlaying: Bool, elapsed: Double, duration: Double, volume: Double,
                artwork: Data? = nil, track: MediaID) {
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.duration = duration
        self.volume = volume
        self.artwork = artwork
        self.track = track
    }
}

public enum RemoteCommand: Codable, Sendable, Hashable {
    case refresh, toggle, next, previous
    case volume(Double)
}

/// Keys of the WatchConnectivity dictionaries.
public enum WatchMessage {
    public static let manifest = "manifest", report = "report", entry = "entry", command = "command", state = "state"
    public static func pack(_ key: String, _ value: some Encodable) -> [String: Any] {
        (try? JSONEncoder().encode(value)).map { [key: $0] } ?? [:]
    }
    public static func unpack<T: Decodable>(_ type: T.Type, _ key: String, _ message: [String: Any]) -> T? {
        (message[key] as? Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
