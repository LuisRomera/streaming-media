import CoreModels
import Foundation
import Observation

public struct SlideshowSettings: Codable, Sendable, Equatable {
    public enum Order: String, Codable, Sendable, CaseIterable { case oldestFirst, newestFirst, shuffled
        public var label: String { switch self { case .oldestFirst: "Oldest First"; case .newestFirst: "Newest First"; case .shuffled: "Shuffle" } }
    }
    public var seconds: Double = 5
    public var motion = true
    public var order: Order = .oldestFirst
    public var loop = true
    public init() {}
    public static let durations: [Double] = [3, 5, 8, 12, 20]
}

@MainActor @Observable
public final class SlideshowController {
    public private(set) var slides: [PhotoReference] = []
    public private(set) var index = 0
    public private(set) var isPlaying = false
    public private(set) var isFinished = false
    public var settings: SlideshowSettings {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "slideshow")
            if settings.order != oldValue.order { arrange(keeping: current) }
            if isPlaying { schedule() }
        }
    }
    /// Newest first, as the server sends them.
    @ObservationIgnored private var photos: [PhotoReference]
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// Videos are skipped: a slideshow keeps its own rhythm.
    public init(_ photos: [PhotoReference], settings: SlideshowSettings? = nil, startAt first: MediaID? = nil) {
        self.photos = photos.filter { !$0.isVideo }
        self.settings = settings ?? UserDefaults.standard.data(forKey: "slideshow")
            .flatMap { try? JSONDecoder().decode(SlideshowSettings.self, from: $0) } ?? .init()
        arrange(keeping: first.map { PhotoReference(id: $0, isVideo: false) })
    }

    public var current: PhotoReference? { slides.indices.contains(index) ? slides[index] : nil }
    /// Photos to load in advance.
    public var upcoming: [PhotoReference] {
        guard slides.count > 1 else { return [] }
        return (1...2).compactMap { step in
            let i = index + step
            return i < slides.count ? slides[i] : settings.loop ? slides[i % slides.count] : nil
        }
    }

    private func arrange(keeping photo: PhotoReference?) {
        slides = switch settings.order {
        case .newestFirst: photos
        case .oldestFirst: photos.reversed()
        case .shuffled: photos.shuffled()
        }
        index = photo.flatMap { p in slides.firstIndex { $0.id == p.id } } ?? 0
    }

    public func play() {
        guard !slides.isEmpty else { return }
        if isFinished { index = 0 }
        isFinished = false
        isPlaying = true
        schedule()
    }
    public func pause() {
        isPlaying = false
        timer?.cancel()
    }
    public func toggle() { isPlaying ? pause() : play() }
    public func next() { step(1) }
    public func previous() { step(-1) }

    private func step(_ by: Int) {
        guard !slides.isEmpty else { return }
        let target = index + by
        if slides.indices.contains(target) { index = target } else if settings.loop { index = (target + slides.count) % slides.count } else if by > 0 {
            pause()
            isFinished = true
            return
        }
        if isPlaying { schedule() }
    }
    private func schedule() {
        timer?.cancel()
        let delay = settings.seconds
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.next() }
        }
    }
}
