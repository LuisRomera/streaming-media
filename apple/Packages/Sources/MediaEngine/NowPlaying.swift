import CoreModels
import Foundation
import MediaPlayer
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Position of a player, apart from the rest of its state: it changes several times per second and
/// only the views that show time should follow it.
@MainActor @Observable
public final class PlaybackClock {
    public var elapsed: Double = 0
    public var duration: Double = 0
    public init() {}
    public var fraction: Double { duration > 0 ? min(1, max(0, elapsed / duration)) : 0 }
}

/// Something the lock screen, Control Center, headphones or keyboard can control.
@MainActor
public protocol NowPlayingSource: AnyObject {
    var nowPlaying: NowPlayingInfo? { get }
    var skipsBySeconds: Bool { get }
    func play()
    func pause()
    func next()
    func previous()
    func seek(to seconds: Double)
}

public struct NowPlayingInfo: Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    public var elapsed: Double
    public var rate: Double
    public var isVideo: Bool
    /// A radio station: it has no end and can't be moved.
    public var isLive = false
}

/// Owns the system's playback controls and hands them to whichever player is active.
@MainActor
public final class NowPlayingCenter {
    public static let shared = NowPlayingCenter()
    private weak var source: (any NowPlayingSource)?
    private var artwork: MPMediaItemArtwork?
    private var registered = false

    public func activate(_ source: any NowPlayingSource) {
        if self.source !== source { artwork = nil }
        self.source = source
        register()
        let commands = MPRemoteCommandCenter.shared()
        commands.skipForwardCommand.isEnabled = source.skipsBySeconds
        commands.skipBackwardCommand.isEnabled = source.skipsBySeconds
        commands.nextTrackCommand.isEnabled = !source.skipsBySeconds
        commands.previousTrackCommand.isEnabled = !source.skipsBySeconds
        commands.changePlaybackPositionCommand.isEnabled = source.nowPlaying?.isLive != true
        update()
    }
    public func deactivate(_ source: any NowPlayingSource) {
        guard self.source === source else { return }
        self.source = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    public func setArtwork(_ image: CGImage?, for source: any NowPlayingSource) {
        guard self.source === source else { return }
        artwork = image.map(Self.artwork)
        update()
    }
    /// The system asks for the image from its own threads.
    private nonisolated static func artwork(_ image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.width, height: image.height)
        #if os(macOS)
        return MPMediaItemArtwork(boundsSize: size) { _ in NSImage(cgImage: image, size: size) }
        #else
        return MPMediaItemArtwork(boundsSize: size) { _ in UIImage(cgImage: image) }
        #endif
    }

    public func update() {
        guard let info = source?.nowPlaying else { return }
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.artist,
            MPMediaItemPropertyAlbumTitle: info.album,
            MPMediaItemPropertyPlaybackDuration: info.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: info.rate,
            MPNowPlayingInfoPropertyMediaType: (info.isVideo ? MPNowPlayingInfoMediaType.video : .audio).rawValue,
        ]
        if info.isLive {
            values[MPNowPlayingInfoPropertyIsLiveStream] = true
            values[MPMediaItemPropertyPlaybackDuration] = nil
        }
        if let artwork { values[MPMediaItemPropertyArtwork] = artwork }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = values
        #if os(macOS)
        center.playbackState = info.rate > 0 ? .playing : .paused
        #endif
    }

    private func register() {
        guard !registered else { return }
        registered = true
        let c = MPRemoteCommandCenter.shared()
        c.skipForwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.preferredIntervals = [15]
        on(c.playCommand) { s, _ in s.play() }
        on(c.pauseCommand) { s, _ in s.pause() }
        on(c.togglePlayPauseCommand) { s, _ in (s.nowPlaying?.rate ?? 0) > 0 ? s.pause() : s.play() }
        on(c.nextTrackCommand) { s, _ in s.next() }
        on(c.previousTrackCommand) { s, _ in s.previous() }
        on(c.skipForwardCommand) { s, _ in s.seek(to: (s.nowPlaying?.elapsed ?? 0) + 15) }
        on(c.skipBackwardCommand) { s, _ in s.seek(to: (s.nowPlaying?.elapsed ?? 0) - 15) }
        on(c.changePlaybackPositionCommand) { s, time in if let time { s.seek(to: time) } }
    }
    private func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (any NowPlayingSource, Double?) -> Void) {
        command.addTarget { [weak self] event in
            let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            // Commands arrive on the main thread.
            return MainActor.assumeIsolated {
                guard let source = self?.source, source.nowPlaying != nil else { return .noActionableNowPlayingItem }
                action(source, time)
                return .success
            }
        }
    }
}
