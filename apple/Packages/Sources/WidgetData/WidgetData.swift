import CoreModels
import Foundation

/// Names by which the system knows each widget. Changing one removes it from the Home Screen.
public enum WidgetKind {
    public static let nowPlaying = "NowPlaying", music = "Music", retro = "RetroPlayer", unfinished = "ContinueWatching", memories = "OnThisDay", recent = "RecentlyAdded", rotatingPhotos = "RotatingPhotos"
}

/// What the app leaves for its widgets. They never talk to the server, so they don't need the session.
public struct WidgetPlayer: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var track: Track
        public init(id: UUID, track: Track) {
            self.id = id
            self.track = track
        }
    }
    public var server: UUID
    /// The part of the queue around the current song.
    public var queue: [Entry]
    public var index: Int
    /// Position in the whole queue of the first one, and size of the whole queue.
    public var offset: Int
    public var total: Int
    public var isPlaying: Bool
    /// Position at `date`.
    public var elapsed: Double
    public var date: Date
    public var isShuffled: Bool
    public var repeatMode: String
    public var cover: String?
    /// Song that a radio station is playing.
    public var note: String?
    public var kbps: Int?
    public var kHz: Double?
    public var channels: Int?

    public init(server: UUID, queue: [Entry], index: Int, offset: Int = 0, total: Int? = nil, isPlaying: Bool, elapsed: Double, date: Date = .now,
                isShuffled: Bool = false, repeatMode: String = "off", cover: String? = nil, note: String? = nil, kbps: Int? = nil, kHz: Double? = nil, channels: Int? = nil) {
        self.server = server
        self.queue = queue
        self.index = index
        self.offset = offset
        self.total = total ?? queue.count
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.date = date
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.cover = cover
        self.note = note
        self.kbps = kbps
        self.kHz = kHz
        self.channels = channels
    }

    public var current: Track? { queue.indices.contains(index) ? queue[index].track : nil }
    /// A radio station, which has no end.
    public var isLive: Bool { current?.isLive == true }
    /// What goes under the title.
    public var detail: String { note ?? current?.artist ?? "" }
    public var duration: Double { current?.seconds ?? 0 }
    public func elapsed(at now: Date) -> Double { min(isLive ? .infinity : max(duration, elapsed), max(0, elapsed + (isPlaying ? now.timeIntervalSince(date) : 0))) }
    public func fraction(at now: Date) -> Double { duration > 0 ? min(1, elapsed(at: now) / duration) : 0 }
    /// When the song started, or would have started without pauses.
    public var start: Date { date.addingTimeInterval(-elapsed) }
    public var end: Date { isLive ? .distantFuture : start.addingTimeInterval(max(1, duration)) }
    /// How it is once the song ends, in case the app isn't there to say what comes next.
    public func stopped(at now: Date) -> WidgetPlayer {
        var p = self
        p.elapsed = elapsed(at: now)
        p.date = now
        p.isPlaying = false
        return p
    }
    /// If a widget that shows the other one is still right.
    public func looksLike(_ other: WidgetPlayer, at now: Date) -> Bool {
        var same = other
        same.date = date
        same.elapsed = elapsed
        return same == self && abs(elapsed(at: now) - other.elapsed(at: now)) < 1.5
    }
    /// Moments to draw it again: the clock moves by itself, but the position of the retro player doesn't.
    /// Few, because the system draws them all before it shows the first one.
    public func moments(from now: Date) -> [Date] {
        guard isPlaying, end > now else { return [now] }
        let left = isLive ? 3600 : end.timeIntervalSince(now), step = max(10, left / 12)
        return stride(from: 0, to: left, by: step).map { now.addingTimeInterval($0) }
    }
}

public struct WidgetVideo: Codable, Sendable, Equatable, Identifiable {
    public var id: MediaID
    public var title: String
    public var detail: String
    public var fraction: Double
    public var image: String?
    public init(id: MediaID, title: String, detail: String, fraction: Double, image: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.fraction = fraction
        self.image = image
    }
}
public struct WidgetTitle: Codable, Sendable, Equatable, Identifiable {
    public var id: MediaID
    public var title: String
    public var image: String?
    public init(id: MediaID, title: String, image: String? = nil) {
        self.id = id
        self.title = title
        self.image = image
    }
}
public struct WidgetLibrary: Codable, Sendable, Equatable {
    public var unfinished: [WidgetVideo]
    public var recent: [WidgetTitle]
    public init(unfinished: [WidgetVideo] = [], recent: [WidgetTitle] = []) {
        self.unfinished = unfinished
        self.recent = recent
    }
}

public struct WidgetPhotos: Codable, Sendable, Equatable {
    public struct Memory: Codable, Sendable, Equatable {
        /// `2026-12-25`
        public var day: String
        public var year: Int
        public var count: Int64
        public var image: String
        public init(day: String, year: Int, count: Int64, image: String) {
            self.day = day
            self.year = year
            self.count = count
            self.image = image
        }
    }
    /// Of today and the days that follow, so that they change even if the app isn't opened.
    public var memories: [Memory]
    /// For the days without memories.
    public var latest: [String]
    public init(memories: [Memory] = [], latest: [String] = []) {
        self.memories = memories
        self.latest = latest
    }

    public struct Slide: Sendable, Equatable {
        public var date: Date
        public var image: String
        public var memory: Memory?
    }
    /// A photo every few hours, during the days that there are.
    public func slides(from now: Date, zone: TimeZone = .current, hours: Int = 3, count: Int = 16) -> [Slide] {
        (0..<count).compactMap { i in
            let date = now.addingTimeInterval(Double(i * hours) * 3600), day = CoreModels.Memory.day(date, in: zone)
            let own = memories.filter { $0.day == day }
            // The same photo at the same time, whenever the widget is drawn.
            let turn = Int(date.timeIntervalSince1970) / (hours * 3600)
            if !own.isEmpty { return Slide(date: date, image: own[turn % own.count].image, memory: own[turn % own.count]) }
            return latest.isEmpty ? nil : Slide(date: date, image: latest[turn % latest.count], memory: nil)
        }
    }

    /// Rotates through latest photos and memories at a faster cadence (default every 15 minutes).
    public func rotatingSlides(from now: Date, minutes: Int = 15, count: Int = 24) -> [Slide] {
        var pool: [(image: String, memory: Memory?)] = latest.map { ($0, nil) }
        var seen = Set(latest)
        for m in memories where seen.insert(m.image).inserted {
            pool.append((m.image, m))
        }
        guard !pool.isEmpty else { return [] }
        let step = Double(minutes * 60)
        return (0..<count).map { i in
            let date = now.addingTimeInterval(Double(i) * step)
            let turn = Int(date.timeIntervalSince1970 / step)
            let pick = pool[turn % pool.count]
            return Slide(date: date, image: pick.image, memory: pick.memory)
        }
    }
}

/// Where a widget leads to.
public enum WidgetLink: Equatable, Sendable {
    case player
    case retroPlayer
    case video(MediaID)
    case title(MediaID)
    case memories(String)
    case photos

    public var url: URL {
        let path = switch self {
        case .player: "player"
        case .retroPlayer: "retro-player"
        case .video(let id): "video/\(id)"
        case .title(let id): "title/\(id)"
        case .memories(let day): "memories/\(day)"
        case .photos: "photos"
        }
        return URL(string: "streamingmedia-widget:///\(path)")!
    }
    public init?(_ url: URL) {
        guard url.scheme == "streamingmedia-widget" else { return nil }
        let parts = url.path().split(separator: "/").map(String.init)
        switch (parts.first, parts.count > 1 ? parts[1] : nil) {
        case ("player", nil): self = .player
        case ("retro-player", nil): self = .retroPlayer
        case ("photos", nil): self = .photos
        case ("video", let id?): guard let id = MediaID(id) else { return nil }; self = .video(id)
        case ("title", let id?): guard let id = MediaID(id) else { return nil }; self = .title(id)
        case ("memories", let day?): self = .memories(day)
        default: return nil
        }
    }
}

/// Folder that the app and its widgets share.
public struct WidgetStore: Sendable {
    public enum Part: String, Sendable { case player, library, photos }
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// Nil if the app was signed without the group.
    public static let shared: WidgetStore? = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String,
              let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return WidgetStore(folder: base.appending(path: "Widgets"))
    }()

    public func load<T: Decodable>(_ part: Part, as type: T.Type = T.self) -> T? {
        (try? Data(contentsOf: file(part))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    public func save(_ value: some Encodable, _ part: Part) throws {
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file(part), options: .atomic)
    }
    public func clear() { try? FileManager.default.removeItem(at: folder) }

    private var images: URL { folder.appending(path: "images") }
    private func file(_ part: Part) -> URL { folder.appending(path: part.rawValue + ".json") }
    public func image(_ name: String) -> URL { images.appending(path: name) }
    public func hasImage(_ name: String) -> Bool { FileManager.default.fileExists(atPath: image(name).path()) }
    public func save(image data: Data, as name: String) throws {
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try data.write(to: image(name), options: .atomic)
    }
    /// Deletes the images that no widget shows any more.
    public func prune(keeping names: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: nil)) ?? [] where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
    /// `thumb/7/lg/r90` can't be the name of a file.
    public static func name(_ key: String) -> String { String(key.map { $0.isLetter || $0.isNumber || $0 == "." ? $0 : "-" }) + ".jpg" }
}
