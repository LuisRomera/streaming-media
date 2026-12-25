import APIClient
import CoreModels
import DesignSystem
import Observation
import SwiftUI

/// Turns photos and videos. The change is seen at once and saved on the server when the taps stop.
@Observable
final class Rotator {
    /// Degrees still to be saved, on top of what the image itself shows.
    private(set) var pending: [MediaID: Int] = [:]
    /// Saved while the app was open: lists loaded before still have one of the `old` values.
    private var saved: [MediaID: (old: Set<Int>, new: Int)] = [:]
    @ObservationIgnored private var tasks: [MediaID: Task<Void, Never>] = [:]

    func current(_ id: MediaID, _ listed: Int?) -> Int {
        let value = listed ?? 0
        if let s = saved[id], s.old.contains(value) { return s.new }
        return value
    }
    func photo(_ photo: Photo) -> Photo {
        let now = current(photo.id, photo.rotation)
        return now == photo.rotation ?? 0 ? photo : photo.turned(to: now)
    }
    /// Everything a player has to turn the picture.
    func degrees(_ id: MediaID, _ listed: Int?) -> Int { current(id, listed) + pending[id, default: 0] }

    /// `prepare` loads the image that will replace the one on screen.
    func turnRight(_ id: MediaID, listed: Int?, _ app: AppModel, prepare: @escaping (_ rotation: Int) async -> Void = { _ in }) {
        guard let client = app.client, !app.isOffline else { return app.show(APIError.offline) }
        withAnimation(Theme.quick) { pending[id, default: 0] += 90 }
        guard tasks[id] == nil else { return }
        tasks[id] = Task {
            defer { tasks[id] = nil }
            while let first = pending[id], first != 0 {
                var degrees = first
                repeat {
                    degrees = pending[id] ?? 0
                    try? await Task.sleep(for: .milliseconds(450))
                } while degrees != pending[id]
                let before = current(id, listed), after = (before + degrees) % 360
                if before != after {
                    do { try await client.rotate(id, to: after) } catch {
                        withAnimation(Theme.quick) { pending[id] = nil }
                        // Servers from before this feature don't know the address.
                        if let status = (error as? APIError)?.status, listed == nil, status == 404 || status == 405 {
                            app.toast = Toast(message: "Update your server to save rotations", symbol: "exclamationmark.triangle.fill", isError: true)
                        } else { app.show(error) }
                        return
                    }
                    await app.rotated(id)
                    await prepare(after)
                }
                // The new image already is as the old one looked, so nothing moves.
                withTransaction(Transaction(animation: nil)) {
                    if before != after { saved[id] = ((saved[id]?.old ?? []).union([before, listed ?? 0]).subtracting([after]), after) }
                    pending[id] = pending[id].map { $0 - degrees }.flatMap { $0 == 0 ? nil : $0 }
                }
            }
        }
    }
}
