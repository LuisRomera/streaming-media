import CoreGraphics
import Foundation

public struct ImageRequest: Hashable, Sendable {
    /// Identifies the image whatever address the server has at the moment.
    public var key: String
    /// Area to cover, in pixels.
    public var pixels: CGSize
    /// Clockwise turn to apply to the image, in degrees.
    public var rotation: Int

    public init(key: String, points: CGSize, scale: CGFloat, rotation: Int = 0) {
        self.key = key
        self.rotation = rotation
        // Rounded up so that cells of almost the same size share a bitmap.
        let step = { (v: CGFloat) in (max(1, v * scale) / 64).rounded(.up) * 64 }
        pixels = CGSize(width: step(points.width), height: step(points.height))
    }
    public init(key: String, pixels: CGSize, rotation: Int = 0) {
        self.key = key
        self.rotation = rotation
        self.pixels = pixels
    }
    var cacheKey: NSString { "\(key)#\(Int(pixels.width))x\(Int(pixels.height))@\(rotation)" as NSString }
}

public enum ImageLocation: Sendable {
    case remote(URLRequest)
    /// `rotation` is what this file lacks.
    case file(URL, rotation: Int = 0)
    /// Made on the spot, for a size in pixels.
    case drawn(@Sendable (CGSize) -> CGImage?)
}

public enum ImageError: Error { case notFound, unreadable }

/// Loads, downsamples and caches images. Views ask `cached` first, which never waits.
public actor ImagePipeline {
    public typealias Locator = @Sendable (String) async -> ImageLocation?

    public struct Configuration: Sendable {
        public var memoryLimit: Int
        public var diskLimit: Int
        public var directory: URL
        public init(memoryLimit: Int? = nil, diskLimit: Int = 500 << 20, directory: URL? = nil) {
            // A fraction of the memory, so that a watch and a Mac both get something reasonable.
            let physical = Int(clamping: ProcessInfo.processInfo.physicalMemory)
            self.memoryLimit = memoryLimit ?? min(max(physical / 32, 24 << 20), 256 << 20)
            self.diskLimit = diskLimit
            self.directory = directory ?? URL.cachesDirectory.appending(path: "Images")
        }
    }

    private nonisolated let memory: MemoryCache
    private let disk: DiskCache
    private let session: URLSession
    private let gate: Gate
    private var locate: Locator
    private let images = TaskCoalescer<ImageRequest, DecodedImage>()
    private let downloads = TaskCoalescer<String, Data>()
    private var prefetching: [ImageRequest: Task<Void, Never>] = [:]

    public init(configuration: Configuration = .init(), session: URLSession? = nil, locate: @escaping Locator) {
        memory = MemoryCache(limit: configuration.memoryLimit)
        disk = DiskCache(directory: configuration.directory, limit: configuration.diskLimit)
        gate = Gate(ProcessInfo.processInfo.activeProcessorCount - 1)
        self.locate = locate
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.default
            c.urlCache = nil
            c.httpShouldSetCookies = false
            c.httpCookieAcceptPolicy = .never
            // A screen of the photo grid asks for dozens of small files.
            c.httpMaximumConnectionsPerHost = 10
            c.timeoutIntervalForRequest = 30
            self.session = URLSession(configuration: c)
        }
    }

    public func setLocator(_ locate: @escaping Locator) { self.locate = locate }

    /// Already decoded image, if there is one. Safe to call while drawing.
    public nonisolated func cached(_ request: ImageRequest) -> DecodedImage? { memory[request.cacheKey] }

    public func image(for request: ImageRequest, priority: TaskPriority = .userInitiated) async throws -> DecodedImage {
        if let hit = memory[request.cacheKey] { return hit }
        return try await images.value(for: request, priority: priority) { [self] in
            let image = try await load(request)
            memory.insert(image, for: request.cacheKey)
            return image
        }
    }

    private func load(_ request: ImageRequest) async throws -> DecodedImage {
        if let file = await disk.file(for: request.key), let image = try await decode(request, file: file) { return image }
        guard let location = await locate(request.key) else { throw ImageError.notFound }
        switch location {
        case .drawn(let draw):
            guard let image = draw(request.pixels) else { throw ImageError.unreadable }
            return DecodedImage(image)
        case .file(let url, let rotation):
            guard let image = try await decode(request, file: url, rotation: rotation) else { throw ImageError.unreadable }
            return image
        case .remote(let remote):
            let (session, disk, key) = (session, disk, request.key)
            let data = try await downloads.value(for: key) {
                let (data, response) = try await session.data(for: remote)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw ImageError.notFound }
                await disk.store(data, for: key)
                return data
            }
            guard let image = try await decode(request, data: data) else { throw ImageError.unreadable }
            return image
        }
    }

    // `nonisolated` async functions run outside the actor, so decoding never blocks it.
    private nonisolated func decode(_ request: ImageRequest, data: Data? = nil, file: URL? = nil, rotation: Int = 0) async throws -> DecodedImage? {
        await gate.enter()
        // Scrolled away while waiting for its turn.
        guard !Task.isCancelled else {
            await gate.leave()
            throw CancellationError()
        }
        let turn = ((request.rotation + rotation) % 360 + 360) % 360
        let area = turn % 180 == 0 ? request.pixels : CGSize(width: request.pixels.height, height: request.pixels.width)
        let image = (data.map { ImageDecoder.downsample($0, covering: area) } ?? file.flatMap { ImageDecoder.downsample($0, covering: area) })
            .flatMap { ImageDecoder.rotate($0, by: turn) }
        await gate.leave()
        return image
    }

    /// Loads images that will be needed soon.
    public func prefetch(_ requests: [ImageRequest]) {
        for request in requests where memory[request.cacheKey] == nil && prefetching[request] == nil {
            prefetching[request] = Task(priority: .utility) {
                _ = try? await image(for: request, priority: .utility)
                prefetching[request] = nil
            }
        }
    }
    public func cancelPrefetching(_ requests: [ImageRequest]) {
        for request in requests { prefetching.removeValue(forKey: request)?.cancel() }
    }

    /// Colors already computed, if any. Safe to call while drawing.
    public nonisolated func cachedPalette(_ key: String) -> Palette? { memory.palettes.object(forKey: key as NSString)?.palette }

    /// Main colors of an image, for backdrops.
    public func palette(for key: String) async -> Palette? {
        if let hit = cachedPalette(key) { return hit }
        guard let image = try? await image(for: ImageRequest(key: key, pixels: CGSize(width: 64, height: 64))) else { return nil }
        let palette = await Self.extract(image)
        memory.palettes.setObject(PaletteBox(palette), forKey: key as NSString)
        return palette
    }
    private static nonisolated func extract(_ image: DecodedImage) async -> Palette { Palette(image.cgImage) }

    public func diskUsage() async -> Int { await disk.size() }
    public func setDiskLimit(_ bytes: Int) async { await disk.setLimit(bytes) }
    /// Forgets images that changed on the server.
    public func remove(_ keys: [String]) async {
        for key in keys { await disk.remove(key) }
        // The bitmaps can't be found by name, only by name and size.
        memory.removeAll()
    }
    public func clear() async {
        memory.removeAll()
        await disk.clear()
    }
    public nonisolated func dropMemory() { memory.removeAll() }

    /// Decodes the tiny preview that comes inside a list. Takes microseconds.
    public nonisolated func placeholder(_ base64: String) -> DecodedImage? {
        let key = base64 as NSString
        if let hit = memory.placeholders.object(forKey: key) { return hit }
        guard let data = Data(base64Encoded: base64),
              let image = ImageDecoder.downsample(data, covering: CGSize(width: 64, height: 64)) else { return nil }
        memory.placeholders.setObject(image, forKey: key)
        return image
    }
}

final class PaletteBox: Sendable {
    let palette: Palette
    init(_ p: Palette) { palette = p }
}

/// `NSCache` is thread-safe; costs are the bytes of the bitmaps.
final class MemoryCache: @unchecked Sendable {
    let images = NSCache<NSString, DecodedImage>()
    let placeholders = NSCache<NSString, DecodedImage>()
    let palettes = NSCache<NSString, PaletteBox>()

    init(limit: Int) {
        images.totalCostLimit = limit
        placeholders.countLimit = 3000
        palettes.countLimit = 200
    }
    subscript(key: NSString) -> DecodedImage? { images.object(forKey: key) }
    func insert(_ image: DecodedImage, for key: NSString) { images.setObject(image, forKey: key, cost: image.cost) }
    func removeAll() {
        images.removeAllObjects()
        placeholders.removeAllObjects()
    }
}
