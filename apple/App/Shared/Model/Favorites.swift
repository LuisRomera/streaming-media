import APIClient
import CoreModels
import Observation

/// Songs with a heart, which on the server are also a playlist.
@Observable
final class Favorites {
    private(set) var ids: Set<MediaID> = []
    @ObservationIgnored private var changes = 0

    func contains(_ tracks: [Track]) -> Bool { !tracks.isEmpty && tracks.allSatisfy { ids.contains($0.id) } }

    func load(_ fetch: () async throws -> [MediaID]) async {
        let turn = changes
        // An answer from before the last change would undo it on the screen.
        if let new = try? await Set(fetch()), turn == changes, new != ids { ids = new }
    }
    /// Shows it at once, and goes back if the server doesn't accept it.
    func set(_ tracks: [MediaID], _ favorite: Bool, _ client: APIClient) async throws {
        changes += 1
        let turn = changes, before = ids
        if favorite { ids.formUnion(tracks) } else { ids.subtract(tracks) }
        do { try await client.setFavoriteSongs(tracks, favorite) } catch {
            if turn == changes { ids = before }
            if let status = (error as? APIError)?.status, [400, 404, 405].contains(status) {
                throw APIError.server(status: status, message: "Update your server to use favorite songs.")
            }
            throw error
        }
    }
    func clear() {
        changes += 1
        ids = []
    }
}
