import Foundation

public enum Category: String, Codable, Sendable, CaseIterable, Identifiable {
    case movies, shows, documentaries
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .documentaries: "Documentaries"
        }
    }
    public var symbol: String {
        switch self {
        case .movies: "film"
        case .shows: "tv"
        case .documentaries: "globe.europe.africa"
        }
    }
}

/// Progress of a library job, both in `/libraries` and in the event stream.
public struct ScanJob: Codable, Sendable, Hashable {
    public var libraryId: MediaID
    public var phase: String
    /// running, done, error or cancelled.
    public var status: String
    public var done: Int64
    public var total: Int64
    public var errors: Int64
    public var current: String
    public var message: String?

    public var isRunning: Bool { status == "running" }
    public var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
}

public struct Library: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var kind: String
    public var watch: Bool
    public var lastScanAt: String?
    public var folders: [String]
    public var files: Int64
    public var bytes: Int64
    public var errors: Int64
    public var job: ScanJob?
}

public enum ScanMode: String, Codable, Sendable { case scan, metadata, thumbnails }

public struct SystemInfo: Codable, Sendable, Hashable {
    public struct Counts: Codable, Sendable, Hashable {
        public var movies, shows, documentaries, tracks, photos, bytes: Int64
    }
    public var version: String
    /// Where it can be reached away from home, such as its address in Tailscale. Older servers don't say it.
    public var remoteUrl: String?
    public var tmdb: Bool
    public var musicMetadata: Bool
    public var ffmpeg: Bool
    public var authEnabled: Bool
    public var counts: Counts
}

public struct AuthStatus: Codable, Sendable, Hashable {
    public var authenticated: Bool
    public var authEnabled: Bool
}

public struct Page<Item: Codable & Sendable>: Codable, Sendable {
    public var items: [Item]
    public var next: String?
    public var total: Int64?
    public init(items: [Item], next: String?, total: Int64? = nil) {
        self.items = items
        self.next = next
        self.total = total
    }
}

/// Everything the server pushes through `/api/events`.
public enum ServerEvent: Sendable, Equatable {
    case job(ScanJob)
    case libraryChanged(libraryID: MediaID)
    case enrich(remaining: Int64, current: String)
    case fileOperation(FileOperation)
    /// Sent by a newer server.
    case unknown(String)
}

public struct FileOperation: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// copy, move or delete.
    public var op: String
    /// running, done or error.
    public var status: String
    public var name: String
    public var doneBytes: Int64
    public var message: String?
}

extension ServerEvent: Decodable {
    private enum Keys: String, CodingKey { case type, libraryId, remaining, current }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "job": self = .job(try ScanJob(from: decoder))
        case "library_changed": self = .libraryChanged(libraryID: try c.decode(MediaID.self, forKey: .libraryId))
        case "enrich":
            self = .enrich(remaining: try c.decode(Int64.self, forKey: .remaining),
                           current: try c.decode(String.self, forKey: .current))
        case "file_op": self = .fileOperation(try FileOperation(from: decoder))
        default: self = .unknown(type)
        }
    }
}

// File manager ---------------------------------------------------------------

public struct FileRoot: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var name: String
    public var free: Int64?
    public var total: Int64?
    public var writable: Bool
    public var id: String { path }
}

public struct FileEntry: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var isDir: Bool
    public var isSymlink: Bool
    public var size: Int64
    /// Milliseconds since 1970.
    public var modified: Int64?
    public var kind: String
    public var id: String { path }

    public var modifiedDate: Date? { modified.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    /// Hidden files and the housekeeping folders of NAS systems.
    public var isSystem: Bool {
        name.hasPrefix(".") || name.hasPrefix("@")
            || ["lost+found", "$RECYCLE.BIN", "Thumbs.db"].contains(name)
    }
    public var symbol: String {
        switch kind {
        case "folder": "folder.fill"
        case "video": "film"
        case "audio": "music.note"
        case "photo": "photo"
        case "subtitle": "captions.bubble"
        case "archive": "archivebox"
        case "document": "doc.text"
        default: "doc"
        }
    }
}

public struct FileListing: Codable, Sendable, Hashable {
    public var path: String
    public var parent: String?
    /// Whether the server can create files in it. Older servers don't say.
    public var writable: Bool?
    public var entries: [FileEntry]
}

extension Page: Equatable where Item: Equatable {}
