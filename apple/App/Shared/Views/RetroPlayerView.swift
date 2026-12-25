import CoreModels
import DesignSystem
import MediaEngine
import SwiftUI

/// Full-screen Winamp-inspired player for the app, matching the Retro Player widget.
struct RetroPlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubbing: Double?

    var body: some View {
        let audio = app.audio
        let track = audio.current
        let duration = max(audio.clock.duration, track?.seconds ?? 0)
        let elapsed = scrubbing ?? audio.clock.elapsed
        let fraction = duration > 0 ? min(1, max(0, elapsed / duration)) : 0

        VStack(spacing: 0) {
            VStack(spacing: 10) {
                headerBar
                HStack(spacing: 8) {
                    timePanel(elapsed: elapsed, track: track, isPlaying: audio.isPlaying)
                        .frame(width: 148)
                    infoPanel(audio: audio, track: track)
                }
                .frame(height: 86)

                seekBar(fraction: fraction, duration: duration, isEnabled: track != nil && !audio.isLive)

                #if !os(tvOS)
                volumeRow(audio: audio)
                #endif

                transport(audio: audio)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)

            playlist(audio: audio)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { RetroStyle.metal.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                nav.retroPlayer = false
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("MODERN")
                }
                .font(RetroStyle.type(9, .heavy))
                .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22))
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(RetroStyle.key)
                .retroRaised()
            }
            .buttonStyle(.touch)
            .accessibilityLabel("Switch to Modern Player")

            if let track = app.audio.current, !track.isLive {
                FavoriteButton(track: track)
                    .font(.system(size: 10, weight: .black))
                    .frame(width: 24, height: 20)
                    .background(RetroStyle.key)
                    .retroRaised()
                    .buttonStyle(.touch)
                    .environment(\.colorScheme, .light)
            }

            RetroTitleBar(text: "STREAMING MEDIA")

            Button {
                nav.showsPlayer = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .black))
                    .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22))
                    .frame(width: 24, height: 20)
                    .background(RetroStyle.key)
                    .retroRaised()
            }
            .buttonStyle(.touch)
            .accessibilityLabel("Close Player")
        }
    }

    private func timePanel(elapsed: Double, track: Track?, isPlaying: Bool) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: track == nil ? "stop.fill" : isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(RetroStyle.green)
                Spacer(minLength: 0)
                ZStack(alignment: .trailing) {
                    Text("88:88").foregroundStyle(RetroStyle.dim)
                    if track != nil {
                        Text(Formatting.clock(elapsed)).foregroundStyle(RetroStyle.green)
                    } else {
                        Text("--:--").foregroundStyle(RetroStyle.green.opacity(0.5))
                    }
                }
                .font(RetroStyle.type(26, .heavy))
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .shadow(color: RetroStyle.green.opacity(0.55), radius: 3)
            }

            TimelineView(.periodic(from: .now, by: 1.0 / 15.0)) { context in
                let step = isPlaying && !reduceMotion
                    ? Int(context.date.timeIntervalSince1970 * 15)
                    : (isPlaying ? Int(context.date.timeIntervalSince1970) : nil)
                RetroSpectrum(seed: UInt64(truncatingIfNeeded: track?.id ?? 0), step: step)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RetroStyle.screen)
        .retroSunken()
        .accessibilityElement(children: .combine)
    }

    private func infoPanel(audio: AudioPlayer, track: Track?) -> some View {
        let index = audio.queue.index ?? 0
        let line: String = if let track {
            (audio.isLive ? "\(index + 1). \(track.title) - \(audio.detail)" : "\(index + 1). \(track.artist) - \(track.title)").uppercased()
        } else {
            "PLAY SOMETHING IN THE APP"
        }

        return VStack(alignment: .leading, spacing: 0) {
            Text(line)
                .font(RetroStyle.type(12))
                .foregroundStyle(RetroStyle.green)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .background(RetroStyle.screen)
                .retroSunken()

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                number(audio.quality?.kbps.map(String.init), "kbps", "888")
                number(audio.quality?.kHz.map { String(Int($0)) }, "kHz", "88")
                Spacer(minLength: 0)
                if let ext = audio.isLive ? "Live" : track?.ext {
                    Text(ext.uppercased())
                        .font(RetroStyle.type(9, .heavy))
                        .foregroundStyle(RetroStyle.gold)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 10) {
                lamp("MONO", audio.quality?.channels == 1)
                lamp("STEREO", (audio.quality?.channels ?? 0) > 1)
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func number(_ value: String?, _ unit: String, _ off: String) -> some View {
        HStack(spacing: 3) {
            ZStack(alignment: .trailing) {
                Text(off).foregroundStyle(RetroStyle.dim)
                Text(value ?? "").foregroundStyle(RetroStyle.green)
            }
            .font(RetroStyle.type(11))
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(RetroStyle.screen)
            .retroSunken()

            Text(unit)
                .font(RetroStyle.type(8, .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize()
        }
        .opacity(value == nil ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\($0) \(unit)" } ?? "")
    }

    private func lamp(_ text: String, _ on: Bool) -> some View {
        Text(text)
            .font(RetroStyle.type(9, .heavy))
            .foregroundStyle(on ? AnyShapeStyle(RetroStyle.green) : AnyShapeStyle(.black.opacity(0.45)))
            .shadow(color: on ? RetroStyle.green.opacity(0.6) : .clear, radius: 2)
            .accessibilityHidden(!on)
    }

    private func seekBar(fraction: Double, duration: Double, isEnabled: Bool) -> some View {
        GeometryReader { g in
            let thumbWidth: CGFloat = 32
            let usable = max(1, g.size.width - thumbWidth)
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.14), Color(red: 0.2, green: 0.21, blue: 0.32)], startPoint: .top, endPoint: .bottom))
                    .retroSunken()

                if isEnabled {
                    Rectangle()
                        .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.88, blue: 0.6), Color(red: 0.62, green: 0.48, blue: 0.2)], startPoint: .top, endPoint: .bottom))
                        .overlay {
                            HStack(spacing: 2) {
                                ForEach(0..<3, id: \.self) { _ in Rectangle().fill(.black.opacity(0.35)).frame(width: 1) }
                            }
                            .padding(.vertical, 3)
                        }
                        .retroRaised()
                        .frame(width: thumbWidth)
                        .offset(x: usable * fraction)
                }
            }
            .contentShape(.rect)
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled, duration > 0 else { return }
                        let f = min(1, max(0, (value.location.x - thumbWidth / 2) / usable))
                        scrubbing = duration * f
                    }
                    .onEnded { value in
                        guard isEnabled, duration > 0 else { scrubbing = nil; return }
                        let f = min(1, max(0, (value.location.x - thumbWidth / 2) / usable))
                        scrubbing = nil
                        app.audio.seek(to: duration * f)
                    }
            )
            #endif
        }
        .frame(height: 16)
        .accessibilityLabel("Seek")
    }

    #if !os(tvOS)
    private func volumeRow(audio: AudioPlayer) -> some View {
        HStack(spacing: 8) {
            Text("VOL")
                .font(RetroStyle.type(9, .heavy))
                .foregroundStyle(.white.opacity(0.8))

            GeometryReader { g in
                let thumbWidth: CGFloat = 22
                let usable = max(1, g.size.width - thumbWidth)
                let vol = min(1, max(0, audio.volume))
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.18, green: 0.2, blue: 0.3)], startPoint: .top, endPoint: .bottom))
                        .retroSunken()

                    Rectangle()
                        .fill(RetroStyle.green.opacity(0.45))
                        .frame(width: max(0, usable * vol + thumbWidth / 2))

                    Rectangle()
                        .fill(RetroStyle.key)
                        .retroRaised()
                        .frame(width: thumbWidth)
                        .offset(x: usable * vol)
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            audio.volume = min(1, max(0, (value.location.x - thumbWidth / 2) / usable))
                        }
                )
            }
            .frame(height: 14)

            Text("\(Int((audio.volume * 100).rounded()))%")
                .font(RetroStyle.type(9, .bold))
                .foregroundStyle(RetroStyle.green)
                .frame(width: 34, alignment: .trailing)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(RetroStyle.screen)
                .retroSunken()
        }
    }
    #endif

    private func transport(audio: AudioPlayer) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                key("backward.end.fill", "Previous") { audio.previous() }
                key("play.fill", "Play") { audio.play() }
                key("pause.fill", "Pause") { audio.pause() }
                key("stop.fill", "Stop") {
                    audio.pause()
                    audio.seek(to: 0)
                }
                key("forward.end.fill", "Next") { audio.next() }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                toggle("SHUF", audio.queue.isShuffled, "Shuffle") { audio.toggleShuffle() }
                toggle(audio.queue.repeatMode == .one ? "REP 1" : "REP", audio.queue.repeatMode != .off, "Repeat") { audio.cycleRepeat() }
                #if !os(tvOS)
                RoutePicker()
                    .frame(width: 28, height: 32)
                    .background(RetroStyle.key)
                    .retroRaised()
                    .accessibilityLabel("AirPlay")
                #endif
            }
        }
        .frame(height: 32)
    }

    private func key(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .black))
                .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22))
                .frame(width: 38, height: 32)
                .background(RetroStyle.key)
                .retroRaised()
                .contentShape(.rect)
        }
        .buttonStyle(.touch)
        .accessibilityLabel(label)
    }

    private func toggle(_ text: String, _ on: Bool, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Rectangle()
                    .fill(on ? RetroStyle.green : Color(red: 0.1, green: 0.22, blue: 0.12))
                    .frame(width: 5, height: 5)
                    .shadow(color: on ? RetroStyle.green : .clear, radius: 2)
                Text(text)
                    .font(RetroStyle.type(9, .heavy))
                    .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.22))
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(height: 32)
            .background(RetroStyle.key)
            .retroRaised()
            .contentShape(.rect)
        }
        .buttonStyle(.touch)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
    }

    private func playlist(audio: AudioPlayer) -> some View {
        let items = audio.queue.items
        let currentIndex = audio.queue.index ?? -1

        return VStack(spacing: 6) {
            RetroTitleBar(text: "PLAYLIST")

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, entry in
                            let isCurrent = i == currentIndex
                            Button {
                                audio.jump(to: entry.id)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(entry.track.isLive ? "\(i + 1). \(entry.track.title)" : "\(i + 1). \(entry.track.artist) - \(entry.track.title)")
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(entry.track.isLive ? "LIVE" : Formatting.clock(entry.track.seconds))
                                        .fixedSize()
                                }
                                .font(RetroStyle.type(12, isCurrent ? .bold : .medium))
                                .foregroundStyle(isCurrent ? .white : RetroStyle.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(isCurrent ? Color(red: 0.05, green: 0.12, blue: 0.62) : .clear)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.touch)
                            .id(entry.id)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(4)
                }
                .background(RetroStyle.screen)
                .retroSunken()
                .onAppear {
                    if let currentID = audio.queue.current?.id {
                        proxy.scrollTo(currentID, anchor: .center)
                    }
                }
                .onChange(of: audio.queue.current?.id) { _, id in
                    if let id {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }

            HStack {
                Text(Formatting.count(Int64(items.count), audio.isLive ? "station" : "track"))
                Spacer()
                if let track = audio.current {
                    Text(track.isLive ? track.artist : "\(Formatting.clock(track.seconds)) · \(track.album)").lineLimit(1)
                }
            }
            .font(RetroStyle.type(10))
            .foregroundStyle(RetroStyle.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RetroStyle.screen)
            .retroSunken()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }
}

private enum RetroStyle {
    static let green = Color(red: 0.0, green: 0.93, blue: 0.13)
    static let dim = Color(red: 0.0, green: 0.93, blue: 0.13).opacity(0.13)
    static let gold = Color(red: 0.86, green: 0.72, blue: 0.4)
    static let screen = Color(red: 0.02, green: 0.025, blue: 0.04)
    static let light = Color(red: 0.55, green: 0.57, blue: 0.68)
    static let dark = Color(red: 0.07, green: 0.07, blue: 0.12)
    static let metal = LinearGradient(colors: [Color(red: 0.27, green: 0.28, blue: 0.38), Color(red: 0.17, green: 0.175, blue: 0.26)], startPoint: .top, endPoint: .bottom)
    static let key = LinearGradient(colors: [Color(red: 0.8, green: 0.82, blue: 0.88), Color(red: 0.55, green: 0.57, blue: 0.66)], startPoint: .top, endPoint: .bottom)
    static func type(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

private struct RetroBevel: ViewModifier {
    let isSunken: Bool
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { g in
                let (w, h) = (g.size.width, g.size.height)
                Path { p in
                    p.move(to: CGPoint(x: 0.5, y: h - 0.5))
                    p.addLine(to: CGPoint(x: 0.5, y: 0.5))
                    p.addLine(to: CGPoint(x: w - 0.5, y: 0.5))
                }
                .stroke(isSunken ? RetroStyle.dark : .white.opacity(0.85), lineWidth: 1)

                Path { p in
                    p.move(to: CGPoint(x: 0.5, y: h - 0.5))
                    p.addLine(to: CGPoint(x: w - 0.5, y: h - 0.5))
                    p.addLine(to: CGPoint(x: w - 0.5, y: 0.5))
                }
                .stroke(isSunken ? RetroStyle.light.opacity(0.7) : RetroStyle.dark, lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }
}

private extension View {
    func retroSunken() -> some View { modifier(RetroBevel(isSunken: true)) }
    func retroRaised() -> some View { modifier(RetroBevel(isSunken: false)) }
}

private struct RetroTitleBar: View {
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            lines
            Text(text).font(RetroStyle.type(9, .heavy)).kerning(1).foregroundStyle(.white.opacity(0.92)).fixedSize()
            lines
        }
        .frame(height: 11)
        .accessibilityHidden(true)
    }
    private var lines: some View {
        VStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(spacing: 0) {
                    Rectangle().fill(RetroStyle.gold).frame(height: 1)
                    Rectangle().fill(.black.opacity(0.6)).frame(height: 1)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct RetroSpectrum: View {
    let seed: UInt64
    let step: Int?
    var body: some View {
        Canvas { context, size in
            let bars = 19, gap: CGFloat = 1.5
            let width = (size.width - gap * CGFloat(bars - 1)) / CGFloat(bars)
            let cell: CGFloat = 2.5
            let cells = max(1, Int(size.height / cell))
            for bar in 0..<bars {
                let x = CGFloat(bar) * (width + gap)
                let level = step.map { height(bar, $0) } ?? 0
                let lit = Int((Double(cells) * level).rounded())
                for c in 0..<max(1, lit) {
                    let at = Double(c) / Double(cells)
                    let color = step == nil
                        ? RetroStyle.green.opacity(0.35)
                        : Color(hue: at < 0.45 ? 0.33 : max(0, 0.33 - (at - 0.45) * 0.62), saturation: 0.95, brightness: 0.95)
                    context.fill(Path(CGRect(x: x, y: size.height - CGFloat(c + 1) * cell, width: width, height: cell - 0.7)), with: .color(color))
                }
                if let step {
                    let peak = min(cells - 1, lit + 1 + Int(noise(bar, step &+ 7) * 3))
                    context.fill(Path(CGRect(x: x, y: size.height - CGFloat(peak + 1) * cell, width: width, height: 1)), with: .color(.white.opacity(0.75)))
                }
            }
        }
        .accessibilityHidden(true)
    }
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
