import Foundation

/// What can be uploaded: the types of library of the server.
public enum UploadKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case movies, shows, documentaries, photos, music
    public var id: String { rawValue }
    public init(_ category: Category) {
        self = switch category { case .movies: .movies; case .shows: .shows; case .documentaries: .documentaries }
    }
    public var title: String {
        switch self {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .documentaries: "Documentaries"
        case .photos: "Photos & Videos"
        case .music: "Music"
        }
    }
    /// Files that keep their name, without a title to write.
    public var isLoose: Bool { self == .photos || self == .music }
}

/// A folder of a library.
public struct UploadPlace: Codable, Sendable, Hashable, Identifiable {
    public var libraryId: MediaID
    public var library: String
    public var kind: String
    public var folder: String
    public var name: String
    public var writable: Bool
    public var free: Int64?
    public var id: String { folder }
    public var label: String { library == name ? name : "\(library) · \(name)" }
}

public struct UploadDetails: Codable, Sendable, Hashable {
    public var title: String
    public var year: Int?
    public var season: Int?
    /// "3", or "3-4" for a file with several.
    public var episode: String?
    public init(title: String, year: Int? = nil, season: Int? = nil, episode: String? = nil) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
    }
}

/// Where the server would keep a file.
public struct UploadPlan: Codable, Sendable, Hashable {
    public var media: String
    /// Below the folder of the library. Without it, `error` says why it can't be uploaded.
    public var path: String?
    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: String?
    public var episodic: Bool
    /// Place in the list of the video that these subtitles go with.
    public var follows: Int?
    /// The same file is already there.
    public var exists: Bool
    public var error: String?
    public var note: String?
    public var details: UploadDetails { UploadDetails(title: title, year: year, season: season, episode: episode) }
}

/// A file that is asked about before it is sent.
public struct UploadCandidate: Codable, Sendable, Hashable {
    /// With its folders, if a whole one was chosen.
    public var name: String
    public var size: Int64
    /// What the person wrote. Without it the server reads the name.
    public var details: UploadDetails?
    public init(name: String, size: Int64, details: UploadDetails? = nil) {
        self.name = name
        self.size = size
        self.details = details
    }
}
