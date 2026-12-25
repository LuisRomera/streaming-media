import CoreGraphics
import CoreModels
import CoreText
import Foundation

/// Draws the sign of a radio station: its name on its own colour. The web draws the same one.
nonisolated enum StationSign {
    static func draw(_ name: String, _ size: CGSize) -> CGImage? {
        let side = max(1, min(size.width, size.height, 1200)).rounded(), space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let hue = Double(Radio.hue(name)) / 360, colors = [color(hue, 0.72, 0.46), color(hue + 38.0 / 360, 0.78, 0.24)]
        if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
            c.drawLinearGradient(gradient, start: CGPoint(x: side * 0.1, y: side), end: CGPoint(x: side * 0.9, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        // Waves from the corner.
        c.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18))
        c.setLineWidth(side * 0.05)
        for radius in [0.16, 0.32, 0.48, 0.64] { c.strokeEllipse(in: CGRect(x: side, y: side, width: 0, height: 0).insetBy(dx: -side * radius, dy: -side * radius)) }

        // Each word takes one line, and the longest one fills the width.
        let words = name.split(whereSeparator: \.isWhitespace).prefix(3).map(String.init)
        guard !words.isEmpty else { return c.makeImage() }
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        func lines(_ points: CGFloat) -> [CTLine] {
            let base = CTFontCreateUIFontForLanguage(.system, points, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, points, nil)
            let traits = [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.56]] as CFDictionary
            let font = CTFontCreateCopyWithAttributes(base, points, nil, CTFontDescriptorCreateWithAttributes(traits))
            return words.map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): white])) }
        }
        let widest = lines(100).map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 1
        let points = min(side * 0.3, side * 0.84 / widest * 100, side * 0.72 / CGFloat(words.count))
        for (i, line) in lines(points).enumerated() {
            c.textPosition = CGPoint(x: side * 0.08, y: side * 0.1 + points * 0.98 * CGFloat(words.count - 1 - i))
            CTLineDraw(line, c)
        }
        return c.makeImage()
    }
    private static func color(_ hue: Double, _ saturation: Double, _ lightness: Double) -> CGColor {
        let h = hue.truncatingRemainder(dividingBy: 1) * 12, a = saturation * min(lightness, 1 - lightness)
        func part(_ n: Double) -> Double {
            let k = (n + h).truncatingRemainder(dividingBy: 12)
            return lightness - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return CGColor(srgbRed: part(0), green: part(8), blue: part(4), alpha: 1)
    }
}
