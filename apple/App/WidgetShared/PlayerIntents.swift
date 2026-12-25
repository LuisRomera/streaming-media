import AppIntents
import Foundation

/// What the buttons of the widgets do to the player.
nonisolated enum PlayerAction: Sendable, Equatable {
    case toggle, play, pause, stop, next, previous, shuffle, repeatMode
    case jump(UUID)
    /// Fraction of the song.
    case seek(Double)
}

/// The system runs these intents in the app, opening it in the background if needed. The app says how.
enum PlayerActions {
    static var perform: @MainActor (PlayerAction) async -> Void = { _ in }
}

// The system can't build an enumeration with values, so there is one intent for each kind.

nonisolated enum PlayerButton: String, AppEnum {
    case toggle, play, pause, stop, next, previous, shuffle, repeatMode
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playback Button"
    static let caseDisplayRepresentations: [PlayerButton: DisplayRepresentation] = [
        .toggle: "Play or Pause", .play: "Play", .pause: "Pause", .stop: "Stop", .next: "Next", .previous: "Previous", .shuffle: "Shuffle", .repeatMode: "Repeat",
    ]
    var action: PlayerAction {
        switch self {
        case .toggle: .toggle
        case .play: .play
        case .pause: .pause
        case .stop: .stop
        case .next: .next
        case .previous: .previous
        case .shuffle: .shuffle
        case .repeatMode: .repeatMode
        }
    }
}

struct ControlPlayerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Control Music"
    static let description = IntentDescription("Plays, pauses or changes the song in Streaming Media.")
    @Parameter(title: "Button") var button: PlayerButton
    init() {}
    init(_ button: PlayerButton) { self.button = button }
    func perform() async throws -> some IntentResult {
        await PlayerActions.perform(button.action)
        return .result()
    }
}

struct PlaySongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a Song of the Queue"
    static let isDiscoverable = false
    @Parameter(title: "Song") var song: String
    init() {}
    init(_ id: UUID) { song = id.uuidString }
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: song) { await PlayerActions.perform(.jump(id)) }
        return .result()
    }
}

struct SeekIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Move Within the Song"
    static let isDiscoverable = false
    @Parameter(title: "Position") var fraction: Double
    init() {}
    init(_ fraction: Double) { self.fraction = fraction }
    func perform() async throws -> some IntentResult {
        await PlayerActions.perform(.seek(fraction))
        return .result()
    }
}
