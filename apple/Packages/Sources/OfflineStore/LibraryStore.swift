import APIClient
import CoreModels
import Foundation
import SwiftData

// Rows hold the searchable fields; the complete value travels as JSON, so views only ever see
// `Sendable` values and never a model object from another thread.

@Model final class CachedResponse {
    @Attribute(.unique) var key: String
    var data: Data
    var savedAt: Date
    init(key: String, data: Data, savedAt: Date) {
        self.key = key
        self.data = data
        self.savedAt = savedAt
    }
}

@Model final class DownloadRecord {
    @Attribute(.unique) var id: String
    var server: String
    var kind: String
    var state: String
    var added: Date
    var value: Data
    var resumeData: Data?
    init(_ item: DownloadItem) throws {
        id = item.id
        server = item.server.uuidString
        kind = item.kind.rawValue
        state = item.state.rawValue
        added = item.added
        value = try JSONEncoder().encode(item)
    }
}

@Model final class DownloadGroupRecord {
    @Attribute(.unique) var id: String
    var added: Date
    var value: Data
    init(_ group: DownloadGroup) throws {
        id = group.id
        added = group.added
        value = try JSONEncoder().encode(group)
    }
}

@Model final class PendingChangeRecord {
    @Attribute(.unique) var id: String
    var changedAt: Date
    var value: Data
    init(_ change: PendingChange) throws {
        id = change.id
        changedAt = change.changedAt
        value = try JSONEncoder().encode(change)
    }
}

/// What was played on this device, for when the server can't be asked. It has the history of all of them.
@Model final class PlayRecord {
    @Attribute(.unique) var id: String
    var server: String
    var plays: Int
    var playedAt: Date
    var track: Data
    init(id: String, server: String, playedAt: Date, track: Data) {
        self.id = id
        self.server = server
        plays = 1
        self.playedAt = playedAt
        self.track = track
    }
}

/// A play that the server doesn't know about yet.
@Model final class PendingPlayRecord {
    @Attribute(.unique) var id: String
    var server: String
    var track: Int64
    var playedAt: Date
    init(server: String, track: Int64, playedAt: Date) {
        id = "\(server)/\(track)/\(playedAt.timeIntervalSince1970)"
        self.server = server
        self.track = track
        self.playedAt = playedAt
    }
}

@Model final class WatchRecord {
    @Attribute(.unique) var id: String
    var value: Data
    init(_ item: WatchItem) throws {
        id = item.id
        value = try JSONEncoder().encode(item)
    }
}

@ModelActor
public actor LibraryStore {
    static let models: [any PersistentModel.Type] = [
        CachedResponse.self, DownloadRecord.self, DownloadGroupRecord.self, PendingChangeRecord.self, PlayRecord.self, PendingPlayRecord.self, WatchRecord.self,
    ]

    /// Opens the store. It only holds copies and pending work, so a damaged one is replaced.
    public static func open(at url: URL? = nil, inMemory: Bool = false) throws -> LibraryStore {
        let schema = Schema(models)
        if inMemory {
            return LibraryStore(modelContainer: try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        }
        let file = url ?? defaultURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = ModelConfiguration(schema: schema, url: file, cloudKitDatabase: .none)
        do {
            return LibraryStore(modelContainer: try ModelContainer(for: schema, configurations: configuration))
        } catch {
            for suffix in ["", "-wal", "-shm"] {
                let old = URL(filePath: file.path + suffix)
                let aside = URL(filePath: file.path + ".damaged" + suffix)
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: old, to: aside)
            }
            return LibraryStore(modelContainer: try ModelContainer(for: schema, configurations: configuration))
        }
    }

    private static var defaultURL: URL {
        #if os(tvOS)
        // Apple TV has no permanent storage; the system may empty this folder.
        URL.cachesDirectory.appending(path: "Library/library.store")
        #else
        URL.applicationSupportDirectory.appending(path: "Library/library.store")
        #endif
    }

    private func save() { if modelContext.hasChanges { try? modelContext.save() } }
    private func first<T: PersistentModel>(_ predicate: Predicate<T>) -> T? {
        var d = FetchDescriptor(predicate: predicate)
        d.fetchLimit = 1
        return try? modelContext.fetch(d).first
    }
    private func all<T: PersistentModel>(_ d: FetchDescriptor<T>) -> [T] { (try? modelContext.fetch(d)) ?? [] }

    // Responses ------------------------------------------------------------------

    public func cached<T: Decodable & Sendable>(_ type: T.Type, _ key: String) -> T? {
        first(#Predicate<CachedResponse> { $0.key == key }).flatMap { try? ServerJSON.decode(type, from: $0.data) }
    }
    public func cache(_ data: Data, _ key: String) {
        if let row = first(#Predicate<CachedResponse> { $0.key == key }) {
            // The date only orders what to forget: the same answer is not written each time.
            if row.data == data, row.savedAt.timeIntervalSinceNow > -86400 { return }
            row.data = data
            row.savedAt = .now
        } else {
            modelContext.insert(CachedResponse(key: key, data: data, savedAt: .now))
        }
        save()
    }
    /// Forgets answers that nobody has asked for lately.
    public func trimCache(keep: Int = 600) {
        let old = FetchDescriptor<CachedResponse>(sortBy: [SortDescriptor(\.savedAt, order: .reverse)])
        for row in all(old).dropFirst(keep) { modelContext.delete(row) }
        save()
    }
    public func clearCache() {
        try? modelContext.delete(model: CachedResponse.self)
        save()
    }

    // Downloads --------------------------------------------------------------------

    public func downloads() -> [DownloadItem] {
        all(FetchDescriptor<DownloadRecord>(sortBy: [SortDescriptor(\.added)])).compactMap { try? JSONDecoder().decode(DownloadItem.self, from: $0.value) }
    }
    /// Inserts or updates many items in one transaction.
    public func save(_ items: [DownloadItem]) {
        for item in items {
            let id = item.id
            if let row = first(#Predicate<DownloadRecord> { $0.id == id }) {
                row.state = item.state.rawValue
                if let value = try? JSONEncoder().encode(item) { row.value = value }
            } else if let row = try? DownloadRecord(item) { modelContext.insert(row) }
        }
        save()
    }
    public func setResumeData(_ data: Data?, for id: String) {
        first(#Predicate<DownloadRecord> { $0.id == id })?.resumeData = data
        save()
    }
    public func takeResumeData(for id: String) -> Data? {
        guard let row = first(#Predicate<DownloadRecord> { $0.id == id }) else { return nil }
        defer {
            row.resumeData = nil
            save()
        }
        return row.resumeData
    }
    public func deleteDownloads(_ ids: [String]) {
        for id in ids { if let row = first(#Predicate<DownloadRecord> { $0.id == id }) { modelContext.delete(row) } }
        save()
    }
    public func groups() -> [DownloadGroup] {
        all(FetchDescriptor<DownloadGroupRecord>(sortBy: [SortDescriptor(\.added, order: .reverse)]))
            .compactMap { try? JSONDecoder().decode(DownloadGroup.self, from: $0.value) }
    }
    public func save(_ group: DownloadGroup) {
        let id = group.id
        if let row = first(#Predicate<DownloadGroupRecord> { $0.id == id }) {
            if let value = try? JSONEncoder().encode(group) { row.value = value }
        } else if let row = try? DownloadGroupRecord(group) { modelContext.insert(row) }
        save()
    }
    public func deleteGroup(_ id: String) {
        if let row = first(#Predicate<DownloadGroupRecord> { $0.id == id }) { modelContext.delete(row) }
        save()
    }

    // Changes waiting for the server ---------------------------------------------------

    public func pending(server: UUID? = nil) -> [PendingChange] {
        all(FetchDescriptor<PendingChangeRecord>(sortBy: [SortDescriptor(\.changedAt)]))
            .compactMap { try? JSONDecoder().decode(PendingChange.self, from: $0.value) }
            .filter { server == nil || $0.server == server }
    }
    public func enqueue(_ change: PendingChange) {
        let id = change.id
        let row = first(#Predicate<PendingChangeRecord> { $0.id == id })
        let old = row.flatMap { try? JSONDecoder().decode(PendingChange.self, from: $0.value) }
        let merged = SyncQueue.merge(old, change)
        if let row {
            row.changedAt = merged.changedAt
            if let value = try? JSONEncoder().encode(merged) { row.value = value }
        } else if let row = try? PendingChangeRecord(merged) { modelContext.insert(row) }
        save()
    }
    /// Removes a change once sent, unless a newer one replaced it meanwhile.
    public func resolve(_ change: PendingChange) {
        let id = change.id
        guard let row = first(#Predicate<PendingChangeRecord> { $0.id == id }) else { return }
        if row.changedAt <= change.changedAt { modelContext.delete(row) }
        save()
    }

    // Music history --------------------------------------------------------------------------

    public func recordPlay(_ track: Track, server: UUID) {
        let id = DownloadItem.id(server: server, file: track.id)
        guard let data = try? ServerJSON.encode(track) else { return }
        modelContext.insert(PendingPlayRecord(server: server.uuidString, track: track.id, playedAt: .now))
        if let row = first(#Predicate<PlayRecord> { $0.id == id }) {
            row.plays += 1
            row.playedAt = .now
            row.track = data
        } else {
            modelContext.insert(PlayRecord(id: id, server: server.uuidString, playedAt: .now, track: data))
        }
        save()
    }
    /// Oldest first.
    public func pendingPlays(server: UUID, limit: Int = 500) -> [APIClient.Play] {
        let id = server.uuidString
        var d = FetchDescriptor<PendingPlayRecord>(predicate: #Predicate { $0.server == id }, sortBy: [SortDescriptor(\.playedAt)])
        d.fetchLimit = limit
        return all(d).map { .init(id: $0.track, at: $0.playedAt) }
    }
    public func sent(_ plays: [APIClient.Play], server: UUID) {
        for play in plays {
            let id = "\(server.uuidString)/\(play.id)/\(play.at.timeIntervalSince1970)"
            if let row = first(#Predicate<PendingPlayRecord> { $0.id == id }) { modelContext.delete(row) }
        }
        save()
    }
    /// What was heard before the server kept a history: the last time of each song.
    public func queueOldPlays(server: UUID) {
        let id = server.uuidString
        for row in all(FetchDescriptor<PlayRecord>(predicate: #Predicate { $0.server == id })) {
            guard let track = try? ServerJSON.decode(Track.self, from: row.track) else { continue }
            modelContext.insert(PendingPlayRecord(server: id, track: track.id, playedAt: row.playedAt))
        }
        save()
    }
    public func recentlyPlayed(server: UUID, limit: Int = 30) -> [Track] {
        plays(server, SortDescriptor(\.playedAt, order: .reverse), limit)
    }
    public func mostPlayed(server: UUID, limit: Int = 30) -> [Track] {
        plays(server, SortDescriptor(\.plays, order: .reverse), limit)
    }
    private func plays(_ server: UUID, _ sort: SortDescriptor<PlayRecord>, _ limit: Int) -> [Track] {
        let id = server.uuidString
        var d = FetchDescriptor<PlayRecord>(predicate: #Predicate { $0.server == id }, sortBy: [sort])
        d.fetchLimit = limit
        return all(d).compactMap { try? ServerJSON.decode(Track.self, from: $0.track) }
    }

    // Apple Watch ------------------------------------------------------------------------------

    public func watchItems() -> [WatchItem] {
        all(FetchDescriptor<WatchRecord>()).compactMap { try? JSONDecoder().decode(WatchItem.self, from: $0.value) }
    }
    public func save(_ items: [WatchItem]) {
        for item in items {
            let id = item.id
            if let row = first(#Predicate<WatchRecord> { $0.id == id }) {
                if let value = try? JSONEncoder().encode(item) { row.value = value }
            } else if let row = try? WatchRecord(item) { modelContext.insert(row) }
        }
        save()
    }
    public func deleteWatchItems(_ ids: [String]) {
        for id in ids { if let row = first(#Predicate<WatchRecord> { $0.id == id }) { modelContext.delete(row) } }
        save()
    }

    /// Everything that belongs to a server that was removed.
    public func forget(server: UUID) {
        let id = server.uuidString
        try? modelContext.delete(model: PlayRecord.self, where: #Predicate { $0.server == id })
        try? modelContext.delete(model: PendingPlayRecord.self, where: #Predicate { $0.server == id })
        for row in all(FetchDescriptor<PendingChangeRecord>()) where row.id.hasPrefix(id) { modelContext.delete(row) }
        for row in all(FetchDescriptor<CachedResponse>()) where row.key.hasPrefix(id) { modelContext.delete(row) }
        for row in all(FetchDescriptor<DownloadGroupRecord>()) where row.id.hasPrefix(id) { modelContext.delete(row) }
        save()
    }
}
