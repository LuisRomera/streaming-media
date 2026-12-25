import AppIntents
import CoreModels
import DesignSystem
import SwiftUI
import WidgetData
import WidgetKit

struct PlayerEntry: TimelineEntry {
    var date: Date
    var player: WidgetPlayer?
}
struct PlayerProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlayerEntry { PlayerEntry(date: .now, player: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (PlayerEntry) -> Void) {
        completion(PlayerEntry(date: .now, player: WidgetStore.shared?.load(.player) ?? (context.isPreview ? .sample : nil)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PlayerEntry>) -> Void) {
        let now = Date.now
        guard let player: WidgetPlayer = WidgetStore.shared?.load(.player) else { return completion(Timeline(entries: [PlayerEntry(date: now)], policy: .never)) }
        var entries = player.moments(from: now).map { PlayerEntry(date: $0, player: player) }
        // The app sends the next song before this. If it doesn't, nothing is playing any more.
        if player.isPlaying { entries.append(PlayerEntry(date: max(now, player.end).addingTimeInterval(3), player: player.stopped(at: player.end))) }
        completion(Timeline(entries: entries, policy: .never))
    }
}
extension WidgetPlayer {
    static let sample: WidgetPlayer = {
        let songs = [("First Light", 53.0), ("Tidewater", 214), ("Lanterns", 245), ("Slow Ferry", 192), ("Salt Air", 178), ("Snow Road", 203), ("Postmark", 231), ("Quiet House", 187)]
        let queue = songs.map { Entry(id: UUID(), track: Track(id: 1, title: $0.0, artist: "Marlowe Finch", album: "Harbor Songs", durationMs: Int64($0.1 * 1000), ext: "flac")) }
        return WidgetPlayer(server: UUID(), queue: queue, index: 2, isPlaying: false, elapsed: 84, isShuffled: false, repeatMode: "all", kbps: 912, kHz: 44.1, channels: 2)
    }()
}

/// Time of the song, which moves by itself while it plays.
struct PlayerClock: View {
    let player: WidgetPlayer
    let date: Date
    var body: some View {
        if player.isPlaying, player.end > date {
            Text(timerInterval: player.start...player.end, countsDown: false)
        } else { Text(Formatting.clock(player.elapsed(at: date))) }
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.nowPlaying, provider: PlayerProvider()) { NowPlayingWidgetView(player: $0.player, date: $0.date) }
            .configurationDisplayName("Now Playing").description("The song that plays, with its buttons. When nothing plays, it goes on with the last one.")
            #if os(iOS)
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular] + WidgetFamily.page)
            #endif
            .contentMarginsDisabled()
    }
}
struct NowPlayingWidgetView: View {
    let player: WidgetPlayer?
    let date: Date
    @Environment(\.widgetFamily) private var family
    var body: some View { NowPlayingContent(player: player, date: date, family: family) }
}
struct NowPlayingContent: View {
    let player: WidgetPlayer?
    let date: Date
    let family: WidgetFamily

    var body: some View {
        Group {
            if let player, let track = player.current {
                switch family {
                #if os(iOS)
                case .accessoryCircular:
                    Button(intent: ControlPlayerIntent(.toggle)) {
                        Gauge(value: player.fraction(at: date)) { EmptyView() } currentValueLabel: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                            .gaugeStyle(.accessoryCircularCapacity)
                    }
                    .buttonStyle(.plain).accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                case .accessoryRectangular:
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.headline).widgetAccentable()
                            Text(track.artist).font(.caption)
                            Gauge(value: player.fraction(at: date)) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity)
                        }
                        .lineLimit(1)
                        Button(intent: ControlPlayerIntent(.toggle)) { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 34).frame(maxHeight: .infinity) }
                            .buttonStyle(.plain).accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    }
                #endif
                case .systemSmall: small(player, track)
                case .systemMedium: medium(player, track)
                default: large(player, track)
                }
            } else { EmptyWidget(title: "Nothing Playing", message: "Play something in the app and control it from here.", symbol: "music.note").padding() }
        }
        .widgetURL(WidgetLink.player.url)
        .containerBackground(for: .widget) {
            // The colors of the cover, as in the player of the app.
            ZStack {
                Color.black
                if player?.cover != nil { StoredImage(name: player?.cover).scaleEffect(1.5).blur(radius: 32).opacity(0.75) } else { LinearGradient(colors: [Color(red: 0.13, green: 0.2, blue: 0.4), .black], startPoint: .top, endPoint: .bottom) }
                Color.black.opacity(0.28)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func small(_ player: WidgetPlayer, _ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                StoredImage(name: player.cover, symbol: "music.note").frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 10, style: .continuous))
                Spacer()
                button(.toggle, player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", 40, filled: true)
            }
            Spacer(minLength: 6)
            Text(track.title).font(.subheadline.weight(.bold)).lineLimit(1)
            Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            ProgressBar(fraction: player.fraction(at: date)).padding(.top, 8)
        }
        .foregroundStyle(.white).padding(14)
    }
    private func medium(_ player: WidgetPlayer, _ track: Track) -> some View {
        HStack(spacing: 14) {
            StoredImage(name: player.cover, symbol: "music.note").aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.headline).lineLimit(1)
                Text(track.artist).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    button(.previous, "backward.fill", "Previous", 40)
                    Spacer()
                    button(.toggle, player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", 46, filled: true)
                    Spacer()
                    button(.next, "forward.fill", "Next", 40)
                }
                Spacer(minLength: 6)
                position(player)
            }
        }
        .foregroundStyle(.white).padding(14)
    }
    /// The cover takes what the rest leaves.
    private func large(_ player: WidgetPlayer, _ track: Track) -> some View {
        VStack(spacing: 0) {
            StoredImage(name: player.cover, symbol: "music.note").aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).font(family.isPage ? .title2.weight(.bold) : .headline)
                Text(track.artist).font(family.isPage ? .body : .subheadline).foregroundStyle(.white.opacity(0.7))
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, family.isPage ? 16 : 10)
            position(player)
            HStack(spacing: 0) {
                button(.shuffle, "shuffle", "Shuffle", 38).opacity(player.isShuffled ? 1 : 0.5).accessibilityValue(player.isShuffled ? "On" : "Off")
                Spacer()
                button(.previous, "backward.fill", "Previous", family.isPage ? 56 : 44)
                Spacer()
                button(.toggle, player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play", family.isPage ? 66 : 50, filled: true)
                Spacer()
                button(.next, "forward.fill", "Next", family.isPage ? 56 : 44)
                Spacer()
                button(.repeatMode, player.repeatMode == "one" ? "repeat.1" : "repeat", "Repeat", 38).opacity(player.repeatMode == "off" ? 0.5 : 1).accessibilityValue(player.repeatMode)
            }
            .padding(.top, family.isPage ? 14 : 6)
        }
        .foregroundStyle(.white).padding(family.isPage ? 20 : 16)
    }
    private func position(_ player: WidgetPlayer) -> some View {
        VStack(spacing: 4) {
            ProgressBar(fraction: player.fraction(at: date))
            HStack {
                PlayerClock(player: player, date: date)
                Spacer()
                Text(Formatting.clock(player.duration))
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
        }
    }
    private func button(_ what: PlayerButton, _ symbol: String, _ label: String, _ side: CGFloat, filled: Bool = false) -> some View {
        Button(intent: ControlPlayerIntent(what)) {
            Image(systemName: symbol).font(.system(size: side * 0.42, weight: .bold)).frame(width: side, height: side)
                .foregroundStyle(filled ? .black : .white).background { if filled { Circle().fill(.white) } }.contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}
