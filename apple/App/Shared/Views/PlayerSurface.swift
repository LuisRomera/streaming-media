import AVKit
import MediaEngine
import SwiftUI

/// Picture in Picture of the video on screen.
@Observable
final class PictureInPicture: NSObject {
    private(set) var isPossible = false
    private(set) var isActive = false
    /// The person closed the floating window.
    @ObservationIgnored var onClose: () -> Void = {}
    #if !os(tvOS)
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var observer: NSKeyValueObservation?
    @ObservationIgnored private var restores = false

    func attach(_ layer: AVPlayerLayer) {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.delegate = self
        #if os(iOS)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        observer = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            Task { @MainActor in self?.isPossible = possible }
        }
    }
    func toggle() { isActive ? controller?.stopPictureInPicture() : controller?.startPictureInPicture() }
    #endif
}

#if !os(tvOS)
extension PictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            restores = false
            isActive = true
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        MainActor.assumeIsolated { isActive = false }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            restores = true
            isActive = false
        }
        done(true)
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isActive = false
            if !restores { onClose() }
        }
    }
}
#endif

/// The video itself, without controls.
struct PlayerSurface {
    let player: AVPlayer
    var pip: PictureInPicture?
    var fills = false
    /// Clockwise, in degrees.
    var rotation = 0

    #if os(macOS)
    typealias PlatformView = NSView
    #else
    typealias PlatformView = UIView
    #endif
    /// The video is a layer inside the view, so that it can be turned to any side and still fit.
    final class Surface: PlatformView {
        let playerLayer = AVPlayerLayer()
        private var rotation = 0
        override init(frame: CGRect) {
            super.init(frame: frame)
            #if os(macOS)
            wantsLayer = true
            layer?.addSublayer(playerLayer)
            #else
            layer.addSublayer(playerLayer)
            #endif
        }
        required init?(coder: NSCoder) { nil }

        func turn(to degrees: Int) {
            let new = (degrees % 360 + 360) % 360
            guard new != rotation else { return }
            rotation = new
            // Before the first layout there is nothing to animate.
            place(animated: window != nil && bounds.width > 0)
        }
        private func place(animated: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(!animated)
            CATransaction.setAnimationDuration(0.25)
            #if os(macOS)
            // Layers of a Mac view have their origin at the bottom.
            let angle = -CGFloat(rotation) * .pi / 180
            #else
            let angle = CGFloat(rotation) * .pi / 180
            #endif
            playerLayer.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            playerLayer.bounds = CGRect(origin: .zero, size: rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width))
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }
        #if os(macOS)
        override func layout() {
            super.layout()
            place(animated: false)
        }
        #else
        override func layoutSubviews() {
            super.layoutSubviews()
            place(animated: false)
        }
        #endif
    }

    @MainActor private func make() -> Surface {
        let view = Surface(frame: .zero)
        view.playerLayer.player = player
        #if !os(tvOS)
        pip?.attach(view.playerLayer)
        #endif
        return view
    }
    @MainActor private func update(_ view: Surface) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        view.turn(to: rotation)
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
    }
}
#if os(macOS)
extension PlayerSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> Surface { make() }
    func updateNSView(_ view: Surface, context: Context) { update(view) }
}
struct RoutePicker: NSViewRepresentable {
    var player: AVPlayer?
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.player = player
        return v
    }
    func updateNSView(_ v: AVRoutePickerView, context: Context) { v.player = player }
}
#else
extension PlayerSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> Surface { make() }
    func updateUIView(_ view: Surface, context: Context) { update(view) }
}
struct RoutePicker: UIViewRepresentable {
    var player: AVPlayer?
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = player != nil
        v.tintColor = .label
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
#endif

/// Invisible buttons that give a full screen view its keys, on Mac and with a keyboard on iPad.
struct KeyActions: View {
    let actions: [(KeyEquivalent, () -> Void)]
    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        ZStack {
            ForEach(actions.indices, id: \.self) { i in
                Button("", action: actions[i].1).keyboardShortcut(actions[i].0, modifiers: [])
            }
        }
        .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        #endif
    }
}
