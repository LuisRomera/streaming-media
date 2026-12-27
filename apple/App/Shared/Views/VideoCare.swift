import APIClient
import CoreModels
import DesignSystem
import SwiftUI

#if !os(tvOS)
/// Films or episodes with several files, to choose which one stays.
struct VideoDuplicatesView: View {
    let category: CoreModels.Category
    @Environment(AppModel.self) private var app
    @State private var found: VideoDuplicates?
    @State private var error: (any Error)?
    /// File to keep in each group, when it isn't the suggested one.
    @State private var chosen: [MediaID: MediaID] = [:]
    @State private var confirming: VideoGroup?
    @State private var isDeleting = false

    var body: some View {
        Group {
            if let found { list(found) } else if let error { Unavailable(error: error, isRecent: true) { await load() } } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Duplicates")
        .confirmationDialog("Delete \(Formatting.count(Int64((confirming?.files.count ?? 1) - 1), "file"))?", isPresented: Binding { confirming != nil } set: { if !$0 { confirming = nil } }, titleVisibility: .visible, presenting: confirming) { group in
            Button("Move to Trash", role: .destructive) { Task { await remove(group) } }
        } message: { group in Text("“\(kept(group)?.name ?? "")” stays. The others can be recovered from the trash of your server for 30 days.") }
        .task(id: ReloadKey(key: category.rawValue, revision: app.revision, offline: app.isOffline)) { await load() }
    }

    private func list(_ found: VideoDuplicates) -> some View {
        List {
            if !found.groups.isEmpty {
                Text(Formatting.count(found.copies, "extra file") + " taking up " + Formatting.bytes(found.bytes)
                     + (found.total > found.groups.count ? ". Showing \(found.groups.count) of \(found.total.formatted()) groups." : "."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(found.groups) { section($0) }
        }
        .overlay {
            if found.groups.isEmpty { ContentUnavailableView("No Duplicates", systemImage: "checkmark.circle", description: Text("Every one of them has a single file.")) }
        }
        .refreshable { await load() }
    }
    private func section(_ group: VideoGroup) -> some View {
        let keep = kept(group)
        return Section {
            if let first = group.files.first {
                NavigationLink(value: Route.title(first.titleId)) {
                    HStack(spacing: 14) {
                        Artwork(Art.artwork(first.poster) ?? Art.thumb(first.id, .small), points: CGSize(width: 50, height: 75), symbol: "film").frame(width: 50, height: 75).artworkShape(Theme.Radius.small)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(first.label).font(.headline)
                            Text(group.identical ? "Exact copies: the same size and length" : "\(group.files.count) versions").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            ForEach(group.files) { file in
                let stays = file.id == keep?.id
                Button { withAnimation(Theme.quick) { chosen[group.id] = file.id } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: stays ? "checkmark.circle.fill" : "circle").foregroundStyle(stays ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.summary).foregroundStyle(stays ? .primary : .secondary)
                            Text(file.path).font(.footnote).foregroundStyle(.secondary).lineLimit(3).truncationMode(.head)
                            if file.error != nil { Label("It can't be read", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
                            if file.watched { Label("Watched", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        if stays { Text("Keep").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.touch).accessibilityAddTraits(stays ? .isSelected : [])
                .contextMenu { Button("Play", systemImage: "play") { Task { await app.play(video: file.id) } } }
            }
            Button(group.files.count > 2 ? "Delete the Others" : "Delete the Other", systemImage: "trash", role: .destructive) { confirming = group }
                .disabled(isDeleting || app.isOffline || keep?.error != nil)
        }
    }
    private func kept(_ group: VideoGroup) -> VideoGroup.File? { group.files.first { $0.id == chosen[group.id] } ?? group.files.first }

    private func load() async {
        do {
            guard let client = app.client, !app.isOffline else { throw APIError.offline }
            found = try await client.videoDuplicates(category)
            error = nil
        } catch is CancellationError {} catch { if found == nil { self.error = error } }
    }
    private func remove(_ group: VideoGroup) async {
        guard let keep = kept(group) else { return }
        isDeleting = true
        defer { isDeleting = false }
        var failure: String?, removed = 0
        await app.attempt(nil) { client in
            let result = try await client.keepVideo(keep.id, removing: group.files.map(\.id).filter { $0 != keep.id })
            (removed, failure) = (result.removed, result.failed.first?.error)
        }
        if let failure { app.show(APIError.server(status: 409, message: failure)) } else if removed > 0 { app.toast = Toast(message: "Moved to the trash", symbol: "trash.fill") }
        app.contentsChanged()
    }
}

/// Videos without information, and those that can't be read.
struct UnrecognizedView: View {
    let category: CoreModels.Category
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @State private var found: UnrecognizedVideos?
    @State private var error: (any Error)?
    @State private var matching: UnrecognizedVideos.Title?

    var body: some View {
        Group {
            if let found { list(found) } else if let error { Unavailable(error: error, isRecent: true) { await load() } } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Unrecognized")
        .sheet(item: $matching) { MatchView(title: $0) }
        .task(id: ReloadKey(key: category.rawValue, revision: app.revision, offline: app.isOffline)) { await load() }
    }

    private func list(_ found: UnrecognizedVideos) -> some View {
        List {
            if !found.searchable {
                Label("Videos are recognized with TMDB, which needs a free key. Add it in the settings of the web page of your server.", systemImage: "key").font(.subheadline).foregroundStyle(.secondary)
            } else if found.pending > 0 {
                Text("\(Formatting.count(found.pending, "title")) waiting to be looked up.").font(.subheadline).foregroundStyle(.secondary)
            }
            if !found.titles.isEmpty {
                Section("Without Information (\(found.total.formatted()))") {
                    ForEach(found.titles) { title in
                        Button { matching = title } label: {
                            HStack(spacing: 14) {
                                Artwork(Art.thumb(title.file, .small), points: CGSize(width: 96, height: 54), symbol: "film").frame(width: 96, height: 54).artworkShape(Theme.Radius.small)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(title.year > 0 ? "\(title.title) (\(String(title.year)))" : title.title).font(.headline)
                                    if let path = title.path { Text(path).font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head) }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent).accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.touch).accessibilityHint("Finds which one it is")
                        .modifier(Options(edit: .title(title.id), open: title.id, accept: { await accept(titles: [title.id]) }))
                    }
                }
            }
            if !found.episodes.isEmpty {
                Section {
                    ForEach(found.episodes) { episode in
                        Button { nav.sheet = .edit(.episode(episode.id)) } label: {
                            row("\(episode.show) · S\(episode.season)E\(episode.number)" + (episode.name.map { " \($0)" } ?? ""), episode.path ?? "")
                        }
                        .buttonStyle(.touch)
                        .modifier(Options(edit: .episode(episode.id), open: episode.titleId, accept: { await accept(episodes: [episode.id]) }))
                    }
                } header: { Text("Episodes That TMDB Doesn't Have (\(found.episodesTotal.formatted()))") } footer: { Text("Their number may be wrong in the name of the file.") }
            }
            if !found.unreadable.isEmpty {
                Section("Files That Can't Be Read (\(found.unreadable.count.formatted()))") {
                    ForEach(found.unreadable) { file in
                        NavigationLink(value: Route.title(file.titleId)) {
                            VStack(alignment: .leading, spacing: 3) {
                                row(file.name, file.path)
                                Text(file.error).font(.caption).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if found.searchable, found.titles.isEmpty, found.episodes.isEmpty, found.unreadable.isEmpty {
                ContentUnavailableView("Everything Is Recognized", systemImage: "checkmark.seal", description: Text("Videos without information will appear here."))
            }
        }
        .refreshable { await load() }
    }
    private func row(_ name: String, _ path: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.headline)
            Text(path).font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
    private struct Options: ViewModifier {
        let edit: MetadataTarget
        let open: MediaID
        let accept: () async -> Void
        @Environment(Navigator.self) private var nav
        func body(content: Content) -> some View {
            content
                .contextMenu {
                    Button("Show Details", systemImage: "info.circle") { nav.push(.title(open)) }
                    Button("Edit Details…", systemImage: "pencil") { nav.sheet = .edit(edit) }
                    Button("Leave It as It Is", systemImage: "checkmark") { Task { await accept() } }
                }
                .swipeActions {
                    Button("Leave It", systemImage: "checkmark") { Task { await accept() } }.tint(.green)
                    Button("Edit", systemImage: "pencil") { nav.sheet = .edit(edit) }.tint(.blue)
                }
        }
    }

    private func load() async {
        do {
            guard let client = app.client, !app.isOffline else { throw APIError.offline }
            found = try await client.unrecognizedVideos(category)
            error = nil
        } catch is CancellationError {} catch { if found == nil { self.error = error } }
    }
    private func accept(titles: [MediaID] = [], episodes: [MediaID] = []) async {
        if await app.attempt("It won't be listed again", { try await $0.acceptUnrecognized(titles: titles, episodes: episodes) }) { app.contentsChanged() }
    }
}

/// Search in TMDB for the film or show that some files are.
private struct MatchView: View {
    let title: UnrecognizedVideos.Title
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var year = ""
    @State private var results: [TitleCandidate]?
    @State private var error: String?
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Title", text: $text).onSubmit { Task { await search() } }
                    TextField("Year (optional)", text: $year)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Button("Search", systemImage: "magnifyingglass") { Task { await search() } }.disabled(isBusy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: { if let path = title.path { Text(path) } }
                if let error { Text(error).foregroundStyle(.red) }
                if isBusy { ProgressView().frame(maxWidth: .infinity) }
                if let results {
                    Section {
                        ForEach(results) { r in
                            Button { Task { await choose(r) } } label: {
                                HStack(alignment: .top, spacing: 14) {
                                    AsyncImage(url: r.posterUrl.flatMap(URL.init(string:))) { $0.resizable().scaledToFill() } placeholder: { Rectangle().fill(.quaternary) }
                                        .frame(width: 54, height: 81).artworkShape(Theme.Radius.small)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(r.year.map { "\(r.title) (\(String($0)))" } ?? r.title).font(.headline)
                                        if let o = r.overview { Text(o).font(.footnote).foregroundStyle(.secondary).lineLimit(4) }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.touch).disabled(isBusy)
                        }
                        if results.isEmpty { Text("No results. Try the original title or remove the year.").foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Find It").inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
        .task {
            guard results == nil, text.isEmpty else { return }
            text = title.parsedTitle
            year = title.parsedYear.map(String.init) ?? ""
            await search()
        }
    }
    private func search() async {
        await run { results = try await $0.candidates(for: title.id, text, year: Int(year)) }
    }
    private func choose(_ r: TitleCandidate) async {
        await run {
            try await $0.match(title.id, to: r.tmdbId)
            app.toast = Toast(message: "It is “\(r.title)”")
            app.contentsChanged()
            dismiss()
        }
    }
    private func run(_ action: (APIClient) async throws -> Void) async {
        guard let client = app.client else { return }
        (isBusy, error) = (true, nil)
        defer { isBusy = false }
        do { try await action(client) } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}
#endif
