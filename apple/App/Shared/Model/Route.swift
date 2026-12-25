import CoreModels
import Foundation

/// Every screen that can be pushed.
enum Route: Hashable {
    case title(MediaID)
    case titles(CoreModels.Category)
    case album(MediaID)
    case artist(MediaID)
    case playlist(MediaID)
    case genre(String)
    case musicFolder(path: String?, name: String)
    case albums, artists, songs, genres, playlists
    case photoAlbum(PhotoAlbum)
    case photoFolder(MediaFolder)
    case photoAlbums, photoFolders, photoFavorites, photoVideos
    case downloads
    case downloadGroup(String)
    case files(path: String?)
    case libraries, servers, storage, settings, watchSync, photoBackup, search
}

/// Sections of the sidebar and of the tab bar.
enum Place: String, Hashable, CaseIterable, Identifiable {
    case home, search
    case movies, shows, documentaries
    case listenNow, recentlyAdded, artists, albums, songs, genres, playlists, musicFolders
    case photos, photoAlbums, photoFolders, favorites
    case downloads, files, libraries, watchSync, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .search: "Search"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .documentaries: "Documentaries"
        case .listenNow: "Listen Now"
        case .recentlyAdded: "Recently Added"
        case .artists: "Artists"
        case .albums: "Albums"
        case .songs: "Songs"
        case .genres: "Genres"
        case .playlists: "Playlists"
        case .musicFolders: "Folders"
        case .photos: "Timeline"
        case .photoAlbums: "Albums"
        case .photoFolders: "Folders"
        case .favorites: "Favorites"
        case .downloads: "Downloads"
        case .files: "Files"
        case .libraries: "Libraries"
        case .watchSync: "Watch Sync"
        case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .search: "magnifyingglass"
        case .movies: "film"
        case .shows: "tv"
        case .documentaries: "globe.europe.africa"
        case .listenNow: "play.circle"
        case .recentlyAdded: "clock"
        case .artists: "music.mic"
        case .albums: "square.stack"
        case .songs: "music.note"
        case .genres: "guitars"
        case .playlists: "music.note.list"
        case .musicFolders, .photoFolders: "folder"
        case .photos: "photo.on.rectangle.angled"
        case .photoAlbums: "rectangle.stack"
        case .favorites: "heart"
        case .downloads: "arrow.down.circle"
        case .files: "externaldrive"
        case .libraries: "books.vertical"
        case .watchSync: "applewatch"
        case .settings: "gear"
        }
    }
    static let video: [Place] = [.movies, .shows, .documentaries]
    static let music: [Place] = [.listenNow, .recentlyAdded, .artists, .albums, .songs, .genres, .playlists, .musicFolders]
    static let photo: [Place] = [.photos, .favorites, .photoAlbums, .photoFolders]
    static let device: [Place] = {
        var s: [Place] = [.downloads, .files, .libraries]
        #if os(iOS)
        s.append(.watchSync)
        #endif
        return s + [.settings]
    }()
}
