import CoreModels
import DesignSystem
import ImageIO
import SwiftUI
import WidgetData
import WidgetKit

@main
struct MediaWidgets: WidgetBundle {
    var body: some Widget {
        MusicWidget()
        RetroPlayerWidget()
        NowPlayingWidget()
        ContinueWatchingWidget()
        OnThisDayWidget()
        RotatingPhotosWidget()
        RecentlyAddedWidget()
    }
}

extension WidgetFamily {
    /// Almost the whole page of the iPhone, since iOS 27.
    static let page: [WidgetFamily] = if #available(iOS 27, macOS 27, *) { [.systemExtraLargePortrait] } else { [] }
    var isPage: Bool { Self.page.contains(self) }
}

/// An image that the app left, reduced and cut to what the widget draws: it has little memory, and the system
/// doesn't show a widget whose images are much larger than it.
struct StoredImage: View {
    let name: String?
    var symbol = "photo"
    var store = WidgetStore.shared
    @Environment(\.displayScale) private var scale
    var body: some View {
        GeometryReader { g in
            if let image = name.flatMap({ load($0, CGSize(width: g.size.width * scale, height: g.size.height * scale)) }) {
                Self.untinted(Image(decorative: image, scale: 1).resizable()).aspectRatio(contentMode: .fill).frame(width: g.size.width, height: g.size.height).clipped()
            } else {
                Rectangle().fill(.quaternary).overlay { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }
            }
        }
    }
    private func load(_ name: String, _ size: CGSize) -> CGImage? {
        guard size.width >= 1, size.height >= 1, let url = store?.image(name), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return nil }
        let fill = min(1, max(size.width / width, size.height / height))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: Int((max(width, height) * fill).rounded(.up)), kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // The center, with the shape of its place.
        let (w, h) = (Double(image.width), Double(image.height)), shape = size.width / size.height
        let part = CGSize(width: min(w, h * shape).rounded(), height: min(h, w / shape).rounded())
        return image.cropping(to: CGRect(origin: CGPoint(x: ((w - part.width) / 2).rounded(.down), y: ((h - part.height) / 2).rounded(.down)), size: part)) ?? image
    }
    /// Photos and covers keep their colors on a tinted Home Screen.
    @ViewBuilder private static func untinted(_ image: Image) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) { image.widgetAccentedRenderingMode(.fullColor) } else { image }
        #else
        image
        #endif
    }
}

/// While there is nothing to show.
struct EmptyWidget: View {
    let title: String
    let message: String
    let symbol: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.accent).widgetAccentable()
            Text(title).font(.subheadline.weight(.semibold))
            Text(message).font(.caption2).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).minimumScaleFactor(0.8).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ProgressBar: View {
    let fraction: Double
    var tint = Theme.accent
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.3)).overlay(alignment: .leading) { Capsule().fill(tint).frame(width: max(4, g.size.width * fraction)).widgetAccentable() }
        }
        .frame(height: 4).accessibilityElement().accessibilityLabel("Progress").accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

// Continue Watching and Recently Added ------------------------------------------------------

struct LibraryEntry: TimelineEntry {
    var date = Date.now
    var library: WidgetLibrary
}
struct LibraryProvider: TimelineProvider {
    func placeholder(in context: Context) -> LibraryEntry { LibraryEntry(library: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (LibraryEntry) -> Void) {
        let saved: WidgetLibrary? = WidgetStore.shared?.load(.library)
        completion(LibraryEntry(library: saved ?? (context.isPreview ? .sample : WidgetLibrary())))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LibraryEntry>) -> Void) {
        // The app asks to draw it again when something changes.
        completion(Timeline(entries: [LibraryEntry(library: WidgetStore.shared?.load(.library) ?? WidgetLibrary())], policy: .never))
    }
}
extension WidgetLibrary {
    /// For the gallery, before the app has been opened.
    static let sample = WidgetLibrary(
        unfinished: [.init(id: 1, title: "Harbor Lights", detail: "S1 E3 · The Pier", fraction: 0.4), .init(id: 2, title: "Night Train", detail: "48 min left", fraction: 0.6)],
        recent: ["Aurora", "Deep Water", "Paper Moons", "Harbor Lights"].enumerated().map { .init(id: MediaID($0), title: $1) })
}

struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.unfinished, provider: LibraryProvider()) { ContinueWatchingView(videos: $0.library.unfinished) }
            .configurationDisplayName("Continue Watching").description("Go on with your movies and shows where you left them.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular] + WidgetFamily.page)
            .contentMarginsDisabled()
    }
}
struct ContinueWatchingView: View {
    let videos: [WidgetVideo]
    @Environment(\.widgetFamily) private var family
    var body: some View { ContinueWatchingContent(videos: videos, family: family) }
}
struct ContinueWatchingContent: View {
    let videos: [WidgetVideo]
    let family: WidgetFamily
    var body: some View {
        Group {
            if let first = videos.first {
                switch family {
                #if os(iOS)
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 2) {
                        Label(first.title, systemImage: "play.fill").font(.headline).lineLimit(1).widgetAccentable()
                        Text(first.detail).font(.caption).lineLimit(1)
                        Gauge(value: first.fraction) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity)
                    }
                    .widgetURL(WidgetLink.video(first.id).url)
                #endif
                case .systemSmall: card(first).widgetURL(WidgetLink.video(first.id).url)
                case .systemMedium:
                    HStack(spacing: 8) { ForEach(videos.prefix(2)) { v in Link(destination: WidgetLink.video(v.id).url) { card(v).clipShape(.rect(cornerRadius: 14, style: .continuous)) } } }.padding(8)
                default:
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Continue Watching").font(.headline)
                        if family.isPage {
                            Link(destination: WidgetLink.video(first.id).url) { card(first).clipShape(.rect(cornerRadius: 14, style: .continuous)) }
                        }
                        ForEach(family.isPage ? videos.dropFirst().prefix(5) : videos.prefix(4)) { v in Link(destination: WidgetLink.video(v.id).url) { row(v) } }
                        if !family.isPage { Spacer(minLength: 0) }
                    }
                    .padding(16)
                }
            } else { EmptyWidget(title: "Nothing Started", message: "What you leave halfway appears here.", symbol: "play.rectangle").padding() }
        }
        .containerBackground(for: .widget) { Theme.background }
    }
    private func card(_ v: WidgetVideo) -> some View {
        StoredImage(name: v.image, symbol: "play.rectangle")
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .init(x: 0.5, y: 0.35), endPoint: .bottom) }
            .overlay(alignment: .topTrailing) { Image(systemName: "play.fill").font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 28, height: 28).background(.black.opacity(0.45), in: .circle).padding(10) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(v.title).font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    Text(v.detail).font(.caption2).foregroundStyle(.white.opacity(0.8))
                    if v.fraction > 0 { ProgressBar(fraction: v.fraction).padding(.top, 4) }
                }
                .lineLimit(1).padding(12)
            }
            .accessibilityElement(children: .combine)
    }
    private func row(_ v: WidgetVideo) -> some View {
        HStack(spacing: 12) {
            StoredImage(name: v.image, symbol: "play.rectangle").frame(width: 106, height: 60).clipShape(.rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(v.title).font(.subheadline.weight(.semibold))
                Text(v.detail).font(.caption).foregroundStyle(.secondary)
                if v.fraction > 0 { ProgressBar(fraction: v.fraction).padding(.top, 2) }
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct RecentlyAddedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.recent, provider: LibraryProvider()) { RecentlyAddedView(titles: $0.library.recent) }
            .configurationDisplayName("Recently Added").description("The latest movies and shows of your server.")
            .supportedFamilies([.systemMedium, .systemLarge] + WidgetFamily.page)
            .contentMarginsDisabled()
    }
}
struct RecentlyAddedView: View {
    let titles: [WidgetTitle]
    @Environment(\.widgetFamily) private var family
    var body: some View { RecentlyAddedContent(titles: titles, family: family) }
}
struct RecentlyAddedContent: View {
    let titles: [WidgetTitle]
    let family: WidgetFamily
    private var rows: Int { family.isPage ? 3 : family == .systemLarge ? 2 : 1 }
    private var columns: Int { family.isPage ? 3 : 4 }
    var body: some View {
        Group {
            if titles.isEmpty { EmptyWidget(title: "Nothing New Yet", message: "Open the app to load your latest movies and shows.", symbol: "film.stack").padding() } else {
                VStack(alignment: .leading, spacing: 10) {
                    if family.isPage { Text("Recently Added").font(.headline) }
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(spacing: 10) {
                            ForEach(0..<columns, id: \.self) { c in
                                if titles.indices.contains(r * columns + c) { poster(titles[r * columns + c]) } else { Color.clear }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .containerBackground(for: .widget) { Theme.background }
    }
    private func poster(_ t: WidgetTitle) -> some View {
        Link(destination: WidgetLink.title(t.id).url) {
            StoredImage(name: t.image, symbol: "film").clipShape(.rect(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .bottom) { if t.image == nil { Text(t.title).font(.caption2.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).padding(6) } }
        }
        .accessibilityLabel(t.title)
    }
}

// On This Day ----------------------------------------------------------------------------------

struct PhotoEntry: TimelineEntry {
    var date: Date
    var slide: WidgetPhotos.Slide?
}
struct PhotoProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry { PhotoEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (PhotoEntry) -> Void) {
        let photos: WidgetPhotos? = WidgetStore.shared?.load(.photos)
        completion(PhotoEntry(date: .now, slide: photos?.slides(from: .now, count: 1).first))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PhotoEntry>) -> Void) {
        let photos = WidgetStore.shared?.load(.photos) ?? WidgetPhotos(), now = Date.now
        // On the hours that divide the day, and first of all now.
        let zone = TimeInterval(TimeZone.current.secondsFromGMT()), block = 3 * 3600.0
        let next = ((now.timeIntervalSince1970 + zone) / block).rounded(.up) * block - zone
        let entries = photos.slides(from: now, count: 1) + photos.slides(from: Date(timeIntervalSince1970: next), count: 24)
        completion(Timeline(entries: entries.isEmpty ? [PhotoEntry(date: now)] : entries.map { PhotoEntry(date: $0.date, slide: $0) }, policy: entries.isEmpty ? .never : .atEnd))
    }
}
struct OnThisDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.memories, provider: PhotoProvider()) { OnThisDayView(slide: $0.slide, date: $0.date) }
            .configurationDisplayName("On This Day").description("Your photos of this date in earlier years, or the latest ones.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge] + WidgetFamily.page)
            .contentMarginsDisabled()
    }
}
struct OnThisDayView: View {
    let slide: WidgetPhotos.Slide?
    let date: Date
    var body: some View {
        Group {
            if let slide {
                StoredImage(name: slide.image)
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom) }
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 0) {
                            if let memory = slide.memory {
                                Text(String(memory.year)).font(.title2.weight(.bold))
                                Text(ago(memory)).font(.caption.weight(.medium)).opacity(0.85)
                            } else { Text("Latest Photos").font(.subheadline.weight(.semibold)) }
                        }
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 3).padding(14)
                    }
                    .widgetURL((slide.memory.map { WidgetLink.memories($0.day) } ?? .photos).url)
                    .accessibilityElement(children: .combine)
            } else { EmptyWidget(title: "No Photos Yet", message: "Open the app to load them.", symbol: "photo.on.rectangle.angled").padding() }
        }
        .containerBackground(for: .widget) { Theme.background }
    }
    private func ago(_ memory: WidgetPhotos.Memory) -> String {
        "\(Formatting.count(Int64((Int(memory.day.prefix(4)) ?? memory.year) - memory.year), "year")) ago today"
    }
}

// Rotating Photos ------------------------------------------------------------------------------

struct RotatingPhotoProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry { PhotoEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (PhotoEntry) -> Void) {
        let photos: WidgetPhotos? = WidgetStore.shared?.load(.photos)
        completion(PhotoEntry(date: .now, slide: photos?.rotatingSlides(from: .now, count: 1).first))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PhotoEntry>) -> Void) {
        let photos = WidgetStore.shared?.load(.photos) ?? WidgetPhotos(), now = Date.now
        let entries = photos.rotatingSlides(from: now, minutes: 15, count: 24)
        completion(Timeline(entries: entries.isEmpty ? [PhotoEntry(date: now)] : entries.map { PhotoEntry(date: $0.date, slide: $0) }, policy: entries.isEmpty ? .never : .atEnd))
    }
}

struct RotatingPhotosWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.rotatingPhotos, provider: RotatingPhotoProvider()) { RotatingPhotosView(slide: $0.slide) }
            .configurationDisplayName("Rotating Photos")
            .description("Automatically cycles through your photos every 15 minutes.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge] + WidgetFamily.page)
            .contentMarginsDisabled()
    }
}

struct RotatingPhotosView: View {
    let slide: WidgetPhotos.Slide?
    var body: some View {
        Group {
            if let slide {
                StoredImage(name: slide.image)
                    .overlay(alignment: .bottomLeading) {
                        if let memory = slide.memory {
                            Text(String(memory.year))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: .capsule)
                                .padding(12)
                        }
                    }
                    .widgetURL((slide.memory.map { WidgetLink.memories($0.day) } ?? .photos).url)
                    .accessibilityLabel(slide.memory.map { "Photo from \($0.year)" } ?? "Photo")
            } else {
                EmptyWidget(title: "No Photos Yet", message: "Open the app to load your photos.", symbol: "photo.stack").padding()
            }
        }
        .containerBackground(for: .widget) { Theme.background }
    }
}
