import ImagePipeline
import SwiftUI

public enum Theme {
    /// Crimson, lighter on dark surfaces to keep the contrast.
    public static let accent = Color(red: 0.98, green: 0.20, blue: 0.31)

    public enum Radius {
        public static let small: CGFloat = 6
        public static let card: CGFloat = 10
        public static let large: CGFloat = 16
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
