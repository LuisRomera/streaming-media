import CoreModels
import MediaEngine
import Observation
import SwiftUI

/// Where the person is. Lets any view open a screen, also from menus and from the player.
@Observable
final class Navigator {
    enum Sheet: Identifiable {
        case addToPlaylist([Track])
        case addToAlbum([MediaID])
        case shareAlbum(PhotoAlbum)
        case edit(MetadataTarget)
        case upload(UploadKind)
        case server(new: Bool)
        var id: String { switch self { case .addToPlaylist: "playlist"; case .addToAlbum: "album"; case .shareAlbum(let a): "share\(a.id)"; case .edit(let target): "edit\(target)"; case .upload: "upload"; case .server(let new): "server\(new)" } }
    }

    var place: Place
    var paths: [Place: [Route]] = [:]
    var sheet: Sheet?
    var showsPlayer = false
    var retroPlayer = false
    /// Lyrics or queue beside the content, on the Mac.
    var sidePanel: SidePanel?
    enum SidePanel { case lyrics, queue }
    var viewer: PhotoViewer?
    var slideshow: SlideshowController?

    init(place: Place = .home) { self.place = place }

    func push(_ route: Route) {
        showsPlayer = false
        paths[place, default: []].append(route)
    }
    func path(_ place: Place) -> Binding<[Route]> {
        Binding { self.paths[place] ?? [] } set: { self.paths[place] = $0 }
    }
    /// Leaves nothing that belongs to another server.
    func reset() {
        paths = [:]
        viewer = nil
        slideshow = nil
        showsPlayer = false
    }
}

/// Photos open in the full screen viewer.
@Observable
final class PhotoViewer: Identifiable {
    private let total: () -> Int
    let photo: (Int) -> Photo?
    let appeared: (Int) -> Void
    let onFavorite: (MediaID, Bool) -> Void
    /// Takes a deleted photo out of where these come from. Without it they can't be deleted.
    let onDelete: ((MediaID) -> Void)?
    /// For the slideshow button.
    let references: () async -> [PhotoReference]
    var index: Int
    var count: Int { total() }

    init(count: @escaping () -> Int, index: Int, photo: @escaping (Int) -> Photo?, appeared: @escaping (Int) -> Void = { _ in },
         onFavorite: @escaping (MediaID, Bool) -> Void = { _, _ in }, onDelete: ((MediaID) -> Void)? = nil, references: @escaping () async -> [PhotoReference]) {
        total = count
        self.index = index
        self.photo = photo
        self.appeared = appeared
        self.onFavorite = onFavorite
        self.onDelete = onDelete
        self.references = references
    }
    convenience init(_ photos: [Photo], index: Int, canDelete: Bool = true) {
        let list = List(photos)
        self.init(count: { list.photos.count }, index: index, photo: { list.photos.indices.contains($0) ? list.photos[$0] : nil },
                  onDelete: canDelete ? { id in list.photos.removeAll { $0.id == id } } : nil,
                  references: { list.photos.map { PhotoReference(id: $0.id, isVideo: $0.isVideo, rotation: $0.rotation) } })
    }
    @Observable fileprivate final class List {
        var photos: [Photo]
        init(_ photos: [Photo]) { self.photos = photos }
    }
}
