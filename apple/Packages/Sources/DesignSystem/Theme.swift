import ImagePipeline
import SwiftUI

public enum Theme {
    /// Blue of the icon, darker on light surfaces to keep the contrast.
    public static let accent = adaptive(light: (0.13, 0.38, 0.86), dark: (0.525, 0.69, 1))
    /// What is drawn on top of the accent.
    public static let onAccent = adaptive(light: (1, 1, 1), dark: (0.04, 0.06, 0.12))
    public static let favorite = Color(red: 1, green: 0.32, blue: 0.42)
    /// Behind everything. Not pure black, so that dark covers and glass stand out.
    public static let background = adaptive(light: (0.965, 0.967, 0.976), dark: (0.043, 0.047, 0.059))

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        #if os(watchOS)
        Color(red: dark.0, green: dark.1, blue: dark.2)
        #elseif os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }

    public enum Radius {
        public static let small: CGFloat = 8
        public static let card: CGFloat = 14
        public static let large: CGFloat = 24
    }
    /// Margin of the content of a screen.
    public static var margin: CGFloat {
        #if os(tvOS)
        60
        #elseif os(macOS)
        28
        #elseif os(watchOS)
        6
        #else
        20
        #endif
    }
    public static var gutter: CGFloat {
        #if os(tvOS)
        40
        #elseif os(macOS)
        20
        #else
        14
        #endif
    }
    /// Size of the artwork in shelves.
    public static var tile: CGFloat {
        #if os(tvOS)
        260
        #elseif os(macOS)
        168
        #else
        156
        #endif
    }
    public static let spring = Animation.spring(response: 0.42, dampingFraction: 0.84)
    public static let quick = Animation.spring(response: 0.28, dampingFraction: 0.8)
}

public extension Color {
    init(_ c: Palette.RGB) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b) }
}

public extension View {
    /// Rounded corners of every artwork, with a hairline that separates dark covers from dark surfaces.
    func artworkShape(_ radius: CGFloat = Theme.Radius.card) -> some View {
        clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
    }

    /// Material of floating controls: Liquid Glass where the system has it.
    @ViewBuilder func floatingSurface(_ shape: some Shape = Capsule(), interactive: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, tvOS 26, watchOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape).overlay { shape.stroke(.white.opacity(0.12), lineWidth: 0.5) }
        }
    }
}

public extension Font {
    static let heroTitle = Font.system(.largeTitle, weight: .bold)
    static let shelfTitle = Font.system(.title2, weight: .bold)
    /// Times keep their width while they change.
    static let time = Font.system(.caption, weight: .medium).monospacedDigit()
}
