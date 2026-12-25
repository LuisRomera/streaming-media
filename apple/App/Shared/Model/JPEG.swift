import CoreGraphics
import Foundation
import ImageIO

enum JPEG {
    /// Works on every platform and off the main thread.
    nonisolated static func encode(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
    /// A picture of any format that this device reads, upright, smaller and in one that the server reads. Logos keep their transparency.
    nonisolated static func prepare(_ file: Data, side: Int) -> (data: Data, image: CGImage)? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard let source = CGImageSourceCreateWithData(file as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return encode(image, quality: 0.9).map { ($0, image) } }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? (data as Data, image) : nil
    }
}
