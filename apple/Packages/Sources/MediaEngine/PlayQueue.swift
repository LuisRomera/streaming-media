import CoreModels
import Foundation

public struct QueueItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var track: Track
    public init(_ track: Track) {
        id = UUID()
        self.track = track
    }
}

public enum RepeatMode: String, Sendable, CaseIterable, Codable {
    case off, all, one
    public var next: RepeatMode { switch self { case .off: .all; case .all: .one; case .one: .off } }
}

/// What plays and in which order. A value, so that every rule can be tested without a player.
public struct PlayQueue: Sendable, Equatable {
    public private(set) var items: [QueueItem] = []
    public private(set) var index: Int?
    public private(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off
    /// Order before shuffling.
    private var original: [UUID] = []

    public init() {}

    public var current: QueueItem? { index.map { items[$0] } }
    public var upNext: ArraySlice<QueueItem> { index.map { items[($0 + 1)...] } ?? [] }
    /// Already played, the most recent first.
    public var history: [QueueItem] { index.map { items[..<$0].reversed() } ?? [] }

    public mutating func replace(with tracks: [Track], startAt start: Int = 0, shuffled: Bool = false) {
        items = tracks.map(QueueItem.init)
        original = items.map(\.id)
        isShuffled = false
        index = items.isEmpty ? nil : min(max(0, start), items.count - 1)
        if shuffled {
            // Shuffling an album starts anywhere; choosing a song starts with it.
            if start == 0, items.count > 1 { index = Int.random(in: items.indices) }
            setShuffled(true)
        }
    }

    public mutating func setShuffled(_ on: Bool) {
        guard on != isShuffled else { return }
        isShuffled = on
        guard let current else { return }
        if on {
            original = items.map(\.id)
            items = [current] + items.filter { $0.id != current.id }.shuffled()
            index = 0
        } else {
            // Songs added meanwhile weren't in the original order; they stay at the end.
            let rank = Dictionary(original.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            items = items.enumerated().sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }.map(\.element)
            index = items.firstIndex { $0.id == current.id }
        }
    }

    /// What will play when the current song ends by itself.
    public var following: QueueItem? {
        guard let index else { return nil }
        if repeatMode == .one { return items[index] }
        if index + 1 < items.count { return items[index + 1] }
        return repeatMode == .all ? items.first : nil
    }

    /// Moves to the next song; false at the end. Skipping by hand leaves "repeat one".
    @discardableResult
    public mutating func advance(manually: Bool = false) -> Bool {
        guard let index else { return false }
        if repeatMode == .one, !manually { return true }
        if index + 1 < items.count { self.index = index + 1 } else if repeatMode != .off { self.index = 0 } else { return false }
        return true
    }
    @discardableResult
    public mutating func goBack() -> Bool {
        guard let index else { return false }
        if index > 0 { self.index = index - 1 } else if repeatMode == .all { self.index = items.count - 1 } else { return false }
        return true
    }
    @discardableResult
    public mutating func jump(to id: UUID) -> Bool {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
        index = i
        return true
    }

    public mutating func playNext(_ tracks: [Track]) {
        guard let index else { return replace(with: tracks) }
        items.insert(contentsOf: tracks.map(QueueItem.init), at: index + 1)
    }
    public mutating func append(_ tracks: [Track]) {
        guard index != nil else { return replace(with: tracks) }
        items.append(contentsOf: tracks.map(QueueItem.init))
    }
    /// The song that is playing can't be removed.
    public mutating func remove(_ ids: Set<UUID>) {
        guard let current else { return }
        items.removeAll { ids.contains($0.id) && $0.id != current.id }
        index = items.firstIndex { $0.id == current.id }
    }
    /// Offsets are relative to `upNext`, as lists report them.
    public mutating func moveUpNext(from source: IndexSet, to destination: Int) {
        guard let index else { return }
        var rest = Array(upNext)
        let moving = source.filter { $0 < rest.count }.map { rest[$0] }
        let target = min(destination, rest.count) - source.filter { $0 < destination }.count
        for i in source.sorted(by: >) where i < rest.count { rest.remove(at: i) }
        rest.insert(contentsOf: moving, at: max(0, min(target, rest.count)))
        items.replaceSubrange((index + 1)..., with: rest)
    }
    public mutating func clearUpNext() {
        guard let index else { return }
        items.removeSubrange((index + 1)...)
    }
    public mutating func clear() { self = PlayQueue() }
}
