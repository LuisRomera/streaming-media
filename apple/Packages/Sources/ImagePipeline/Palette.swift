import CoreGraphics
import Foundation

/// The colors that define an artwork, darkest use first in mind: they sit behind white text.
public struct Palette: Sendable, Hashable {
    public struct RGB: Sendable, Hashable {
        public var r, g, b: Double
        public init(_ r: Double, _ g: Double, _ b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }
        public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        public var saturation: Double {
            let high = max(r, g, b)
            return high > 0 ? (high - min(r, g, b)) / high : 0
        }
        func distance(_ o: RGB) -> Double { abs(r - o.r) + abs(g - o.g) + abs(b - o.b) }
        /// Keeps the hue while limiting the brightness.
        public func limited(to luminance: Double) -> RGB {
            let l = self.luminance
            guard l > luminance else { return self }
            let k = luminance / l
            return RGB(r * k, g * k, b * k)
        }
        public func raised(to luminance: Double) -> RGB {
            let l = self.luminance
            guard l < luminance else { return self }
            let t = (luminance - l) / (1 - l)
            return RGB(r + (1 - r) * t, g + (1 - g) * t, b + (1 - b) * t)
        }
    }

    /// Up to four, the most prominent first; at least one.
    public var colors: [RGB]
    public init(colors: [RGB]) { self.colors = colors.isEmpty ? [RGB(0.2, 0.2, 0.22)] : colors }

    public var primary: RGB { colors[0] }
    /// Most vivid one, for buttons and highlights.
    public var accent: RGB { (colors.max { $0.saturation * $0.luminance.squareRoot() < $1.saturation * $1.luminance.squareRoot() } ?? primary).raised(to: 0.45) }
    public func color(_ i: Int) -> RGB { colors[i % colors.count] }

    public init(_ image: CGImage) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else {
            self.init(colors: [])
            return
        }
        // A coarse histogram: eight levels per channel.
        var bins: [Int: (n: Double, r: Double, g: Double, b: Double)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
            var bin = bins[(r >> 5) << 6 | (g >> 5) << 3 | b >> 5] ?? (0, 0, 0, 0)
            bin.n += 1
            bin.r += Double(r) / 255
            bin.g += Double(g) / 255
            bin.b += Double(b) / 255
            bins[(r >> 5) << 6 | (g >> 5) << 3 | b >> 5] = bin
        }
        let ranked = bins.values
            .map { (color: RGB($0.r / $0.n, $0.g / $0.n, $0.b / $0.n), n: $0.n) }
            // Vivid colors characterise a cover more than large neutral areas.
            .map { (color: $0.color, score: $0.n * (0.25 + $0.color.saturation)) }
            .sorted { $0.score > $1.score }
        var chosen: [RGB] = []
        for candidate in ranked where chosen.count < 4 {
            if chosen.allSatisfy({ $0.distance(candidate.color) > 0.35 }) { chosen.append(candidate.color) }
        }
        self.init(colors: chosen)
    }
}
