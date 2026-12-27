import Foundation

/// Compact timeline item; the server uses one-letter keys because timelines are long.
public struct Photo: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    /// Capture date without time zone; nil for undated photos.
    public var taken: String?
    public var width: Int
    public var height: Int
    /// Tiny WebP preview in base64.
    public var placeholder: String?
    public var isVideo: Bool
    public var durationMs: Int64
    public var favorite: Bool
    /// Clockwise turn in degrees, already in the size and the thumbnails. Older servers don't send it.
    public var rotation: Int?
    /// Clip of a Live Photo. Older servers don't send it.
    public var motion: MediaID?

    private enum CodingKeys: String, CodingKey {
        case id, taken = "t", width = "w", height = "h", placeholder = "p", isVideo = "v", durationMs = "d", favorite = "f", rotation = "r", motion = "l"
    }
    public init(id: MediaID, taken: String?, width: Int = 1, height: Int = 1, placeholder: String? = nil,
                isVideo: Bool = false, durationMs: Int64 = 0, favorite: Bool = false, rotation: Int? = nil, motion: MediaID? = nil) {
        self.id = id
        self.taken = taken
        self.width = width
        self.height = height
        self.placeholder = placeholder
        self.isVideo = isVideo
        self.durationMs = durationMs
        self.favorite = favorite
        self.rotation = rotation
        self.motion = motion
    }
    /// Identifies the picture: another one when the file was replaced. The tiny preview is made from it.
    public var version: String? { keptVersion ?? placeholder.map(Self.fingerprint) }
    private var keptVersion: String?
    /// FNV-1a. The one of Swift changes each time the app opens.
    private static func fingerprint(_ text: String) -> String {
        String(text.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 36)
    }

    /// The same photo with another rotation. The tiny preview is dropped: it has the old one.
    public func turned(to degrees: Int) -> Photo {
        var p = self
        p.keptVersion = version
        if (degrees - (rotation ?? 0)) % 180 != 0 { (p.width, p.height) = (height, width) }
        p.rotation = degrees
        p.placeholder = nil
        return p
    }
    public var day: String { taken.map { String($0.prefix(10)) } ?? PhotoBucket.undated }
    public var aspect: Double { height > 0 ? Double(width) / Double(height) : 1 }
}

/// Photos in one day, sent as `["2024-05-01", 12]`.
public struct PhotoBucket: Codable, Sendable, Hashable {
    /// Day of the photos without a meaningful date; sorts after all others.
    public static let undated = "0001-01-01"
    public var day: String
    public var count: Int

    public init(day: String, count: Int) {
        self.day = day
        self.count = count
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        day = try c.decode(String.self)
        count = try c.decode(Int.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(day)
        try c.encode(count)
    }
}

/// `[id, is_video, rotation]`
public struct PhotoReference: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var isVideo: Bool
    public var rotation: Int?
    public init(id: MediaID, isVideo: Bool, rotation: Int? = nil) {
        self.id = id
        self.isVideo = isVideo
        self.rotation = rotation
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(MediaID.self)
        isVideo = try c.decode(Bool.self)
        rotation = c.isAtEnd ? nil : try c.decode(Int.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(id)
        try c.encode(isVideo)
        if let rotation { try c.encode(rotation) }
    }
}

public struct PhotoDetail: Codable, Sendable, Hashable, Identifiable {
    public struct AlbumRef: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var name: String
    }
    public var id: MediaID
    public var name: String
    public var path: String
    public var dir: String
    public var size: Int64
    public var durationMs: Int64
    /// Written by hand.
    public var title: String?
    public var description: String?
    public var takenAt: String
    public var correctedAt: String?
    public var undated: Bool
    public var isVideo: Bool
    public var width: Int
    public var height: Int
    public var cameraMake: String?
    public var cameraModel: String?
    public var lens: String?
    public var iso: Int?
    public var aperture: Double?
    public var exposure: String?
    public var focalLength: Double?
    public var latitude: Double?
    public var longitude: Double?
    public var favorite: Bool
    public var rotation: Int?
    /// Clip of a Live Photo.
    public var motion: MediaID?
    public var albums: [AlbumRef]

    public var camera: String? {
        let make = cameraMake ?? "", model = cameraModel ?? ""
        // Many cameras repeat the brand in the model.
        let text = model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)"
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public struct PhotoAlbum: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var count: Int64
    public var start: String?
    public var finish: String?
    public var cover: MediaID?
}

/// What a photo grid shows. Values map to the query parameters of `/photos/*`.
public struct PhotoFilter: Codable, Sendable, Hashable {
    public var album: MediaID?
    public var favorite: Bool?
    public var dir: String?
    public var recursive: Bool?
    public var video: Bool?
    /// Taken on this month and day, `2026-12-25`, in earlier years.
    public var memories: String?
    /// Taken in a part of the map. Older servers ignore this one and `memories`, and answer with every photo.
    public var area: String?
    public init(album: MediaID? = nil, favorite: Bool? = nil, dir: String? = nil, recursive: Bool? = nil, video: Bool? = nil,
                memories: String? = nil, area: String? = nil) {
        self.album = album
        self.favorite = favorite
        self.dir = dir
        self.recursive = recursive
        self.video = video
        self.memories = memories
        self.area = area
    }
    public static let all = PhotoFilter()
    public static let favorites = PhotoFilter(favorite: true)

    public var query: [URLQueryItem] {
        var q: [URLQueryItem] = []
        if let album { q.append(.init(name: "album", value: String(album))) }
        if let favorite { q.append(.init(name: "favorite", value: String(favorite))) }
        if let dir { q.append(.init(name: "dir", value: dir)) }
        if let recursive { q.append(.init(name: "recursive", value: String(recursive))) }
        if let video { q.append(.init(name: "video", value: String(video))) }
        if let memories { q.append(.init(name: "memories", value: memories)) }
        if let area { q.append(.init(name: "area", value: area)) }
        return q
    }
}
