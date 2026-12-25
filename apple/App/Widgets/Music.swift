import AppIntents
import CoreModels
import DesignSystem
import SwiftUI
import WidgetData
import WidgetKit

/// The cover from edge to edge, melting into its own colors, with the buttons on glass and what comes next below.
struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.music, provider: PlayerProvider(isStill: false)) { MusicWidgetView(player: $0.player, date: $0.date) }
            .configurationDisplayName("Music").description("The cover from edge to edge. The larger ones also show what comes next.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge] + WidgetFamily.page)
            .contentMarginsDisabled()
    }
}
struct MusicWidgetView: View {
    let player: WidgetPlayer?
    let date: Date
    @Environment(\.widgetFamily) private var family
    var body: some View { MusicContent(player: player, date: date, family: family) }
}

struct MusicContent: View {
    let player: WidgetPlayer?
    let date: Date
    let family: WidgetFamily

    var body: some View {
        Group {
            if let player, let track = player.current {
                switch family {
                case .systemSmall: small(player, track)
                case .systemMedium: medium(player, track)
                default: large(player, track)
                }
            } else { EmptyWidget(title: "Nothing Playing", message: "Play something in the app and control it from here.", symbol: "music.note").padding() }
        }
        .foregroundStyle(.white)
        .widgetURL(WidgetLink.player.url)
        .containerBackground(for: .widget) {
            ZStack {
                if player?.cover != nil { StoredImage(name: player?.cover).scaleEffect(1.6).blur(radius: 40).saturation(1.35) } else {
                    LinearGradient(colors: [Color(red: 0.3, green: 0.25, blue: 0.75), Color(red: 0.08, green: 0.1, blue: 0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                LinearGradient(colors: [.black.opacity(0.18), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    // Sizes ------------------------------------------------------------------------------

    private func small(_ player: WidgetPlayer, _ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                PlayToggle(isPlaying: player.isPlaying, side: 40).shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            }
            Spacer(minLength: 6)
            title(player, track, .headline, .caption)
            line(player).padding(.top, 9)
        }
        .padding(14)
        .background {
            // The sign of a station already has its name, so only its colors are used.
            if !player.isLive, player.cover != nil {
                StoredImage(name: player.cover, symbol: "music.note")
                    .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom) }
            }
        }
    }

    private func medium(_ player: WidgetPlayer, _ track: Track) -> some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                cover(player, fades: .trailing).padding(player.isLive ? 14 : 0).frame(width: g.size.height * (player.isLive ? 1 : 1.06), height: g.size.height)
                VStack(alignment: .leading, spacing: 0) {
                    title(player, track, .title3, .subheadline)
                    Spacer(minLength: 6)
                    line(player)
                    Spacer(minLength: 8)
                    controls(player, height: 50, showsModes: false)
                }
                .padding(.vertical, 16).padding(.trailing, 16).padding(.leading, player.isLive ? 0 : 2)
            }
        }
    }

    private func large(_ player: WidgetPlayer, _ track: Track) -> some View {
        let isPage = family.isPage, next = player.queue.dropFirst(player.index + 1).prefix(isPage ? 4 : 2)
        return VStack(spacing: 0) {
            cover(player, fades: .bottom).padding(player.isLive ? 18 : 0).frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                title(player, track, isPage ? .title : .title2, isPage ? .title3 : .subheadline)
                line(player, showsTimes: true).padding(.top, isPage ? 16 : 10)
                controls(player, height: isPage ? 66 : 54, showsModes: true).padding(.top, isPage ? 16 : 10)
                if !next.isEmpty {
                    VStack(spacing: 0) { ForEach(next) { row($0, isPage) } }.padding(.top, isPage ? 14 : 7)
                }
            }
            .padding(.horizontal, isPage ? 20 : 16).padding(.bottom, isPage ? 16 : 10).padding(.top, player.isLive ? 0 : isPage ? -46 : -34)
        }
    }

    // Pieces -----------------------------------------------------------------------------

    private func title(_ player: WidgetPlayer, _ track: Track, _ first: Font, _ second: Font) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(track.title).font(first.weight(.bold)).minimumScaleFactor(0.8).invalidatableContent()
            Text(player.detail).font(second.weight(.medium)).opacity(0.75)
        }
        .lineLimit(1).shadow(color: .black.opacity(0.3), radius: 6)
    }

    @ViewBuilder private func cover(_ player: WidgetPlayer, fades edge: Edge) -> some View {
        let image = StoredImage(name: player.cover, symbol: "music.note")
        if player.isLive {
            image.aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 18, style: .continuous)).shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        } else {
            image.mask { LinearGradient(stops: [.init(color: .black, location: 0.5), .init(color: .clear, location: 1)], startPoint: edge == .bottom ? .top : .leading, endPoint: edge == .bottom ? .bottom : .trailing) }
        }
    }

    @ViewBuilder private func line(_ player: WidgetPlayer, showsTimes: Bool = false) -> some View {
        if player.isLive { LiveLine() } else {
            VStack(spacing: 4) {
                PlayerProgress(player: player, date: date, tint: .white)
                if showsTimes {
                    HStack {
                        PlayerClock(player: player, date: date)
                        Spacer()
                        Text(Formatting.clock(player.duration))
                    }
                    .font(.caption2.weight(.medium).monospacedDigit()).opacity(0.7)
                }
            }
        }
    }

    private func controls(_ player: WidgetPlayer, height: CGFloat, showsModes: Bool) -> some View {
        HStack(spacing: 0) {
            if showsModes {
                button(.shuffle, "shuffle", "Shuffle", height * 0.3).opacity(player.isShuffled ? 1 : 0.5).accessibilityValue(player.isShuffled ? "On" : "Off")
            }
            button(.previous, "backward.fill", "Previous", height * 0.36)
            PlayToggle(isPlaying: player.isPlaying, side: height - 10)
            button(.next, "forward.fill", "Next", height * 0.36)
            if showsModes {
                button(.repeatMode, player.repeatMode == "one" ? "repeat.1" : "repeat", "Repeat", height * 0.3).opacity(player.repeatMode == "off" ? 0.5 : 1).accessibilityValue(player.repeatMode)
            }
        }
        .padding(5).frame(maxWidth: .infinity).frame(height: height)
        .background {
            Capsule().fill(.white.opacity(0.16))
                .overlay { Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.06), .white.opacity(0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8) }
        }
    }
    private func button(_ what: PlayerButton, _ symbol: String, _ label: String, _ size: CGFloat) -> some View {
        Button(intent: ControlPlayerIntent(what)) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func row(_ entry: WidgetPlayer.Entry, _ isPage: Bool) -> some View {
        Button(intent: PlaySongIntent(entry.id)) {
            HStack(spacing: 8) {
                Text(entry.track.title).font((isPage ? Font.subheadline : .footnote).weight(.semibold)).layoutPriority(1)
                Text(entry.track.artist).font(isPage ? .subheadline : .footnote).opacity(0.6)
                Spacer(minLength: 0)
                if !entry.track.isLive { Text(Formatting.clock(entry.track.seconds)).font(.caption.monospacedDigit()).opacity(0.6).fixedSize() }
            }
            .lineLimit(1).frame(height: isPage ? 36 : 26).contentShape(.rect)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5) }
        }
        .buttonStyle(.plain).accessibilityHint("Plays it now")
    }
}
