import CoreGraphics
import Foundation
import ImageIO

/// An immutable decoded bitmap.
public final class DecodedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public init(_ image: CGImage) { cgImage = image }
    public var size: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
    /// Memory used by the pixels.
    public var cost: Int { cgImage.bytesPerRow * cgImage.height }
}

public enum ImageDecoder {
    /// Longest side that `image` needs to cover `target` completely, never larger than the original.
    public static func maxPixelSize(of image: CGSize, covering target: CGSize) -> Int {
        guard image.width > 0, image.height > 0 else { return Int(max(target.width, target.height)) }
        let scale = min(1, max(target.width / image.width, target.height / image.height))
        return max(1, Int((max(image.width, image.height) * scale).rounded(.up)))
    }

    /// Decodes at the size it will be shown; the full bitmap is never created.
    public static func downsample(_ source: CGImageSource, covering target: CGSize) -> DecodedImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var size = CGSize(width: properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0,
                          height: properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0)
        // Orientations 5 to 8 are rotated by a quarter turn.
        if let o = properties?[kCGImagePropertyOrientation] as? Int, o >= 5 { size = CGSize(width: size.height, height: size.width) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize(of: size, covering: target),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(DecodedImage.init)
    }
    public static func downsample(_ data: Data, covering target: CGSize) -> DecodedImage? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { downsample($0, covering: target) }
    }
    public static func downsample(_ file: URL, covering target: CGSize) -> DecodedImage? {
        CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { downsample($0, covering: target) }
    }

    /// Turns clockwise by a multiple of 90 degrees.
    public static func rotate(_ image: DecodedImage, by degrees: Int) -> DecodedImage? {
        guard degrees % 360 != 0 else { return image }
        let source = image.cgImage, sideways = degrees % 180 != 0
        let width = sideways ? source.height : source.width, height = sideways ? source.width : source.height
        let alpha: CGImageAlphaInfo = [.none, .noneSkipFirst, .noneSkipLast].contains(source.alphaInfo) ? .noneSkipFirst : .premultipliedFirst
        let space = source.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(degrees) * .pi / 180)
        context.draw(source, in: CGRect(x: -source.width / 2, y: -source.height / 2, width: source.width, height: source.height))
        return context.makeImage().map(DecodedImage.init)
    }
}
