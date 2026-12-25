import APIClient
import CoreModels
import DesignSystem
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    /// Title in the middle of the carousel, whose colors light the screen.
    @State private var front: MediaID?

    var body: some View {
        ResourceView(.home) { home, _ in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 34) {
                    OfflineBanner()
                    if !home.featured.isEmpty { FeaturedCarousel(items: home.featured, front: $front) }
                    if !home.continue.isEmpty { Shelf("Continue Watching") { playables(home.continue) } }
                    if !home.nextUp.isEmpty { Shelf("Next Up") { playables(home.nextUp) } }
                    if let list = home.watchlist { titles("My List", list, .watchlist) }
                    MemoriesShelf()
                    titles("Recently Added Movies", home.movies, .titles(.movies))
                    titles("Recently Added TV Shows", home.shows, .titles(.shows))
                    titles("Documentaries", home.documentaries, .titles(.documentaries))
                    if !home.albums.isEmpty {
                        Shelf("New Music") {
                            ForEach(home.albums) { a in
                                NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton().frame(width: Theme.tile)
                            }
                        }
                    }
                    if !home.photos.isEmpty {
                        Shelf("Latest Photos") {
                            ForEach(Array(home.photos.enumerated()), id: \.element.id) { i, p in
                                Button { nav.viewer = PhotoViewer(home.photos, index: i) } label: {
                                    Artwork(Art.thumb(app.rotator.photo(p)), points: CGSize(width: Theme.tile, height: Theme.tile), preview: p.placeholder)
                                        .frame(width: Theme.tile, height: Theme.tile).artworkShape().cardHighlight()
                                }
                                .cardButton()
                                .accessibilityLabel(p.isVideo ? "Video" : "Photo")
                            }
                        }
                    }
                    if home.isEmpty {
                        ContentUnavailableView("Your Library Is Empty", systemImage: "square.stack.3d.up.slash",
                                               description: Text("Add a library from the web page of your server, or check the state of the scans in Libraries."))
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 12)
            }
            .litBackground(Art.artwork(front.flatMap { id in home.featured.first { $0.id == id } }?.backdrop ?? home.featured.first?.backdrop))
        }
        .navigationTitle("Home")
    }

    private func playables(_ items: [Playable]) -> some View {
        ForEach(items) { item in
            Button { Task { await app.play(video: item.fileId) } } label: { PlayableCard(item: item) }
                .cardButton().frame(width: Theme.tile * 1.6)
                .contextMenu { Button("Show Details", systemImage: "info.circle") { nav.push(.title(item.titleId)) } }
        }
    }
    @ViewBuilder private func titles(_ name: String, _ items: [TitleCard], _ all: Route) -> some View {
        if !items.isEmpty {
            Shelf(name) {
                ForEach(items) { t in
                    NavigationLink(value: Route.title(t.id)) { PosterCard(card: t) }.cardButton().frame(width: Theme.tile * 0.86)
                }
            } more: { NavigationLink(value: all) { ShelfLink(name) }.buttonStyle(.plain) }
        }
    }
}

private extension Home {
    var isEmpty: Bool { `continue`.isEmpty && nextUp.isEmpty && movies.isEmpty && shows.isEmpty && documentaries.isEmpty && albums.isEmpty && photos.isEmpty }
}

/// Large cards for the top of the page.
struct FeaturedCarousel: View {
    let items: [Featured]
    @Binding var front: MediaID?
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: Theme.gutter) {
                ForEach(items) { item in
                    NavigationLink(value: Route.title(item.id)) { FeaturedCard(item: item) }
                        .cardButton()
                        .containerRelativeFrame(.horizontal) { width, _ in min(width - Theme.margin * 2, 900) }
                }
            }
            .scrollTargetLayout()
            #if os(tvOS)
            .padding(.vertical, 30)
            #endif
        }
        .contentMargins(.horizontal, Theme.margin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $front)
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }
}

struct FeaturedCard: View {
    let item: Featured
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var ratio: CGFloat { width == .compact ? 0.94 : 2.1 }
    #else
    private let ratio: CGFloat = 2.1
    #endif
    #if os(tvOS)
    private let titleSize: CGFloat = 60
    #else
    private let titleSize: CGFloat = 36
    #endif

    var body: some View {
        Color.clear.aspectRatio(ratio, contentMode: .fit)
            .overlay {
                Artwork(Art.artwork(item.backdrop), points: CGSize(width: 900, height: 900 / ratio), symbol: "film")
                    #if os(iOS)
                    // The picture moves less than its card.
                    .scrollTransition(.interactive, axis: .horizontal) { image, phase in image.scaleEffect(1.12).offset(x: phase.value * -36) }
                    #endif
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.system(size: titleSize, weight: .bold)).tracking(-0.6).lineLimit(2).minimumScaleFactor(0.7)
                    HStack(spacing: 10) {
                        if item.rating > 0 { Label(item.rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").labelStyle(.titleAndIcon) }
                        if item.year > 0 { Text(String(item.year)) }
                        if let r = item.runtime { Text(Formatting.runtime(minutes: r)) }
                        Text(item.genres.prefix(2).joined(separator: ", ")).opacity(0.7)
                    }
                    .font(.footnote.weight(.medium)).lineLimit(1)
                    Text(item.overview).font(.subheadline).lineLimit(2).opacity(0.8).frame(maxWidth: 560, alignment: .leading)
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .background { LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.45), location: 0.62), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom) }
            }
            .artworkShape(Theme.Radius.large)
            .cardHighlight()
            .accessibilityElement(children: .combine)
    }
}
