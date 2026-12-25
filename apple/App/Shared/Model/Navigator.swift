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
        case server(new: Bool)
        var id: String { switch self { case .addToPlaylist: "playlist"; case .addToAlbum: "album"; case .shareAlbum(let a): "share\(a.id)"; case .server(let new): "server\(new)" } }
    }

    var place: Place
    var paths: [Place: [Route]] = [:]
    var sheet: Sheet?
    var showsPlayer = false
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
    let count: Int
    let photo: (Int) -> Photo?
    let appeared: (Int) -> Void
    let onFavorite: (MediaID, Bool) -> Void
    /// For the slideshow button.
    let references: () async -> [PhotoReference]
    var index: Int

    init(count: Int, index: Int, photo: @escaping (Int) -> Photo?, appeared: @escaping (Int) -> Void = { _ in },
         onFavorite: @escaping (MediaID, Bool) -> Void = { _, _ in }, references: @escaping () async -> [PhotoReference]) {
        self.count = count
        self.index = index
        self.photo = photo
        self.appeared = appeared
        self.onFavorite = onFavorite
        self.references = references
    }
    convenience init(_ photos: [Photo], index: Int) {
        self.init(count: photos.count, index: index, photo: { photos.indices.contains($0) ? photos[$0] : nil },
                  references: { photos.map { PhotoReference(id: $0.id, isVideo: $0.isVideo, rotation: $0.rotation) } })
    }
}
