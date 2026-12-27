import APIClient
import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import OfflineStore
import SwiftUI

/// Movies, shows or documentaries, with sorting and filters.
struct TitlesView: View {
    let category: CoreModels.Category
    @State private var loader = PagedLoader<TitleCard>()
    @State private var genres = Loader<[String]>()
    @State private var sort = TitleSort.title
    @State private var genre: String?
    @State private var unwatched = false
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav

    var body: some View {
        PagedScreen(loader: loader, empty: (unwatched || genre != nil ? "No Matches" : "Nothing Here Yet", category.symbol)) {
            let trigger = loader.trigger
            ScrollView {
                OfflineBanner()
                #if os(tvOS)
                HStack { filters }.padding(.horizontal, Theme.margin)
                #endif
                CardGrid(minimum: Theme.tile * 0.72) {
                    ForEach(loader.items) { t in
                        NavigationLink(value: Route.title(t.id)) { PosterCard(card: t) }.cardButton()
                            .onAppear { if t.id == trigger { Task { await loader.loadMore(app) } } }
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .navigationTitle(category.title)
        #if !os(tvOS)
        .toolbar { ToolbarItemGroup(placement: .primaryAction) { filters } }
        #endif
        .task(id: ReloadKey(key: "\(sort)\(genre ?? "")\(unwatched)", revision: app.revision, offline: app.isOffline)) {
            await loader.reload(app) { [category, sort, genre, unwatched] in .titles(category, sort: sort, genre: genre, unwatched: unwatched, cursor: $0) }
            await genres.load(.titleGenres(category), app)
        }
    }

    @ViewBuilder private var filters: some View {
        Menu("Filter", systemImage: genre != nil || unwatched ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
            Toggle("Unwatched Only", isOn: $unwatched)
            Picker("Genre", selection: $genre) {
                Text("All Genres").tag(String?.none)
                ForEach(genres.value ?? [], id: \.self) { Text($0).tag(String?.some($0)) }
            }
        }
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort", selection: $sort) { ForEach(TitleSort.allCases) { Text($0.label).tag($0) } }
        }
        #if !os(tvOS)
        Menu("More", systemImage: "ellipsis") {
            UploadButton(kind: UploadKind(category))
            Button("Duplicates", systemImage: "square.on.square") { nav.push(.videoDuplicates(category)) }
            Button("Unrecognized", systemImage: "questionmark.circle") { nav.push(.unrecognized(category)) }
        }
        .disabled(app.isOffline)
        #endif
    }
}

/// The three categories, for the iPhone and Apple TV tab.
struct VideoTabView: View {
    @State private var category = CoreModels.Category.movies
    var body: some View {
        VStack(spacing: 0) {
            Picker("Category", selection: $category) { ForEach(CoreModels.Category.allCases) { Text($0 == .documentaries ? "Docs" : $0.title).tag($0) } }
                .pickerStyle(.segmented).padding(.horizontal, Theme.margin).padding(.vertical, 8)
            TitlesView(category: category).id(category)
        }
    }
}

struct TitleView: View {
    let id: MediaID
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var season: Int?
    @State private var deleting: PendingDeletion?
    /// All the files that the title had when the person was asked.
    @State private var last: Set<MediaID> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ResourceView(.title(id)) { title, _ in
            let current = season ?? title.nextFile.flatMap(title.episode(for:))?.season ?? title.seasonNumbers.first
            PaletteReader(Art.artwork(title.poster)) { palette in
                let base = Color((palette?.primary ?? .init(0.08, 0.08, 0.1)).limited(to: 0.05))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 30) {
                        hero(title, base)
                        if title.kind == .show, let current { episodes(title, current) }
                        if !title.cast.isEmpty { cast(title) }
                        details(title)
                    }
                    .padding(.bottom, 30)
                }
                #if os(iOS)
                .ignoresSafeArea(edges: .top)
                #endif
                .background { base.ignoresSafeArea() }
            }
            // The page is dark like the artwork, also in light mode.
            .environment(\.colorScheme, .dark)
            .navigationTitle(title.title)
            #if os(iOS)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .principal) { Text("") } }
            #endif
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Edit Details…", systemImage: "pencil") { nav.sheet = .edit(.title(title.id)) }
                        Divider()
                        if title.kind == .show, title.seasonNumbers.count > 1, let current {
                            Button("Delete \(title.seasonName(current))…", systemImage: "trash", role: .destructive) {
                                let own = Set(title.episodes.filter { $0.season == current }.map(\.id))
                                delete("\(title.seasonName(current)) of “\(title.title)”", title.files.filter { $0.episodeId.map(own.contains) ?? false }, of: title)
                            }
                        }
                        Button(title.kind == .show ? "Delete Show…" : "Delete Movie…", systemImage: "trash", role: .destructive) { delete("“\(title.title)”", title.files, of: title) }
                            .disabled(title.files.isEmpty)
                    }
                    .disabled(app.isOffline)
                }
            }
            #endif
        }
        .inlineTitle()
        #if !os(tvOS)
        .confirmDeletion($deleting) { gone in if last.isSubset(of: gone) { dismiss() } }
        #endif
    }
    private func delete(_ name: String, _ files: [TitleFile], of title: TitleDetail) {
        // A file with two episodes appears twice.
        let sizes = Dictionary(files.map { ($0.id, $0.size) }) { a, _ in a }
        last = Set(title.files.map(\.id))
        deleting = PendingDeletion(name: name, detail: "\(Formatting.count(Int64(sizes.count), "file")), \(Formatting.bytes(sizes.values.reduce(0, +)))", files: sizes.keys.sorted())
    }

    private func hero(_ title: TitleDetail, _ base: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer(minLength: 0)
            Text(title.title).font(.system(size: heroSize, weight: .bold)).lineLimit(3).minimumScaleFactor(0.7)
            if let tagline = title.tagline, !tagline.isEmpty { Text(tagline).font(.title3).italic().foregroundStyle(.secondary) }
            HStack(spacing: 10) {
                if title.year > 0 { Text(String(title.year)) }
                if let r = title.runtime { Text(Formatting.runtime(minutes: r)) }
                if let c = title.certification, !c.isEmpty { Text(c).padding(.horizontal, 6).padding(.vertical, 1).overlay { RoundedRectangle(cornerRadius: 4).stroke(.secondary) } }
                if title.rating > 0 { Label(title.rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").foregroundStyle(.yellow) }
                if let q = title.nextFile?.quality { Text(q) }
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            actions(title)
            if let overview = title.overview, !overview.isEmpty { Text(overview).font(.body).lineSpacing(3).frame(maxWidth: 760, alignment: .leading) }
            if !title.genres.isEmpty { Text(title.genres.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, Theme.margin)
        .padding(.top, backdropHeight * 0.55)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            Artwork(Art.artwork(title.backdrop) ?? Art.thumb(title.files.first?.id, .large), points: CGSize(width: 1200, height: backdropHeight), symbol: title.category.symbol)
                .frame(height: backdropHeight)
                .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.3), .init(color: base, location: 1)], startPoint: .top, endPoint: .bottom) }
        }
    }
    #if os(tvOS)
    private let heroSize: CGFloat = 70, backdropHeight: CGFloat = 760
    #elseif os(macOS)
    private let heroSize: CGFloat = 42, backdropHeight: CGFloat = 480
    #else
    private let heroSize: CGFloat = 36, backdropHeight: CGFloat = 460
    #endif

    private func actions(_ title: TitleDetail) -> some View {
        let next = title.nextFile, episode = next.flatMap(title.episode(for:))
        let resumes = (next?.positionMs ?? 0) > 0 && next?.watched != true
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons(title, next, episode, resumes) }
            VStack(alignment: .leading, spacing: 12) { buttons(title, next, episode, resumes) }
        }
        .padding(.vertical, 4)
    }
    @ViewBuilder private func buttons(_ title: TitleDetail, _ next: TitleFile?, _ episode: Episode?, _ resumes: Bool) -> some View {
        if let next {
            Button { Task { await app.play(video: next.id) } } label: {
                let code = episode.map { " " + Formatting.episodeCode(season: $0.season, number: $0.number) } ?? ""
                Label((resumes ? "Resume" : "Play") + code, systemImage: "play.fill")
            }
            .buttonStyle(.prominentPill)
        }
        HStack(spacing: 12) {
            if title.kind == .movie {
                GroupDownloadButton(kind: .movie, key: "\(title.id)") { await app.download(title: title) }.buttonStyle(.pill)
            }
            Button { Task { await app.setWatched(!title.isWatched, title: title) } } label: {
                Label(title.isWatched ? "Watched" : "Mark Watched", systemImage: title.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .labelStyle(.iconOnly).buttonStyle(.pill)
            .accessibilityLabel(title.isWatched ? "Mark as unwatched" : "Mark as watched")
            if let listed = title.watchlist { WatchlistButton(title: title, isListed: listed) }
        }
    }

    private func episodes(_ title: TitleDetail, _ current: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if title.seasonNumbers.count > 1 {
                    Menu {
                        Picker("Season", selection: Binding { current } set: { season = $0 }) { ForEach(title.seasonNumbers, id: \.self) { Text(title.seasonName($0)).tag($0) } }
                    } label: { HStack(spacing: 6) { Text(title.seasonName(current)).font(.shelfTitle); Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold)) } }
                    #if os(macOS)
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    #endif
                } else { Text(title.seasonName(current)).font(.shelfTitle) }
                Spacer()
                GroupDownloadButton(kind: .season, key: "\(title.id)-\(current)") { await app.download(title: title, season: current) }.labelStyle(.iconOnly)
                let watched = title.episodes.filter { $0.season == current }.compactMap(title.file(for:)).allSatisfy(\.watched)
                Button(watched ? "Mark Season as Unwatched" : "Mark Season as Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle") {
                    Task { await app.setWatched(!watched, title: title, season: current) }
                }
                .labelStyle(.iconOnly)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, Theme.margin)
            LazyVStack(spacing: 18) {
                ForEach(title.episodes.filter { $0.season == current }) { episode in
                    EpisodeRow(title: title, episode: episode) {
                        delete("“\(episode.name ?? "Episode \(episode.number)")”", title.files.filter { $0.episodeId == episode.id }, of: title)
                    }
                }
            }
            .padding(.horizontal, Theme.margin)
        }
    }

    private func cast(_ title: TitleDetail) -> some View {
        Shelf("Cast") {
            ForEach(Array(title.cast.enumerated()), id: \.offset) { _, person in
                MediaCard(art: Art.artwork(person.photo), title: person.name, subtitle: person.role, size: CGSize(width: Theme.tile * 0.65, height: Theme.tile * 0.65), symbol: "person.fill", circular: true)
                    .frame(width: Theme.tile * 0.7)
                    #if os(tvOS)
                    .focusable()
                    #endif
            }
        }
    }

    private func details(_ title: TitleDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Information").font(.shelfTitle)
            if let o = title.originalTitle, o != title.title { row("Original title", o) }
            if title.kind == .movie, let f = title.files.first {
                row("Size", Formatting.bytes(f.size))
                let audio = f.streams.filter { $0.kind == "audio" }.map(\.label)
                if !audio.isEmpty { row("Audio", audio.joined(separator: "\n")) }
                row("File", f.name)
            } else { row("Episodes", "\(title.episodes.count)") }
        }
        .padding(.horizontal, Theme.margin)
    }
    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(name).foregroundStyle(.secondary).frame(width: 110, alignment: .leading); Text(value) }.font(.footnote)
    }
}

struct EpisodeRow: View {
    let title: TitleDetail
    let episode: Episode
    let onDelete: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    private let width: CGFloat = Theme.tile * 0.9

    var body: some View {
        let file = title.file(for: episode), download = file.flatMap { app.downloads.item($0.id) }
        Button { if let file { Task { await app.play(video: file.id) } } } label: {
            HStack(alignment: .top, spacing: 14) {
                Artwork(Art.artwork(episode.still) ?? Art.thumb(file?.id, .medium), points: CGSize(width: width, height: width * 9 / 16), symbol: "tv")
                    .frame(width: width, height: width * 9 / 16)
                    .overlay(alignment: .bottom) { if let file, file.positionMs > 0, !file.watched { ProgressLine(file.fraction).padding(8) } }
                    .artworkShape()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(episode.number). \(episode.name ?? "Episode \(episode.number)")").font(.headline).lineLimit(2)
                        if file?.watched == true { Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(Theme.accent).accessibilityLabel("Watched") }
                        if let download { DownloadBadge(item: download) }
                    }
                    HStack(spacing: 8) {
                        if let file { Text(Formatting.duration(ms: file.durationMs)) }
                        if let date = episode.airDate { Text(date) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let o = episode.overview { Text(o).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading).contentShape(.rect)
        }
        #if !os(tvOS)
        .buttonStyle(.touch)
        #endif
        .disabled(file == nil || (app.isOffline && download?.state != .finished))
        .contextMenu {
            if let file {
                Button(file.watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark.circle") { Task { await app.setWatched(!file.watched, title: title, episode: episode) } }
                if DownloadManager.isSupported {
                    if let download { Button("Remove Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove([download.id]) } } } else {
                        Button("Download", systemImage: "arrow.down.circle") { Task { await app.download(title: title, episode: episode) } }.disabled(app.isOffline)
                    }
                }
                #if !os(tvOS)
                Button("Edit Details…", systemImage: "pencil") { nav.sheet = .edit(.episode(episode.id)) }.disabled(app.isOffline)
                Button("Delete from Server…", systemImage: "trash", role: .destructive, action: onDelete).disabled(app.isOffline)
                #endif
            }
        }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var text = ""
    @State private var results: SearchResults?
    @State private var error: (any Error)?

    var body: some View {
        ScrollView {
            // The system removes a scroll view with nothing inside, and its overlay and search field with it.
            Color.clear.frame(height: 0)
            if let results, !text.isEmpty {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if !results.titles.isEmpty { Shelf("Movies & TV") { ForEach(results.titles) { t in NavigationLink(value: Route.title(t.id)) { PosterCard(card: t) }.cardButton().frame(width: Theme.tile * 0.86) } } }
                    if !results.artists.isEmpty {
                        Shelf("Artists") {
                            ForEach(results.artists) { a in
                                NavigationLink(value: Route.artist(a.id)) { MediaCard(art: Art.artwork(a.artwork), title: a.name, subtitle: nil, size: CGSize(width: Theme.tile * 0.8, height: Theme.tile * 0.8), symbol: "music.mic", circular: true) }
                                    .cardButton().frame(width: Theme.tile * 0.8)
                            }
                        }
                    }
                    if !results.albums.isEmpty { Shelf("Albums") { ForEach(results.albums) { a in NavigationLink(value: Route.album(a.id)) { AlbumCard(album: a) }.cardButton().frame(width: Theme.tile) } } }
                    if !results.tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Songs").font(.shelfTitle)
                            ForEach(Array(results.tracks.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { app.audio.play(results.tracks, startAt: i) } }
                        }
                        .padding(.horizontal, Theme.margin)
                    }
                    if !results.photos.isEmpty {
                        Shelf("Photos") {
                            ForEach(Array(results.photos.enumerated()), id: \.element.id) { i, p in
                                Button { nav.viewer = PhotoViewer(results.photos, index: i) } label: {
                                    Artwork(Art.thumb(app.rotator.photo(p)), points: CGSize(width: 130, height: 130), preview: p.placeholder).frame(width: 130, height: 130).artworkShape().cardHighlight()
                                }
                                .cardButton().accessibilityLabel("Photo")
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .overlay {
            if text.isEmpty { ContentUnavailableView("Search Your Server", systemImage: "magnifyingglass", description: Text("Movies, shows, music and photos.")) }
            else if results?.isEmpty == true { ContentUnavailableView.search(text: text) }
            else if let error, results == nil { Unavailable(error: error) }
        }
        .modifier(SearchBar(text: $text, prompt: "Movies, music, photos"))
        .navigationTitle("Search")
        .task(id: text) {
            let query = text.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return results = nil }
            // Waits for a pause in typing.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            error = nil
            do {
                guard let client = app.client, !app.offlineMode else { throw APIError.offline }
                results = try await client.search(query)
            } catch is CancellationError {} catch {
                results = nil
                self.error = error
            }
        }
    }
}

/// Where to write what to look for. On iPhone and iPad it has its own field: the one of the system
/// goes where each version decides, and between the tab bar and the mini player it can be out of sight.
private struct SearchBar: ViewModifier {
    @Binding var text: String
    let prompt: String
    #if os(iOS)
    @FocusState private var isFocused: Bool
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(prompt, text: $text)
                        .focused($isFocused).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .frame(maxHeight: .infinity)
                    if !text.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { text = ""; isFocused = true }.buttonStyle(.icon(34, 34)).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 16).padding(.trailing, 8).frame(height: 48)
                .contentShape(.capsule).onTapGesture { isFocused = true }
                .floatingSurface()
                .padding(.horizontal, Theme.margin).padding(.vertical, 8)
            }
            .inlineTitle()
            .task {
                // Ready to type when it opens, but not when coming back from a result.
                guard text.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { isFocused = true }
            }
    }
    #else
    func body(content: Content) -> some View { content.searchable(text: $text, prompt: prompt) }
    #endif
}
