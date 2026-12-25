import ImagePipeline
import SwiftUI

public extension EnvironmentValues {
    @Entry var imagePipeline: ImagePipeline?
}

/// An image of the server, loaded at the size it is shown and cropped to fill its frame.
public struct Artwork: View {
    public enum Mode { case fill, fit }
    private let key: String?
    private let points: CGSize
    private let symbol: String
    private let preview: String?
    private let mode: Mode
    @Environment(\.imagePipeline) private var pipeline
    @Environment(\.displayScale) private var scale
    @State private var loaded: (request: ImageRequest, image: DecodedImage)?
    @State private var failed = false

    /// - Parameters:
    ///   - points: approximate size on screen.
    ///   - preview: tiny image to show at once, in base64.
    public init(_ key: String?, points: CGSize, symbol: String = "photo", preview: String? = nil, mode: Mode = .fill) {
        self.key = key
        self.points = points
        self.symbol = symbol
        self.preview = preview
        self.mode = mode
    }
    public init(_ key: String?, side: CGFloat, symbol: String = "music.note") {
        self.init(key, points: CGSize(width: side, height: side), symbol: symbol)
    }

    public var body: some View {
        let request = key.map { ImageRequest(key: $0, points: points, scale: scale) }
        let image = request.flatMap { pipeline?.cached($0) ?? (loaded?.request == $0 ? loaded?.image : nil) }
        Color.clear
            .overlay {
                if let image {
                    picture(image)
                } else if let small = preview.flatMap({ pipeline?.placeholder($0) }) {
                    picture(small)
                } else if key == nil || failed {
                    Rectangle().fill(.quaternary)
                        .overlay { Image(systemName: symbol).font(.system(size: min(points.width, points.height) * 0.3, weight: .light)).foregroundStyle(.secondary) }
                } else {
                    Rectangle().fill(.quaternary.opacity(0.6))
                }
            }
            .clipped()
            .task(id: request) {
                failed = false
                guard let request, let pipeline, pipeline.cached(request) == nil else { return }
                do { loaded = (request, try await pipeline.image(for: request)) } catch is CancellationError {} catch { failed = true }
            }
            .accessibilityHidden(true)
    }

    private func picture(_ image: DecodedImage) -> some View {
        Image(decorative: image.cgImage, scale: 1).resizable().interpolation(.medium)
            .aspectRatio(contentMode: mode == .fill ? .fill : .fit)
    }
}

/// Main colors of an artwork, or nil while they are being computed.
public struct PaletteReader<Content: View>: View {
    private let key: String?
    private let content: (Palette?) -> Content
    @Environment(\.imagePipeline) private var pipeline
    @State private var palette: Palette?
    public init(_ key: String?, @ViewBuilder content: @escaping (Palette?) -> Content) {
        self.key = key
        self.content = content
    }
    public var body: some View {
        // At once when it is known, instead of fading in every time that a screen opens.
        let known = key.flatMap { pipeline?.cachedPalette($0) }
        content(known ?? palette).task(id: key) {
            guard let key else { return palette = nil }
            if let known { return palette = known }
            let new = await pipeline?.palette(for: key)
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.8)) { palette = new } }
        }
    }
}
