import AppIntents
import CoreModels
import SwiftUI
import WidgetData
import WidgetKit

/// A player as those of the late nineties: grey metal, green numbers, bars that jump and the list under it.
struct RetroPlayerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.retro, provider: PlayerProvider()) { RetroPlayerWidgetView(player: $0.player, date: $0.date) }
            .configurationDisplayName("Retro Player").description("A player from the nineties. The larger ones have the playlist too.")
            .supportedFamilies([.systemMedium, .systemLarge] + WidgetFamily.page)
            .contentMarginsDisabled()
            // Without its metal it would be nothing.
            .containerBackgroundRemovable(false)
    }
}
struct RetroPlayerWidgetView: View {
    let player: WidgetPlayer?
    let date: Date
    @Environment(\.widgetFamily) private var family
    var body: some View {
        RetroPlayerContent(player: player, date: date, showsList: family != .systemMedium, isPage: family.isPage)
            .widgetURL(WidgetLink.retroPlayer.url)
            .containerBackground(for: .widget) { Retro.metal }
    }
}

enum Retro {
    static let green = Color(red: 0.0, green: 0.93, blue: 0.13), dim = Color(red: 0.0, green: 0.93, blue: 0.13).opacity(0.13)
    static let gold = Color(red: 0.86, green: 0.72, blue: 0.4)
    static let screen = Color(red: 0.02, green: 0.025, blue: 0.04)
    static let light = Color(red: 0.55, green: 0.57, blue: 0.68), dark = Color(red: 0.07, green: 0.07, blue: 0.12)
    static let metal = LinearGradient(colors: [Color(red: 0.27, green: 0.28, blue: 0.38), Color(red: 0.17, green: 0.175, blue: 0.26)], startPoint: .top, endPoint: .bottom)
    static let key = LinearGradient(colors: [Color(red: 0.8, green: 0.82, blue: 0.88), Color(red: 0.55, green: 0.57, blue: 0.66)], startPoint: .top, endPoint: .bottom)
    static func type(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// Edge with the light coming from the top left. Sunken for screens, raised for keys.
private struct Bevel: ViewModifier {
    let isSunken: Bool
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { g in
                let (w, h) = (g.size.width, g.size.height)
                Path { p in p.move(to: CGPoint(x: 0.5, y: h - 0.5)); p.addLine(to: CGPoint(x: 0.5, y: 0.5)); p.addLine(to: CGPoint(x: w - 0.5, y: 0.5)) }.stroke(isSunken ? Retro.dark : .white.opacity(0.85), lineWidth: 1)
                Path { p in p.move(to: CGPoint(x: 0.5, y: h - 0.5)); p.addLine(to: CGPoint(x: w - 0.5, y: h - 0.5)); p.addLine(to: CGPoint(x: w - 0.5, y: 0.5)) }.stroke(isSunken ? Retro.light.opacity(0.7) : Retro.dark, lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }
}
private extension View {
    func sunken() -> some View { modifier(Bevel(isSunken: true)) }
    func raised() -> some View { modifier(Bevel(isSunken: false)) }
}

struct RetroPlayerContent: View {
    let player: WidgetPlayer?
    let date: Date
    let showsList: Bool
    /// Larger keys and rows, for the size of a whole page.
    var isPage = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                TitleBar(text: "STREAMING MEDIA")
                HStack(spacing: 6) {
                    timePanel.frame(width: isPage ? 146 : 112)
                    infoPanel
                }
                .frame(maxHeight: isPage ? 92 : showsList ? 66 : .infinity).invalidatableContent()
                SeekBar(fraction: player?.fraction(at: date) ?? 0, isEnabled: player?.current != nil && player?.isLive != true, height: isPage ? 22 : 17)
                transport
            }
            .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, showsList ? 8 : 11)
            if showsList { playlist }
        }
        .environment(\.colorScheme, .dark)
    }

    private var isPlaying: Bool { player?.isPlaying == true && (player?.end ?? date) > date }

    /// State, time and bars.
    private var timePanel: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: player == nil ? "stop.fill" : isPlaying ? "play.fill" : "pause.fill").font(.system(size: 10)).foregroundStyle(Retro.green)
                Spacer(minLength: 0)
                ZStack(alignment: .trailing) {
                    // The segments that are off.
                    Text("88:88").foregroundStyle(Retro.dim)
                    if let player, player.current != nil { PlayerClock(player: player, date: date).foregroundStyle(Retro.green) } else { Text("--:--").foregroundStyle(Retro.green.opacity(0.5)) }
                }
                .font(Retro.type(isPage ? 32 : 24, .heavy)).multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.6)
                .shadow(color: Retro.green.opacity(0.55), radius: 3)
            }
            Spectrum(seed: UInt64(truncatingIfNeeded: player?.current?.id ?? 0), step: isPlaying ? Int(date.timeIntervalSince1970) : nil)
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(Retro.screen).sunken()
        .accessibilityElement(children: .combine)
    }

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(line).font(Retro.type(isPage ? 13 : 11)).foregroundStyle(Retro.green).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 5)
                .background(Retro.screen).sunken()
            Spacer(minLength: 3)
            HStack(spacing: 5) {
                number(player?.kbps.map(String.init), "kbps", "888")
                number(player?.kHz.map { String(Int($0)) }, "kHz", "88")
                Spacer(minLength: 0)
                if let ext = player?.isLive == true ? "Live" : player?.current?.ext { Text(ext.uppercased()).font(Retro.type(8, .heavy)).foregroundStyle(Retro.gold) }
            }
            Spacer(minLength: 3)
            HStack(spacing: 8) {
                lamp("MONO", player?.channels == 1)
                lamp("STEREO", (player?.channels ?? 0) > 1)
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity)
    }
    private var line: String {
        guard let player, let t = player.current else { return "PLAY SOMETHING IN THE APP" }
        let number = player.offset + player.index + 1
        return (player.isLive ? "\(number). \(t.title) - \(player.detail)" : "\(number). \(t.artist) - \(t.title)").uppercased()
    }
    private func number(_ value: String?, _ unit: String, _ off: String) -> some View {
        HStack(spacing: 3) {
            ZStack(alignment: .trailing) {
                Text(off).foregroundStyle(Retro.dim)
                Text(value ?? "").foregroundStyle(Retro.green)
            }
            .font(Retro.type(10)).fixedSize().padding(.horizontal, 3).padding(.vertical, 1).background(Retro.screen).sunken()
            Text(unit).font(Retro.type(8, .semibold)).foregroundStyle(.white.opacity(0.75)).fixedSize()
        }
        .opacity(value == nil ? 0.6 : 1).accessibilityElement(children: .ignore).accessibilityLabel(value.map { "\($0) \(unit)" } ?? "")
    }
    private func lamp(_ text: String, _ on: Bool) -> some View {
        Text(text).font(Retro.type(8, .heavy)).foregroundStyle(on ? AnyShapeStyle(Retro.green) : AnyShapeStyle(.black.opacity(0.45))).shadow(color: on ? Retro.green.opacity(0.6) : .clear, radius: 2)
            .accessibilityHidden(!on)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            HStack(spacing: 1) {
                key(.previous, "backward.end.fill", "Previous")
                key(.play, "play.fill", "Play")
                key(.pause, "pause.fill", "Pause")
                key(.stop, "stop.fill", "Stop")
                key(.next, "forward.end.fill", "Next")
            }
            Spacer(minLength: 6)
            HStack(spacing: 3) {
                toggle(.shuffle, "SHUF", player?.isShuffled == true, "Shuffle")
                toggle(.repeatMode, player?.repeatMode == "one" ? "REP 1" : "REP", (player?.repeatMode ?? "off") != "off", "Repeat")
            }
        }
        .frame(height: isPage ? 46 : 34)
    }
    private func key(_ button: PlayerButton, _ symbol: String, _ label: String) -> some View {
        Button(intent: ControlPlayerIntent(button)) {
            Image(systemName: symbol).font(.system(size: isPage ? 15 : 11, weight: .black)).foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22))
                .frame(maxWidth: isPage ? 48 : 42, maxHeight: .infinity).background(Retro.key).raised().contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
    private func toggle(_ button: PlayerButton, _ text: String, _ on: Bool, _ label: String) -> some View {
        Button(intent: ControlPlayerIntent(button)) {
            HStack(spacing: 3) {
                Rectangle().fill(on ? Retro.green : Color(red: 0.1, green: 0.22, blue: 0.12)).frame(width: 5, height: 5).shadow(color: on ? Retro.green : .clear, radius: 2)
                Text(text).font(Retro.type(8, .heavy)).foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22)).fixedSize()
            }
            .padding(.horizontal, 5).frame(maxHeight: .infinity).background(Retro.key).raised().contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(on ? "On" : "Off")
    }

    // Playlist

    private var playlist: some View {
        VStack(spacing: 6) {
            TitleBar(text: "PLAYLIST")
            GeometryReader { g in
                let queue = player?.queue ?? [], index = player?.index ?? 0, height: CGFloat = isPage ? 30 : 23
                let rows = max(1, Int((g.size.height - 6) / height)), first = max(0, min(index - 2, queue.count - rows))
                VStack(spacing: 0) {
                    ForEach(Array(queue.enumerated()).dropFirst(first).prefix(rows), id: \.element.id) { i, entry in row(i, entry, i == index).frame(height: height) }
                }
                .padding(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Retro.screen).sunken()
            }
            HStack {
                Text(player.map { Formatting.count(Int64($0.total), $0.isLive ? "station" : "track") } ?? "empty")
                Spacer()
                if let player, let track = player.current { Text(player.isLive ? track.artist : "\(Formatting.clock(player.duration)) · \(track.album)").lineLimit(1) }
            }
            .font(Retro.type(9)).foregroundStyle(Retro.green)
            .padding(.horizontal, 6).padding(.vertical, 4).background(Retro.screen).sunken()
        }
        .padding(.horizontal, 12).padding(.bottom, 13)
    }
    private func row(_ i: Int, _ entry: WidgetPlayer.Entry, _ isCurrent: Bool) -> some View {
        Button(intent: PlaySongIntent(entry.id)) {
            HStack(spacing: 6) {
                Text("\((player?.offset ?? 0) + i + 1). " + (entry.track.isLive ? entry.track.title : "\(entry.track.artist) - \(entry.track.title)")).lineLimit(1)
                Spacer(minLength: 0)
                Text(entry.track.isLive ? "LIVE" : Formatting.clock(entry.track.seconds)).fixedSize()
            }
            .font(Retro.type(isPage ? 12.5 : 11, isCurrent ? .bold : .medium)).foregroundStyle(isCurrent ? .white : Retro.green)
            .padding(.horizontal, 4).frame(maxHeight: .infinity).background(isCurrent ? Color(red: 0.05, green: 0.12, blue: 0.62) : .clear).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct TitleBar: View {
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            lines
            Text(text).font(Retro.type(9, .heavy)).kerning(1).foregroundStyle(.white.opacity(0.92)).fixedSize()
            lines
        }
        .frame(height: 11).accessibilityHidden(true)
    }
    private var lines: some View {
        VStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(spacing: 0) { Rectangle().fill(Retro.gold).frame(height: 1); Rectangle().fill(.black.opacity(0.6)).frame(height: 1) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Each part of the bar moves the song there.
private struct SeekBar: View {
    let fraction: Double
    let isEnabled: Bool
    let height: CGFloat
    private let parts = 12
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.14), Color(red: 0.2, green: 0.21, blue: 0.32)], startPoint: .top, endPoint: .bottom)).sunken()
                if isEnabled {
                    Rectangle().fill(LinearGradient(colors: [Color(red: 0.98, green: 0.88, blue: 0.6), Color(red: 0.62, green: 0.48, blue: 0.2)], startPoint: .top, endPoint: .bottom))
                        .overlay { HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(.black.opacity(0.35)).frame(width: 1) } }.padding(.vertical, 2) }
                        .raised().frame(width: 28).offset(x: (g.size.width - 28) * fraction)
                    HStack(spacing: 0) {
                        ForEach(0..<parts, id: \.self) { i in
                            Button(intent: SeekIntent(i == 0 ? 0 : (Double(i) + 0.5) / Double(parts))) { Color.clear.contentShape(.rect) }.buttonStyle(.plain)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(height: height)
    }
}

/// Bars drawn from the song and the moment. Widgets can't listen to the sound nor move all the time.
private struct Spectrum: View {
    let seed: UInt64
    /// Nil when nothing plays.
    let step: Int?
    var body: some View {
        Canvas { context, size in
            let bars = 19, gap: CGFloat = 1, width = (size.width - gap * CGFloat(bars - 1)) / CGFloat(bars), cell: CGFloat = 2, cells = max(1, Int(size.height / cell))
            // One path for each color, instead of hundreds of rectangles.
            var rows = [Path](repeating: Path(), count: cells), peaks = Path()
            for bar in 0..<bars {
                let x = CGFloat(bar) * (width + gap), level = step.map { height(bar, $0) } ?? 0, lit = Int((Double(cells) * level).rounded())
                for c in 0..<min(cells, max(1, lit)) { rows[c].addRect(CGRect(x: x, y: size.height - CGFloat(c + 1) * cell, width: width, height: cell - 0.6)) }
                if let step {
                    let peak = min(cells - 1, lit + 1 + Int(noise(bar, step &+ 7) * 3))
                    peaks.addRect(CGRect(x: x, y: size.height - CGFloat(peak + 1) * cell, width: width, height: 1))
                }
            }
            for (c, row) in rows.enumerated() where !row.isEmpty {
                let at = Double(c) / Double(cells)
                context.fill(row, with: .color(step == nil ? Retro.green.opacity(0.35) : Color(hue: at < 0.45 ? 0.33 : max(0, 0.33 - (at - 0.45) * 0.62), saturation: 0.95, brightness: 0.95)))
            }
            context.fill(peaks, with: .color(.white.opacity(0.75)))
        }
        .accessibilityHidden(true)
    }
    /// More in the low notes, as in most music.
    private func height(_ bar: Int, _ step: Int) -> Double {
        let slope = 0.95 - 0.55 * Double(bar) / 19
        return min(1, max(0.08, slope * (0.35 + 0.65 * noise(bar, step)) + 0.12 * noise(bar / 3, step &+ 3) - 0.05))
    }
    private func noise(_ a: Int, _ b: Int) -> Double {
        var x = seed &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(truncatingIfNeeded: a) &* 0xBF58_476D_1CE4_E5B9 ^ UInt64(truncatingIfNeeded: b) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 30; x &*= 0xBF58_476D_1CE4_E5B9; x ^= x >> 27; x &*= 0x94D0_49BB_1331_11EB; x ^= x >> 31
        return Double(x % 1000) / 1000
    }
}
