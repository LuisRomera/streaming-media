import Foundation

public enum TitleKind: String, Codable, Sendable { case movie, show }

/// Poster card. `total` and `watched` count episodes (1 for a movie).
public struct TitleCard: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var kind: TitleKind
    public var category: Category
    public var title: String
    public var year: Int
    public var rating: Double
    public var poster: String?
    public var total: Int64
    public var watched: Int64
    public var thumbFile: MediaID?
    public var isWatched: Bool { total > 0 && watched >= total }
}

/// An unfinished video or the next episode of a show.
public struct Playable: Codable, Sendable, Hashable, Identifiable {
    public var fileId: MediaID
    public var positionMs: Int64
    public var durationMs: Int64
    public var titleId: MediaID
    public var title: String
    public var kind: TitleKind
    public var poster: String?
    public var backdrop: String?
    public var season: Int?
    public var number: Int?
    public var episode: String?
    public var still: String?
    public var updatedAt: String?
    public var id: MediaID { fileId }

    public var fraction: Double { durationMs > 0 ? min(1, Double(positionMs) / Double(durationMs)) : 0 }
    public var subtitle: String {
        guard let season, let number else {
            return Formatting.remaining(ms: durationMs - positionMs)
        }
        let code = Formatting.episodeCode(season: season, number: number)
        return episode.map { "\(code) · \($0)" } ?? code
    }
}

public struct Featured: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var kind: TitleKind
    public var title: String
    public var year: Int
    public var rating: Double
    public var runtime: Int?
    public var genres: [String]
    public var overview: String
    public var poster: String?
    public var backdrop: String
    public var total: Int64
    public var fileId: MediaID?
}

public struct MediaStream: Codable, Sendable, Hashable {
    public var index: Int
    public var kind: String
    public var codec: String
    public var width: Int?
    public var height: Int?
    public var hdr: Bool
    public var channels: Int?
    public var language: String?
    public var title: String?
    public var `default`: Bool

    /// "English · 5.1 · EAC3"
    public var label: String {
        var parts: [String] = []
        if let name = Formatting.language(language) { parts.append(name) }
        if let title, !title.isEmpty { parts.append(title) }
        switch channels {
        case 1: parts.append("Mono")
        case 2: parts.append("Stereo")
        case 6: parts.append("5.1")
        case 8: parts.append("7.1")
        default: break
        }
        if parts.isEmpty { parts.append("Track \(index)") }
        parts.append(codec.uppercased())
        return parts.joined(separator: " · ")
    }
}

public struct TitleFile: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var path: String
    public var size: Int64
    public var durationMs: Int64
    public var streams: [MediaStream]
    public var error: String?
    public var episodeId: MediaID?
    public var quality: String?
    public var positionMs: Int64
    public var watched: Bool

    public var fraction: Double { durationMs > 0 ? min(1, Double(positionMs) / Double(durationMs)) : 0 }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
}

public struct Episode: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var season: Int
    public var number: Int
    public var name: String?
    public var overview: String?
    public var still: String?
    public var airDate: String?
    public var runtime: Int?
    public var rating: Double?
}

public struct Season: Codable, Sendable, Hashable, Identifiable {
    public var number: Int
    public var name: String?
    public var overview: String?
    public var poster: String?
    public var id: Int { number }
}

public struct CastMember: Codable, Sendable, Hashable {
    public var name: String
    public var role: String?
    public var photo: String?
}

public struct TitleDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var category: Category
    public var kind: TitleKind
    public var title: String
    public var originalTitle: String?
    public var year: Int
    public var overview: String?
    public var tagline: String?
    public var runtime: Int?
    public var rating: Double
    public var certification: String?
    public var genres: [String]
    public var cast: [CastMember]
    public var poster: String?
    public var backdrop: String?
    public var seasons: [Season]
    public var episodes: [Episode]
    public var files: [TitleFile]
    /// In My List. Older servers don't send it.
    public var watchlist: Bool?

    public func file(for episode: Episode) -> TitleFile? { files.first { $0.episodeId == episode.id } }

    /// Seasons that have episodes, including those without online metadata; specials go last.
    public var seasonNumbers: [Int] {
        Set(episodes.map(\.season)).sorted { ($0 == 0 ? .max : $0) < ($1 == 0 ? .max : $1) }
    }
    public func seasonName(_ number: Int) -> String {
        seasons.first { $0.number == number }?.name ?? (number == 0 ? "Specials" : "Season \(number)")
    }

    /// What the main button plays: the unfinished video, else the first unwatched one, else the first.
    public var nextFile: TitleFile? {
        if kind == .movie { return files.first { $0.positionMs > 0 } ?? files.first }
        let order = seasonNumbers.flatMap { s in episodes.filter { $0.season == s } }
        let playable = order.compactMap { file(for: $0) }
        return playable.first { $0.positionMs > 0 && !$0.watched } ?? playable.first { !$0.watched } ?? playable.first
    }
    public var isWatched: Bool { !files.isEmpty && files.allSatisfy(\.watched) }

    public func episode(for file: TitleFile) -> Episode? {
        file.episodeId.flatMap { id in episodes.first { $0.id == id } }
    }
}

/// Everything the video player needs about a file.
public struct Playback: Codable, Sendable, Hashable, Identifiable {
    public struct Title: Codable, Sendable, Hashable {
        public var id: MediaID
        public var title: String
        public var kind: TitleKind
        public var year: Int
        public var poster: String?
        public var season: Int?
        public var number: Int?
        public var episode: String?
    }
    public struct Subtitle: Codable, Sendable, Hashable, Identifiable {
        public var track: String
        public var stream: Int?
        public var language: String?
        public var title: String?
        public var codec: String?
        /// Bitmap subtitles can only be drawn on the video by the server.
        public var burn: Bool
        public var forced: Bool
        public var `default`: Bool
        /// Found in OpenSubtitles, so it can be removed. Older servers don't send these two.
        public var downloaded: Bool?
        public var hearingImpaired: Bool?
        public var id: String { track }
        public var label: String {
            var parts = [Formatting.language(language), title].compactMap(\.self).filter { !$0.isEmpty }
            if parts.isEmpty { parts = ["Subtitles \(track)"] }
            if forced { parts.append("Forced") }
            if hearingImpaired == true { parts.append("SDH") }
            return parts.joined(separator: " · ")
        }
    }
    /// Opening that the episodes of a season share.
    public struct Intro: Codable, Sendable, Hashable {
        public var startMs: Int64
        public var endMs: Int64
        /// Whether to offer skipping it at that second. Not when almost nothing is left of it.
        public func contains(_ seconds: Double) -> Bool { seconds * 1000 >= Double(startMs) && seconds * 1000 < Double(endMs) - 1000 }
        public var end: Double { Double(endMs) / 1000 }
    }
    public struct SubtitleSearch: Codable, Sendable, Hashable {
        /// The server has a key of OpenSubtitles.
        public var available: Bool
        /// Preferred languages, as two letters.
        public var languages: [String]
        /// This video has none in those languages, and the server may look for them.
        public var auto: Bool
    }
    public var id: MediaID
    public var name: String
    public var size: Int64
    public var durationMs: Int64
    /// Clockwise turn to show it with. Older servers don't send it.
    public var rotation: Int?
    public var title: Title?
    /// Container and codecs, for the player to decide on direct play.
    public var mime: String
    public var video: MediaStream?
    public var audio: [MediaStream]
    public var subtitles: [Subtitle]
    public var positionMs: Int64
    public var watched: Bool
    public var previous: MediaID?
    public var next: MediaID?
    /// Older servers don't send these two.
    public var intro: Intro?
    public var subtitleSearch: SubtitleSearch?

    public var displayTitle: String { title?.title ?? name }
    public var displaySubtitle: String? {
        guard let title, let season = title.season, let number = title.number else {
            return title.flatMap { $0.year > 0 ? String($0.year) : nil }
        }
        let code = Formatting.episodeCode(season: season, number: number)
        return title.episode.map { "\(code) · \($0)" } ?? code
    }
}

/// Subtitles of OpenSubtitles for a video.
public struct FoundSubtitle: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var language: String
    public var release: String
    public var downloads: Int64
    public var hearingImpaired: Bool
    public var trusted: Bool
    /// Made for this same file, so they match its timing.
    public var exact: Bool
    /// Machine translated.
    public var automatic: Bool
}

public struct HLSRequest: Codable, Sendable {
    public var start: Double
    public var audio: Int?
    public var height: Int?
    public var burn: Int?
    public var hevc: Bool
    public var forceTranscode: Bool
    /// A new session replaces the previous one of the same player.
    public var player: String
    public var order: UInt64
    public init(start: Double, audio: Int? = nil, height: Int? = nil, burn: Int? = nil, hevc: Bool = true,
                forceTranscode: Bool = false, player: String, order: UInt64) {
        self.start = start
        self.audio = audio
        self.height = height
        self.burn = burn
        self.hevc = hevc
        self.forceTranscode = forceTranscode
        self.player = player
        self.order = order
    }
}

public struct HLSSession: Codable, Sendable, Hashable {
    public var id: String
    public var url: String
    /// Position in the file of the session's time zero.
    public var start: Double
    public var transcoding: Bool
}

public struct Home: Codable, Sendable, Hashable {
    public var featured: [Featured]
    public var `continue`: [Playable]
    public var nextUp: [Playable]
    public var movies: [TitleCard]
    public var shows: [TitleCard]
    public var documentaries: [TitleCard]
    public var albums: [Album]
    public var photos: [Photo]
    /// Saved for later. Older servers don't have it.
    public var watchlist: [TitleCard]?
}

public struct SearchResults: Codable, Sendable, Hashable {
    public var titles: [TitleCard]
    public var artists: [Artist]
    public var albums: [Album]
    public var tracks: [Track]
    public var photos: [Photo]
    public var isEmpty: Bool {
        titles.isEmpty && artists.isEmpty && albums.isEmpty && tracks.isEmpty && photos.isEmpty
    }
}
