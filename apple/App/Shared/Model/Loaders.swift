import APIClient
import CoreModels
import Observation
import SwiftUI

/// Shows the saved answer at once and replaces it with the current one.
@Observable
final class Loader<Value: Codable & Sendable & Equatable> {
    private(set) var value: Value?
    private(set) var error: (any Error)?
    @ObservationIgnored private var key: String?

    func load(_ resource: Resource<Value>, _ app: AppModel) async {
        if key != resource.key {
            key = resource.key
            value = nil
        }
        error = nil
        if value == nil, let old = await app.cached(resource), key == resource.key { value = old }
        do {
            let new = try await app.fetch(resource)
            // Assigning an equal value would redraw the screen for nothing.
            if key == resource.key, new != value { value = new }
        } catch is CancellationError {} catch { if key == resource.key { self.error = error } }
    }
    func update(_ change: (inout Value) -> Void) {
        guard var v = value else { return }
        change(&v)
        value = v
    }
}

/// A list that grows as it is scrolled, using the server's cursors.
@Observable
final class PagedLoader<Item: Codable & Sendable & Hashable & Identifiable> where Item.ID: Sendable {
    private(set) var items: [Item] = []
    private(set) var total: Int64?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var error: (any Error)?
    @ObservationIgnored private var next: String?
    @ObservationIgnored private var make: ((String?) -> Resource<Page<Item>>)?
    @ObservationIgnored private var generation = 0

    /// Row whose appearance asks for more, some screens before the end.
    var trigger: Item.ID? { next == nil || items.isEmpty ? nil : items[max(0, items.count - 25)].id }

    func reload(_ app: AppModel, _ make: @escaping (String?) -> Resource<Page<Item>>) async {
        generation += 1
        let turn = generation
        let first = make(nil)
        if self.make?(nil).key != first.key {
            items = []
            hasLoaded = false
        }
        self.make = make
        error = nil
        isLoading = true
        if items.isEmpty, let old = await app.cached(first), turn == generation { apply(old, replacing: true) }
        do {
            let page = try await app.fetch(first)
            guard turn == generation else { return }
            // Keeps the scroll position when only the first page was refreshed.
            if items.prefix(page.items.count).elementsEqual(page.items), items.count > page.items.count { total = page.total } else { apply(page, replacing: true) }
        } catch is CancellationError {} catch { if turn == generation { self.error = error } }
        if turn == generation {
            isLoading = false
            hasLoaded = true
        }
    }
    func loadMore(_ app: AppModel) async {
        guard !isLoading, let next, let make else { return }
        isLoading = true
        let turn = generation
        let page = try? await app.fetchOrCached(make(next))
        guard turn == generation else { return }
        if let page { apply(page, replacing: false) }
        isLoading = false
    }
    private func apply(_ page: Page<Item>, replacing: Bool) {
        if replacing { items = page.items } else {
            // An item added meanwhile may move another one to the next page.
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
        }
        next = page.next
        if let t = page.total { total = t }
    }
}

/// Loads one resource and shows it, with the same waiting, empty and error states everywhere.
struct ResourceView<Value: Codable & Sendable & Equatable, Content: View>: View {
    let resource: Resource<Value>
    let isRecent: Bool
    let content: (Value, Loader<Value>) -> Content
    @Environment(AppModel.self) private var app
    @State private var loader = Loader<Value>()

    /// `isRecent`: servers from before this feature don't have it.
    init(_ resource: Resource<Value>, isRecent: Bool = false, @ViewBuilder content: @escaping (Value, Loader<Value>) -> Content) {
        self.resource = resource
        self.isRecent = isRecent
        self.content = content
    }
    var body: some View {
        Group {
            if let value = loader.value { content(value, loader) } else if let error = loader.error {
                Unavailable(error: error, isRecent: isRecent) { await loader.load(resource, app) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: ReloadKey(key: resource.key, revision: app.revision, offline: app.isOffline)) { await loader.load(resource, app) }
        #if !os(tvOS)
        .refreshable { await loader.load(resource, app) }
        #endif
    }
}
struct ReloadKey: Hashable {
    var key: String
    var revision: Int
    var offline: Bool
}

struct Unavailable: View {
    let error: any Error
    var isRecent = false
    var retry: (() async -> Void)?
    var body: some View {
        let offline = error as? APIError == .offline, old = isRecent && [400, 404, 405].contains((error as? APIError)?.status)
        ContentUnavailableView {
            Label(offline ? "Not Available Offline" : old ? "Your Server Needs an Update" : "Something Went Wrong", systemImage: offline ? "wifi.slash" : old ? "arrow.up.circle" : "exclamationmark.triangle")
        } description: {
            Text(offline ? "This hasn't been opened on this device before. Connect to your server to see it." : old ? "This needs a newer version of the server." : error.localizedDescription)
        } actions: {
            if let retry { Button("Try Again") { Task { await retry() } }.buttonStyle(.bordered) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Photos of a timeline, loaded in blocks as they come into view.
@Observable
final class PhotoGridModel {
    /// Observed separately, so that a block that arrives only redraws its own cells.
    @Observable final class Block {
        var photos: [Photo]?
        @ObservationIgnored var task: Task<Void, Never>?
    }

    let filter: PhotoFilter
    private(set) var timeline = PhotoTimeline(buckets: [], grouping: .day)
    private(set) var marks: [PhotoTimeline.Mark] = []
    private(set) var hasLoaded = false
    private(set) var error: (any Error)?
    var grouping: PhotoTimeline.Grouping { didSet { if grouping != oldValue { arrange() } } }
    /// Changes when the blocks are thrown away, so that what is on screen asks for them again.
    private(set) var generation = 0
    @ObservationIgnored private var buckets: [PhotoBucket] = []
    @ObservationIgnored private var blocks: [PhotoTimeline.Chunk: Block] = [:]

    init(_ filter: PhotoFilter, grouping: PhotoTimeline.Grouping = .day) {
        self.filter = filter
        self.grouping = grouping
    }

    func load(_ app: AppModel) async {
        error = nil
        if buckets.isEmpty, let old = await app.cached(.buckets(filter)) { apply(old) }
        do {
            let new = try await app.fetch(.buckets(filter))
            if new != buckets { apply(new) } else { await refreshVisible(app) }
        } catch is CancellationError { return } catch { self.error = error }
        hasLoaded = true
    }
    private func apply(_ new: [PhotoBucket]) {
        buckets = new
        blocks.values.forEach { $0.task?.cancel() }
        blocks = [:]
        arrange()
        generation += 1
        hasLoaded = true
    }
    /// Takes out photos deleted from the server, keeping the others that were already loaded.
    func remove(_ ids: Set<MediaID>) {
        var gone: [Int] = [], left: [(index: Int, photo: Photo)] = []
        for chunk in timeline.chunks {
            for (i, photo) in (blocks[chunk]?.photos ?? []).enumerated() where i < chunk.limit {
                // All that went before are already in `gone`: chunks are in order.
                if ids.contains(photo.id) { gone.append(chunk.start + i) } else { left.append((chunk.start + i - gone.count, photo)) }
            }
        }
        guard !gone.isEmpty else { return }
        apply(PhotoTimeline.removing(gone, from: buckets))
        var rest = left[...]
        for chunk in timeline.chunks {
            rest = rest.drop { $0.index < chunk.start }
            let own = rest.prefix { $0.index < chunk.start + chunk.limit }
            if own.count == chunk.limit { block(chunk).photos = own.map(\.photo) }
        }
    }
    private func arrange() {
        timeline = PhotoTimeline(buckets: buckets, grouping: grouping)
        marks = PhotoTimeline.years(buckets)
    }
    /// Favorites may have changed without changing the number of photos.
    private func refreshVisible(_ app: AppModel) async {
        for (chunk, block) in blocks where block.photos != nil {
            if let new = try? await app.fetch(.photos(filter, chunk)), new != block.photos { block.photos = new }
        }
    }

    private func block(_ chunk: PhotoTimeline.Chunk) -> Block {
        if let b = blocks[chunk] { return b }
        let b = Block()
        blocks[chunk] = b
        return b
    }
    func photo(at index: Int) -> Photo? {
        guard let c = timeline.chunk(at: index) else { return nil }
        let chunk = timeline.chunks[c]
        guard let photos = block(chunk).photos, photos.indices.contains(index - chunk.start) else { return nil }
        return photos[index - chunk.start]
    }
    /// Loads the block of a photo and, in the background, the ones around it.
    func appeared(_ index: Int, _ app: AppModel) {
        guard let c = timeline.chunk(at: index) else { return }
        load(c, app, .userInitiated)
        let chunk = timeline.chunks[c]
        if index - chunk.start > chunk.limit / 2 { load(c + 1, app, .utility) } else { load(c - 1, app, .utility) }
    }
    private func load(_ i: Int, _ app: AppModel, _ priority: TaskPriority) {
        guard timeline.chunks.indices.contains(i) else { return }
        let chunk = timeline.chunks[i], block = block(chunk)
        guard block.photos == nil, block.task == nil else { return }
        block.task = Task(priority: priority) {
            if let old = await app.cached(.photos(filter, chunk)), !Task.isCancelled { block.photos = old }
            if let new = try? await app.fetch(.photos(filter, chunk)), !Task.isCancelled, new != block.photos { block.photos = new }
            block.task = nil
        }
    }
    func photos(in range: Range<Int>) -> [Photo] { range.compactMap(photo) }

    func setFavorite(_ ids: Set<MediaID>, _ favorite: Bool) {
        for block in blocks.values where block.photos?.contains(where: { ids.contains($0.id) }) == true {
            block.photos = block.photos?.map { photo in
                var p = photo
                if ids.contains(p.id) { p.favorite = favorite }
                return p
            }
        }
    }
}
