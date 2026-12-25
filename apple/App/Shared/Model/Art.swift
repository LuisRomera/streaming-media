import APIClient
import CoreModels

/// Names of images: the same whatever address the server has, and valid offline.
enum Art {
    static func artwork(_ name: String?) -> String? { name.map { "artwork/\($0)" } }
    static func thumb(_ file: MediaID?, _ size: Connection.ThumbSize = .small) -> String? { file.map { "thumb/\($0)/\(size.rawValue)" } }
    /// Each rotation is another image, so that no cache shows the wrong one.
    static func thumb(_ file: MediaID, _ size: Connection.ThumbSize = .small, rotation: Int?) -> String { "thumb/\(file)/\(size.rawValue)" + (rotation.map { "/r\($0)" } ?? "") }
    /// The same when the file was replaced: `thumb/7/sm/r90-1x2y`.
    static func thumb(_ photo: Photo?, _ size: Connection.ThumbSize = .small) -> String? {
        photo.map { p in thumb(p.id, size, rotation: nil) + (p.rotation == nil && p.version == nil ? "" : "/r\(p.rotation ?? 0)" + (p.version.map { "-\($0)" } ?? "")) }
    }
    static func original(_ photo: Photo) -> String { "original/\(photo.id)" + (photo.version.map { "/\($0)" } ?? "") }
}
