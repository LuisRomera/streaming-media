import CoreGraphics
import Foundation
@testable import ImagePipeline
import ImageIO
import Testing
import UniformTypeIdentifiers

func jpeg(_ width: Int, _ height: Int, _ colors: [CGColor] = [CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)], orientation: Int = 1) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, color) in colors.enumerated() {
        context.setFillColor(color)
        context.fill(CGRect(x: width * i / colors.count, y: 0, width: width / colors.count + 1, height: height))
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

final class ImageStub: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [String: Int] = [:]
    static func count(_ path: String) -> Int { lock.withLock { requests[path] ?? 0 } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path
        Self.lock.withLock { Self.requests[path, default: 0] += 1 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [self] in
            let ok = !path.hasPrefix("/missing")
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: ok ? jpeg(1200, 800) : Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

struct ImagePipelineTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "images-\(UUID().uuidString)")

    func pipeline(memory: Int = 50 << 20, disk: Int = 50 << 20) -> ImagePipeline {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [ImageStub.self]
        return ImagePipeline(configuration: .init(memoryLimit: memory, diskLimit: disk, directory: directory), session: URLSession(configuration: c)) { key in
            .remote(URLRequest(url: URL(string: "http://images.test/\(key)")!))
        }
    }

    @Test func downsamplesToCoverTheCell() throws {
        let data = jpeg(4000, 2000)
        let image = try #require(ImageDecoder.downsample(data, covering: CGSize(width: 200, height: 200)))
        // The short side fills the cell; the long one keeps the proportion.
        #expect(image.size == CGSize(width: 400, height: 200))
        #expect(image.cost == image.cgImage.bytesPerRow * 200 && image.cost < 400 * 200 * 8)
        // Small originals aren't enlarged.
        #expect(ImageDecoder.downsample(jpeg(100, 50), covering: CGSize(width: 500, height: 500))?.size == CGSize(width: 100, height: 50))
        // A photo taken sideways covers the cell after being turned.
        #expect(ImageDecoder.downsample(jpeg(4000, 2000, orientation: 6), covering: CGSize(width: 200, height: 400))?.size == CGSize(width: 200, height: 400))
        #expect(ImageDecoder.downsample(Data("no image".utf8), covering: CGSize(width: 10, height: 10)) == nil)
    }

    @Test func turnsClockwise() throws {
        // Red on the left and blue on the right.
        let image = try #require(ImageDecoder.downsample(jpeg(80, 40, [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)]), covering: CGSize(width: 80, height: 40)))
        func isRed(_ i: DecodedImage, _ x: Int, _ y: Int) -> Bool {
            var p = [UInt8](repeating: 0, count: 4)
            let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            // Bitmaps are drawn from the bottom.
            c.draw(i.cgImage, in: CGRect(x: -x, y: y - i.cgImage.height + 1, width: i.cgImage.width, height: i.cgImage.height))
            return p[0] > 150 && p[2] < 100
        }
        #expect(isRed(image, 10, 20) && !isRed(image, 70, 20))
        let quarter = try #require(ImageDecoder.rotate(image, by: 90))
        #expect(quarter.size == CGSize(width: 40, height: 80) && isRed(quarter, 20, 10) && !isRed(quarter, 20, 70))
        let half = try #require(ImageDecoder.rotate(image, by: 180))
        #expect(half.size == image.size && !isRed(half, 10, 20) && isRed(half, 70, 20))
        let three = try #require(ImageDecoder.rotate(image, by: 270))
        #expect(!isRed(three, 20, 10) && isRed(three, 20, 70))
        #expect(ImageDecoder.rotate(image, by: 0) === image)
    }

    @Test func removedImagesAreAskedAgain() async throws {
        let p = pipeline(), key = "turned-\(UUID().uuidString).jpg"
        let request = ImageRequest(key: key, pixels: CGSize(width: 64, height: 32)), sideways = ImageRequest(key: key, pixels: CGSize(width: 64, height: 128), rotation: 90)
        #expect(try await p.image(for: request).size.width > p.image(for: request).size.height)
        let turned = try await p.image(for: sideways).size
        #expect(turned.height > turned.width && ImageStub.count("/" + key) == 1)
        await p.remove([key])
        #expect(p.cached(request) == nil)
        _ = try await p.image(for: request)
        #expect(ImageStub.count("/" + key) == 2)
    }

    @Test func requestSizesAreRounded() {
        let a = ImageRequest(key: "k", points: CGSize(width: 121, height: 121), scale: 3)
        let b = ImageRequest(key: "k", points: CGSize(width: 126, height: 126), scale: 3)
        #expect(a == b && a.pixels.width == 384)
    }

    @Test func sharesDownloadsInFlight() async throws {
        let p = pipeline(), key = "shared-\(UUID().uuidString).jpg"
        let small = ImageRequest(key: key, pixels: CGSize(width: 64, height: 64)), large = ImageRequest(key: key, pixels: CGSize(width: 512, height: 512))
        try await withThrowingTaskGroup(of: DecodedImage.self) { group in
            for i in 0..<12 { group.addTask { try await p.image(for: i % 2 == 0 ? small : large) } }
            for try await image in group { #expect(image.size.width > 0) }
        }
        #expect(ImageStub.count("/" + key) == 1)
        #expect(p.cached(small)?.size.height == 64 && p.cached(large)?.size.height == 512)
        // Another pipeline finds it on disk.
        _ = try await pipeline().image(for: small)
        #expect(ImageStub.count("/" + key) == 1)
    }

    @Test func missingImagesFail() async {
        await #expect(throws: ImageError.self) { try await pipeline().image(for: ImageRequest(key: "missing.jpg", pixels: CGSize(width: 10, height: 10))) }
    }

    @Test func memoryCacheRespectsItsBudget() {
        let data = jpeg(256, 256)
        let decode = { ImageDecoder.downsample(data, covering: CGSize(width: 256, height: 256))! }
        let image = decode(), cache = MemoryCache(limit: image.cost * 3)
        for i in 0..<20 { cache.insert(decode(), for: "\(i)" as NSString) }
        #expect((0..<20).filter { cache["\($0)" as NSString] != nil }.count <= 3)
        #expect(cache.images.totalCostLimit == image.cost * 3)
    }

    @Test func diskCacheDropsTheOldest() async throws {
        let cache = DiskCache(directory: directory, limit: 1000)
        for i in 0..<5 {
            await cache.store(Data(count: 180), for: "\(i)")
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await cache.size() == 900)
        // Used recently, so it stays.
        #expect(await cache.file(for: "0") != nil)
        await cache.store(Data(count: 180), for: "5")
        #expect(await cache.size() <= 800)
        #expect(await cache.file(for: "1") == nil)
        #expect(await cache.file(for: "0") != nil)
        #expect(await cache.file(for: "5") != nil)
        await cache.clear()
        #expect(await cache.size() == 0)
    }

    @Test func findsTheMainColors() throws {
        let red = CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1), blue = CGColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 1)
        let image = try #require(ImageDecoder.downsample(jpeg(300, 300, [red, red, blue]), covering: CGSize(width: 64, height: 64)))
        let palette = Palette(image.cgImage)
        #expect(palette.primary.r > 0.6 && palette.primary.b < 0.3)
        #expect(palette.colors.contains { $0.b > 0.6 })
        #expect(Palette.RGB(0.9, 0.9, 0.9).limited(to: 0.3).luminance <= 0.31)
        #expect(Palette.RGB(0.1, 0, 0).raised(to: 0.5).luminance >= 0.49)
    }
}

struct TaskCoalescerTests {
    final class Runs: @unchecked Sendable {
        let lock = NSLock()
        var started = 0, cancelled = 0
        func start() { lock.withLock { started += 1 } }
        func cancel() { lock.withLock { cancelled += 1 } }
        var values: (Int, Int) { lock.withLock { (started, cancelled) } }
    }

    @Test func cancelsOnlyWhenEveryoneLeft() async throws {
        let coalescer = TaskCoalescer<String, Int>(), runs = Runs()
        let work: @Sendable () async throws -> Int = {
            runs.start()
            do { try await Task.sleep(for: .milliseconds(400)) } catch { runs.cancel(); throw error }
            return 7
        }
        let a = Task { try await coalescer.value(for: "k", work) }, b = Task { try await coalescer.value(for: "k", work) }
        try await Task.sleep(for: .milliseconds(60))
        a.cancel()
        #expect(try await b.value == 7)
        await #expect(throws: CancellationError.self) { try await a.value }
        #expect(runs.values == (1, 0))

        let c = Task { try await coalescer.value(for: "k", work) }
        try await Task.sleep(for: .milliseconds(60))
        c.cancel()
        _ = await c.result
        #expect(runs.values == (2, 1))
        #expect(await coalescer.count == 0)
    }
}
