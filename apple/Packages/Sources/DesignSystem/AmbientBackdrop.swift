import ImagePipeline
import SwiftUI

/// Soft drifting colors taken from an artwork.
///
/// It draws a few radial gradients instead of blurring the cover, which costs very little, and
/// stops when nobody would see it or the person asked for less motion or battery use.
public struct AmbientBackdrop: View {
    private let palette: Palette?
    private let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var visible = false

    public init(_ palette: Palette?, isActive: Bool = true) {
        self.palette = palette
        self.isActive = isActive
    }

    public var body: some View {
        let palette = palette ?? Palette(colors: [])
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !isActive || reduceMotion || lowPower || phase != .active || !visible)) { timeline in
            // Large numbers lose precision in the sines below.
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas(opaque: true, rendersAsynchronously: true) { context, size in
                let frame = CGRect(origin: .zero, size: size)
                context.fill(Path(frame), with: .color(Color(palette.primary.limited(to: 0.10))))
                for i in 0..<4 {
                    let angle = t * (0.05 + Double(i) * 0.012) + Double(i) * 1.7
                    let center = CGPoint(x: size.width * (0.5 + 0.42 * cos(angle)), y: size.height * (0.42 + 0.36 * sin(angle * 0.8 + Double(i))))
                    let radius = max(size.width, size.height) * (0.62 - Double(i) * 0.06)
                    let color = Color(palette.color(i).limited(to: 0.26))
                    context.fill(Path(frame), with: .radialGradient(
                        Gradient(stops: [.init(color: color.opacity(0.95), location: 0), .init(color: color.opacity(0.45), location: 0.45), .init(color: color.opacity(0), location: 1)]),
                        center: center, startRadius: 0, endRadius: radius))
                }
                // Keeps white text readable at the bottom, where the controls are.
                context.fill(Path(frame), with: .linearGradient(Gradient(colors: [.black.opacity(0.05), .black.opacity(0.35)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }
}
