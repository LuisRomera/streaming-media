import Foundation

/// Photos of today's date in an earlier year. `items` are only the first ones.
public struct Memory: Codable, Sendable, Hashable, Identifiable {
    public var year: Int
    public var count: Int64
    public var items: [Photo]
    public var id: Int { year }

    /// Day to ask for, in the calendar of the photos: other calendars number the years in another way.
    public static func day(_ date: Date = .now, in zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let pad = { (n: Int?, width: Int) in let s = String(n ?? 1); return String(repeating: "0", count: max(0, width - s.count)) + s }
        return "\(pad(c.year, 4))-\(pad(c.month, 2))-\(pad(c.day, 2))"
    }
}

/// Part of the map in degrees, sent as `south,west,north,east`. It crosses the date line when `west > east`.
public struct GeoArea: Sendable, Hashable {
    public var south, west, north, east: Double
    public static let world = GeoArea(south: -90, west: -180, north: 90, east: 180)

    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south
        self.west = west
        self.north = north
        self.east = east
    }
    public init?(_ text: String) {
        let n = text.split(separator: ",").compactMap { Double($0) }
        guard n.count == 4 else { return nil }
        self.init(south: n[0], west: n[1], north: n[2], east: n[3])
    }
    /// What a map with this center shows.
    public init(latitude: Double, longitude: Double, height: Double, width: Double) {
        let wrap = { (x: Double) in x < -180 ? x + 360 : x > 180 ? x - 360 : x }
        south = max(-90, latitude - height / 2)
        north = min(90, latitude + height / 2)
        west = width >= 360 ? -180 : wrap(longitude - width / 2)
        east = width >= 360 ? 180 : wrap(longitude + width / 2)
    }
    public var text: String { "\(south),\(west),\(north),\(east)" }
}

/// Places of the photos, grouped so that their pictures don't cover each other.
public struct PhotoMap: Codable, Sendable, Hashable {
    public struct Group: Codable, Sendable, Hashable, Identifiable {
        public var count: Int64
        public var latitude: Double
        public var longitude: Double
        public var area: String
        public var cover: MediaID
        public var rotation: Int
        public var id: String { area }
    }
    /// Photos with a place, also those out of the area asked for, and the area they take.
    public var total: Int64
    public var area: String?
    public var groups: [Group]

    /// Level of detail of a map of that width in points: at each level the world is twice as wide.
    public static func zoom(degrees: Double, points: Double) -> Double {
        guard degrees > 0, points > 0 else { return 1 }
        return min(20, max(0, log2(360 / degrees * points / 256)))
    }
}

/// Files with the same content.
public struct DuplicateGroup: Codable, Sendable, Hashable, Identifiable {
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var name: String
        public var path: String
        public var dir: String
        public var rotation: Int
        public var isVideo: Bool
        public var favorite: Bool
        public var albums: Int64
        public var takenAt: String?
    }
    public var size: Int64
    /// The first one is the best to keep, for the server.
    public var files: [File]
    public var id: MediaID { files.first?.id ?? 0 }
}

public struct Duplicates: Codable, Sendable, Hashable {
    public struct Progress: Codable, Sendable, Hashable {
        public var done: Int
        public var total: Int
    }
    /// Only the first groups; `total` counts all of them.
    public var groups: [DuplicateGroup]
    public var total: Int64
    public var copies: Int64
    public var bytes: Int64
    /// Files compared so far, while the server looks for more.
    public var running: Progress?
}

/// Link that shows an album without a password until it expires.
public struct Share: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var token: String
    public var albumId: MediaID
    public var createdAt: String
    public var expiresAt: String
    public func url(_ server: URL) -> URL { server.appending(path: "s").appending(path: token) }
}

/// Deleted files that can still be recovered.
public struct Trash: Codable, Sendable, Hashable {
    public struct Item: Codable, Sendable, Hashable, Identifiable {
        public var id: UUID
        /// Where it was.
        public var path: String
        public var name: String
        public var dir: String
        public var isDir: Bool
        public var size: Int64
        public var files: Int64
        public var deletedAt: String
        public var expiresAt: String
        public var kind: String
        /// Whole days before it is deleted for good.
        public func daysLeft(_ now: Date = .now) -> Int {
            ServerDate.instant(expiresAt).map { max(0, Int(($0.timeIntervalSince(now) / 86_400).rounded(.up))) } ?? 0
        }
    }
    public var items: [Item]
    public var size: Int64
    public var days: Int
}

public struct TrashResult: Decodable, Sendable {
    public struct Failure: Decodable, Sendable { public var id: UUID; public var error: String }
    public var failed: [Failure]
}
