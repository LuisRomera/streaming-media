import SwiftUI

/// Progress bar that grows while it is dragged. The value only changes when the finger lifts.
public struct Scrubber: View {
    private let value: Double
    private let total: Double
    private let showsTimes: Bool
    private let onSeek: (Double) -> Void
    @State private var dragged: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(value: Double, total: Double, showsTimes: Bool = true, onSeek: @escaping (Double) -> Void) {
        self.value = value
        self.total = total
        self.showsTimes = showsTimes
        self.onSeek = onSeek
    }

    private var shown: Double { dragged ?? value }
    private var fraction: Double { total > 0 ? min(1, max(0, shown / total)) : 0 }

    public var body: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                Capsule().fill(.primary.opacity(0.22))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.primary.opacity(dragged == nil ? 0.75 : 1)).frame(width: g.size.width * fraction)
                    }
                    .clipShape(.capsule)
                    .frame(height: dragged == nil ? 7 : 13)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    #if !os(tvOS)
                    .gesture(drag(width: g.size.width))
                    #endif
            }
            .frame(height: 22)
            if showsTimes {
                HStack {
                    Text(clock(shown))
                    Spacer()
                    Text("−" + clock(max(0, total - shown)))
                }
                .font(.time)
                .foregroundStyle(dragged == nil ? .secondary : .primary)
            }
        }
        .animation(reduceMotion ? nil : Theme.quick, value: dragged == nil)
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: dragged == nil)
        #endif
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(clock(shown)) of \(clock(total))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(value + 15)
            case .decrement: onSeek(value - 15)
            @unknown default: break
            }
        }
    }

    #if !os(tvOS)
    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard total > 0, width > 0 else { return }
                dragged = min(total, max(0, g.location.x / width * total))
            }
            .onEnded { _ in
                if let dragged { onSeek(dragged) }
                dragged = nil
            }
    }
    #endif

    private func clock(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds)) : 0
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Shrinks under the finger and springs back. Without motion it only fades.
private struct Press: ViewModifier {
    let isPressed: Bool
    let scale: CGFloat
    let opacity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.scaleEffect(isPressed && !reduceMotion ? scale : 1).opacity(isPressed ? opacity : 1)
            // Down at once, so that a quick tap is seen too.
            .animation(isPressed ? .easeOut(duration: 0.08) : .spring(response: 0.34, dampingFraction: 0.55), value: isPressed)
    }
}

/// Feedback of tapping a cover, a row or a text.
public struct PressableStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(isEnabled ? 1 : 0.5).modifier(Press(isPressed: configuration.isPressed, scale: 0.95, opacity: 0.75))
    }
}
public extension ButtonStyle where Self == PressableStyle { static var pressable: PressableStyle { .init() } }
#if os(tvOS)
/// The system shows there which one has the focus.
public extension PrimitiveButtonStyle where Self == PlainButtonStyle { static var touch: PlainButtonStyle { .init() } }
#else
public extension ButtonStyle where Self == PressableStyle { static var touch: PressableStyle { .init() } }
#endif

/// Wide "Play" and "Shuffle" buttons.
public struct PillStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    public init(prominent: Bool = false) { self.prominent = prominent }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            #if os(iOS)
            .frame(maxWidth: 320)
            #endif
            #if os(tvOS)
            // White is for the focused one.
            .foregroundStyle(focused ? AnyShapeStyle(.black) : AnyShapeStyle(.primary))
            .background(focused ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(prominent ? 0.28 : 0.12)), in: .capsule)
            #else
            .foregroundStyle(prominent ? AnyShapeStyle(Theme.background) : AnyShapeStyle(.primary))
            .background(prominent ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.12)), in: .capsule)
            #endif
            .scaleEffect(focused ? 1.06 : 1)
            .opacity(enabled ? 1 : 0.45)
            .modifier(Press(isPressed: configuration.isPressed, scale: 0.94, opacity: 0.85))
            .animation(Theme.quick, value: focused)
    }
}
public extension ButtonStyle where Self == PillStyle {
    static var pill: PillStyle { .init() }
    static var prominentPill: PillStyle { .init(prominent: true) }
}

/// Marks the song that is playing.
public struct PlayingIndicator: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public init(isPlaying: Bool) { self.isPlaying = isPlaying }
    public var body: some View {
        Image(systemName: "waveform")
            .symbolEffect(.variableColor.iterative, isActive: isPlaying && !reduceMotion)
            .foregroundStyle(Theme.accent)
            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
    }
}

/// Thin line at the bottom of a still.
public struct ProgressLine: View {
    let fraction: Double
    public init(_ fraction: Double) { self.fraction = fraction }
    public var body: some View {
        Capsule().fill(.white.opacity(0.35))
            .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, max(0, fraction))) } }
            .frame(height: 4)
            .accessibilityHidden(true)
    }
}

/// Title and a horizontal row of cards.
public struct Shelf<Content: View, Destination: View>: View {
    private let title: String
    private let content: Content
    private let more: Destination?

    public init(_ title: String, @ViewBuilder content: () -> Content) where Destination == EmptyView {
        self.title = title
        self.content = content()
        more = nil
    }
    /// `more` wraps the title in a link.
    public init(_ title: String, @ViewBuilder content: () -> Content, @ViewBuilder more: () -> Destination) {
        self.title = title
        self.content = content()
        self.more = more()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group { if let more { more } else { Text(title).font(.shelfTitle) } }
                .padding(.horizontal, Theme.margin)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Theme.gutter) { content.shelfItem() }
                    .padding(.horizontal, Theme.margin)
                    #if os(tvOS)
                    // Room for the focused card to grow.
                    .padding(.vertical, 24)
                    #endif
            }
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
    }
}

/// Title of a shelf that opens the whole list.
public struct ShelfLink: View {
    let title: String
    public init(_ title: String) { self.title = title }
    public var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.shelfTitle).foregroundStyle(.primary)
            Image(systemName: "chevron.right").font(.system(.footnote, weight: .bold)).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }
}

#if !os(tvOS)
/// Button that is only a symbol. The whole frame answers to touches: with `.plain` only the few
/// points of the symbol do, whatever frame or background is put around the button.
public struct IconButtonStyle: ButtonStyle {
    var width: CGFloat?
    var height: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
            .frame(minWidth: width, minHeight: height).contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4).modifier(Press(isPressed: configuration.isPressed, scale: 0.8, opacity: 0.6))
    }
}
public extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { icon() }
    static func icon(_ width: CGFloat? = 44, _ height: CGFloat = 44) -> IconButtonStyle { IconButtonStyle(width: width, height: height) }
}
#endif

/// Symbol that shares a row with others and answers in all its part of it.
public struct IconRowStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly).frame(maxWidth: .infinity, minHeight: 36).contentShape(.rect)
            .modifier(Press(isPressed: configuration.isPressed, scale: 0.85, opacity: 0.6))
    }
}
