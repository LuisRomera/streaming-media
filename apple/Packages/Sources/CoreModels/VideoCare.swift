import Foundation

/// The files of a film or episode that is stored more than once.
public struct VideoGroup: Codable, Sendable, Hashable, Identifiable {
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var name: String
        public var path: String
        public var dir: String
        public var size: Int64
        public var durationMs: Int64
        public var height: Int
        public var codec: String?
        public var quality: String?
        public var error: String?
        public var watched: Bool
        public var titleId: MediaID
        public var title: String
        public var year: Int
        public var poster: String?
        public var season: Int?
        /// Several are separated by hyphens.
        public var episode: String?
        public var episodeName: String?

        public var label: String {
            guard let season else { return year > 0 ? "\(title) (\(year))" : title }
            return "\(title) · S\(season)E\(episode ?? "")" + (episodeName.map { " \($0)" } ?? "")
        }
        /// What tells the versions apart.
        public var summary: String {
            [quality ?? (height > 0 ? "\(height)p" : nil), codec?.uppercased(), Formatting.bytes(size), durationMs > 0 ? Formatting.duration(ms: durationMs) : nil]
                .compactMap(\.self).joined(separator: " · ")
        }
    }
    /// The same size and length.
    public var identical: Bool
    /// The first one is the best to keep, for the server.
    public var files: [File]
    public var id: MediaID { files.first?.id ?? 0 }
}

public struct VideoDuplicates: Codable, Sendable, Hashable {
    /// Only the first groups; `total` counts all of them.
    public var groups: [VideoGroup]
    public var total: Int64
    public var copies: Int64
    public var bytes: Int64
}

/// What has no information in TMDB, or can't be read.
public struct UnrecognizedVideos: Codable, Sendable, Hashable {
    public struct Title: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var title: String
        public var year: Int
        public var parsedTitle: String
        public var parsedYear: Int?
        public var files: Int64
        public var file: MediaID?
        public var path: String?
    }
    public struct Episode: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var titleId: MediaID
        public var show: String
        public var season: Int
        public var number: Int
        public var name: String?
        public var path: String?
    }
    public struct Unreadable: Codable, Sendable, Hashable, Identifiable {
        public var id: MediaID
        public var name: String
        public var path: String
        public var error: String
        public var titleId: MediaID
    }
    /// Whether the server has a key to look them up.
    public var searchable: Bool
    /// Still to be looked up.
    public var pending: Int64
    public var titles: [Title]
    public var total: Int64
    public var episodes: [Episode]
    public var episodesTotal: Int64
    public var unreadable: [Unreadable]
}

/// A film or show of TMDB that may be the right one.
public struct TitleCandidate: Codable, Sendable, Hashable, Identifiable {
    public var tmdbId: Int64
    public var title: String
    public var year: Int?
    public var overview: String?
    public var posterUrl: String?
    public var id: Int64 { tmdbId }
}
