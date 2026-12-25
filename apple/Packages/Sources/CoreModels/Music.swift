import Foundation

public struct Artist: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var image: String?
    public var cover: String?
    public var albums: Int64
    public var artwork: String? { image ?? cover }
}

public struct Album: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var title: String
    public var year: Int
    public var genre: String?
    public var cover: String?
    public var artistId: MediaID
    public var artist: String
}

public struct Track: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var title: String
    public var trackNo: Int
    public var discNo: Int
    public var year: Int
    public var genre: String?
    public var artistId: MediaID
    public var artist: String
    public var albumId: MediaID
    public var album: String
    public var cover: String?
    public var durationMs: Int64
    public var ext: String?
    /// Address of a radio station, which is played live and isn't a file of the library.
    public var stream: String?

    public init(id: MediaID, title: String, trackNo: Int = 0, discNo: Int = 1, year: Int = 0, genre: String? = nil,
                artistId: MediaID = 0, artist: String, albumId: MediaID = 0, album: String, cover: String? = nil,
                durationMs: Int64, ext: String?, stream: String? = nil) {
        self.id = id
        self.title = title
        self.trackNo = trackNo
        self.discNo = discNo
        self.year = year
        self.genre = genre
        self.artistId = artistId
        self.artist = artist
        self.albumId = albumId
        self.album = album
        self.cover = cover
        self.durationMs = durationMs
        self.ext = ext
        self.stream = stream
    }
    public var isLive: Bool { stream != nil }
    public var seconds: Double { Double(durationMs) / 1000 }
}

public struct AlbumDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var title: String
    public var year: Int
    public var genre: String?
    public var cover: String?
    public var artistId: MediaID
    public var artist: String
    public var tracks: [Track]
    public var durationMs: Int64 { tracks.reduce(0) { $0 + $1.durationMs } }
    public var hasSeveralDiscs: Bool { Set(tracks.map(\.discNo)).count > 1 }
}

public struct ArtistDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var bio: String?
    public var image: String?
    public var albums: [Album]
    public var tracks: [Track]
}

public struct Playlist: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var tracks: Int64
    public var durationMs: Int64
    public var cover: String?
    /// The one that hearts add to. Older servers don't say it.
    public var favorites: Bool?
}

/// The same track may appear several times, so entries have their own identity.
public struct PlaylistEntry: Codable, Sendable, Hashable, Identifiable {
    public var itemId: MediaID
    public var track: Track
    public var id: MediaID { itemId }

    private enum Keys: String, CodingKey { case itemId }
    public init(from decoder: Decoder) throws {
        itemId = try decoder.container(keyedBy: Keys.self).decode(MediaID.self, forKey: .itemId)
        track = try Track(from: decoder)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(itemId, forKey: .itemId)
        try track.encode(to: encoder)
    }
}

public struct PlaylistDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var tracks: [PlaylistEntry]
}

public struct Genre: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var tracks: Int64
    public var id: String { name }
}

public struct MediaFolder: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var name: String
    public var count: Int64
    public var cover: MediaID?
    public var id: String { path }
}

public struct MusicFolderListing: Codable, Sendable, Hashable {
    public var folders: [MediaFolder]
    public var tracks: [Track]
}

/// What was listened to on every device.
public struct MusicHistory: Codable, Sendable, Hashable {
    public var recent: [Track]
    public var top: [Track]
    public var albums: [Album]
}

/// A playlist that the server makes from what was listened to.
public struct Mix: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var tracks: Int64
    public var cover: String?
}
public struct MixDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var tracks: [Track]
}

/// Formats the system plays by itself. The server converts the others (Ogg, Opus, WMA...) to AAC.
public enum AudioFormat {
    public static let native: Set<String> = ["mp3", "m4a", "m4b", "mp4", "aac", "flac", "wav", "aif", "aiff", "caf"]
    public static let lossless: Set<String> = ["flac", "wav", "aif", "aiff", "caf"]
    public static func isNative(_ ext: String?) -> Bool { ext.map { native.contains($0.lowercased()) } ?? false }
}
