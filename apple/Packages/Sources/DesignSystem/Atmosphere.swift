import ImagePipeline
import SwiftUI

/// Light of an artwork at the top of a screen, that fades into its background.
public struct TopLight: View {
    private let palette: Palette?
    public init(_ palette: Palette?) { self.palette = palette }
    public var body: some View {
        Theme.background.overlay(alignment: .top) {
            if let palette {
                ZStack {
                    LinearGradient(colors: [light(palette.primary), .clear], startPoint: .top, endPoint: .bottom)
                    RadialGradient(colors: [light(palette.color(1)), .clear], center: .init(x: 0.95, y: 0), startRadius: 0, endRadius: 420)
                    RadialGradient(colors: [light(palette.color(2)).opacity(0.7), .clear], center: .init(x: 0, y: 0.25), startRadius: 0, endRadius: 360)
                }
                .frame(height: 560).opacity(0.6).transition(.opacity)
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
    private func light(_ c: Palette.RGB) -> Color { Color(c.limited(to: 0.3)) }
}

public extension View {
    /// Background of a screen, lit by an artwork if there is one.
    @ViewBuilder func litBackground(_ key: String? = nil) -> some View {
        #if os(watchOS)
        self
        #elseif os(tvOS)
        background { PaletteReader(key) { TopLight($0) } }
        #else
        scrollContentBackground(.hidden).background { PaletteReader(key) { TopLight($0) } }
        #endif
    }

    /// Cards of a row shrink a little as they leave the screen.
    @ViewBuilder func shelfItem() -> some View {
        #if os(iOS)
        scrollTransition(.interactive, axis: .horizontal) { card, phase in
            card.scaleEffect(phase.isIdentity ? 1 : 0.93).opacity(phase.isIdentity ? 1 : 0.7)
        }
        #else
        self
        #endif
    }
}

public extension Palette {
    /// Colors of the icon, for the screens without artwork.
    static let brand = Palette(colors: [RGB(0.18, 0.29, 0.5), RGB(0.43, 0.64, 0.96), RGB(0.3, 0.24, 0.6)])
}

/// The three bars of the icon.
public struct BrandMark: View {
    private let height: CGFloat
    public init(height: CGFloat) { self.height = height }
    public var body: some View {
        HStack(spacing: height * 0.10) {
            ForEach([1, 0.64, 0.28], id: \.self) { part in Capsule().frame(width: height * 0.245, height: height * part) }
        }
        .foregroundStyle(LinearGradient(colors: [Color(red: 0.79, green: 0.87, blue: 1), Color(red: 0.43, green: 0.64, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .accessibilityHidden(true)
    }
}

/// Symbol on a colored tile, for lists of sections.
public struct TileLabel: View {
    private let title: String
    private let symbol: String
    private let color: Color
    public init(_ title: String, _ symbol: String, _ color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }
    public var body: some View {
        #if os(iOS)
        Label { Text(title) } icon: {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 30, height: 30)
                .background(color.gradient, in: .rect(cornerRadius: 8, style: .continuous))
        }
        #else
        Label(title, systemImage: symbol)
        #endif
    }
}
