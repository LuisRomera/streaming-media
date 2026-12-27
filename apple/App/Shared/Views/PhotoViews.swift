import APIClient
import CoreModels
import DesignSystem
import ImagePipeline
import MediaEngine
import SwiftUI

/// Grid of photos by date. Only the rows on screen exist, whatever the size of the library.
struct PhotoGridView: View {
    let title: String
    let album: PhotoAlbum?
    @State private var model: PhotoGridModel
    @State private var rows: [Row] = []
    @State private var columns = 0
    @State private var isSelecting = false
    @State private var selection: Set<MediaID> = []
    @State private var scroll = ScrollState()
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""
    @State private var deleting: PendingDeletion?
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    @Environment(\.dismiss) private var dismiss

    init(title: String, filter: PhotoFilter, album: PhotoAlbum? = nil) {
        self.title = title
        self.album = album
        _model = State(initialValue: PhotoGridModel(filter, grouping: album == nil ? .day : .month))
    }

    /// A title or a line of photos.
    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case header(String), photos(Range<Int>) }
        var id: Int
        var kind: Kind
    }
    /// Position of the scroll view, read only by the date scrubber.
    @Observable final class ScrollState { var fraction = 0.0 }

    #if os(tvOS)
    private let minimum: CGFloat = 220, gap: CGFloat = 20
    #elseif os(macOS)
    private let minimum: CGFloat = 150, gap: CGFloat = 3
    #else
    private let minimum: CGFloat = 112, gap: CGFloat = 2
    #endif

    var body: some View {
        GeometryReader { g in
            let side = columns > 0 ? (g.size.width - inset * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns) : minimum
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: gap) {
                        ForEach(rows) { row in
                            switch row.kind {
                            case .header(let day):
                                Text(Formatting.section(day: day, grouping: model.grouping)).font(.title3.weight(.bold))
                                    .padding(.leading, inset == 0 ? 16 : 0).frame(height: 56, alignment: .bottomLeading).padding(.bottom, 8)
                                    .accessibilityAddTraits(.isHeader)
                            case .photos(let range):
                                HStack(spacing: gap) { ForEach(range, id: \.self) { i in cell(i, side) } }
                            }
                        }
                    }
                    .padding(.horizontal, inset)
                    .background {
                        GeometryReader { content in
                            let frame = content.frame(in: .scrollView)
                            Color.clear.onChange(of: frame.minY) { _, y in scroll.fraction = min(1, max(0, -y / max(1, frame.height - g.size.height))) }
                        }
                    }
                }
                .scrollIndicators(.never)
                #if !os(tvOS)
                .overlay(alignment: .trailing) {
                    if model.timeline.count > 200 {
                        DateScrubber(model: model, scroll: scroll) { index in
                            if let row = row(containing: index) { proxy.scrollTo(row, anchor: .top) }
                        }
                    }
                }
                #endif
            }
            .onChange(of: g.size.width, initial: true) { _, width in
                columns = max(3, Int((width - inset * 2 + gap) / (minimum + gap)))
                layout()
            }
        }
        .onChange(of: model.timeline) { layout() }
        .overlay {
            if model.timeline.count == 0 {
                if model.hasLoaded { ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle.angled") } else if let error = model.error { Unavailable(error: error) { await model.load(app) } } else { ProgressView() }
            }
        }
        .navigationTitle(isSelecting ? (selection.isEmpty ? "Select Items" : "\(selection.count) Selected") : title)
        .toolbar { toolbar }
        #if os(iOS)
        .toolbar(isSelecting ? .visible : .automatic, for: .bottomBar)
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        #endif
        .task(id: ReloadKey(key: "", revision: app.revision, offline: app.isOffline)) { await model.load(app) }
        #if !os(tvOS)
        .refreshable { await model.load(app) }
        #endif
        .alert("Rename Album", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { if let album, await app.attempt("Album renamed", { try await $0.renamePhotoAlbum(album.id, name) }) { app.contentsChanged() } } }
        }
        .confirmationDialog("Delete this album?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete Album", role: .destructive) {
                Task { if let album, await app.attempt("Album deleted", { try await $0.deletePhotoAlbum(album.id) }) { app.contentsChanged(); dismiss() } }
            }
        } message: { Text("The photos stay in your library.") }
        .confirmDeletion($deleting) { gone in
            model.remove(gone)
            selection.subtract(gone)
            if selection.isEmpty { isSelecting = false }
        }
    }
    private var inset: CGFloat {
        #if os(iOS)
        0
        #else
        Theme.margin
        #endif
    }

    private func layout() {
        guard columns > 0 else { return }
        var new: [Row] = []
        for section in model.timeline.sections {
            // Rows are never negative, so headers can't clash with them.
            new.append(Row(id: -section.start - 1, kind: .header(section.day)))
            for start in stride(from: section.start, to: section.start + section.count, by: columns) {
                new.append(Row(id: start, kind: .photos(start..<min(start + columns, section.start + section.count))))
            }
        }
        if new != rows { rows = new }
    }
    private func row(containing index: Int) -> Int? {
        guard let s = model.timeline.section(at: index) else { return nil }
        let section = model.timeline.sections[s], line = section.start + (index - section.start) / columns * columns
        return line == section.start ? -section.start - 1 : line
    }

    private func cell(_ index: Int, _ side: CGFloat) -> some View {
        PhotoCell(model: model, index: index, side: side, isSelecting: isSelecting, selection: selection) { photo in
            if isSelecting { if selection.remove(photo.id) == nil { selection.insert(photo.id) } } else { open(index) }
        }
        #if !os(tvOS)
        .contextMenu {
            if let photo = model.photo(at: index) {
                PhotoMenu(ids: [photo.id], favorite: photo.favorite) { model.setFavorite([photo.id], $0) }
                Button("Select", systemImage: "checkmark.circle") { isSelecting = true; selection.insert(photo.id) }
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .photos([photo]) }.disabled(app.isOffline)
            }
        }
        #endif
    }

    private func open(_ index: Int) {
        nav.viewer = PhotoViewer(count: { [model] in model.timeline.count }, index: index, photo: { [model] in model.photo(at: $0) },
                                 appeared: { [model, app] in model.appeared($0, app) },
                                 onFavorite: { [model] in model.setFavorite([$0], $1) },
                                 onDelete: { [model] in model.remove([$0]) },
                                 references: { [app, filter = model.filter] in (try? await app.fetchOrCached(.photoIDs(filter))) ?? [] })
    }
    private func slideshow(from ids: Set<MediaID>? = nil) {
        Task {
            guard let all = try? await app.fetchOrCached(.photoIDs(model.filter)) else { return app.show(APIError.offline) }
            nav.slideshow = SlideshowController(ids.map { ids in all.filter { ids.contains($0.id) } } ?? all)
        }
    }

    // Actions -------------------------------------------------------------------------

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { isSelecting = false; selection = [] } }
            #if os(iOS)
            ToolbarItemGroup(placement: .bottomBar) { selectionActions }
            #elseif os(macOS)
            ToolbarItemGroup { selectionActions }
            #endif
        } else {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Slideshow", systemImage: "play.rectangle") { slideshow() }.disabled(model.timeline.count == 0)
                #if !os(tvOS)
                Button("Select", systemImage: "checkmark.circle") { isSelecting = true }.disabled(model.timeline.count == 0)
                #endif
                Menu("View", systemImage: "ellipsis") {
                    #if !os(tvOS)
                    if model.filter == .all { UploadButton(kind: .photos) }
                    #endif
                    Picker("Group by", selection: Binding { model.grouping } set: { model.grouping = $0 }) {
                        Text("Days").tag(PhotoTimeline.Grouping.day)
                        Text("Months").tag(PhotoTimeline.Grouping.month)
                        Text("Years").tag(PhotoTimeline.Grouping.year)
                    }
                    if let album {
                        downloadAll(.photoAlbum, "\(album.id)")
                        #if !os(tvOS)
                        Button("Share Link…", systemImage: "link") { nav.sheet = .shareAlbum(album) }
                        #endif
                        Button("Rename…", systemImage: "pencil") { name = album.name; isRenaming = true }
                        Button("Delete Album", systemImage: "trash", role: .destructive) { isDeleting = true }
                    } else if let dir = model.filter.dir { downloadAll(.photoFolder, dir) }
                }
            }
        }
    }
    @ViewBuilder private func downloadAll(_ kind: OfflineKind, _ key: String) -> some View {
        #if !os(tvOS)
        GroupDownloadButton(kind: kind, key: key) {
            guard let ids = try? await app.fetchOrCached(.photoIDs(model.filter)) else { return app.show(APIError.offline) }
            await app.download(photos: ids.map(\.id), as: kind, key: key, title: title)
        }
        #endif
    }
    #if !os(tvOS)
    @ViewBuilder private var selectionActions: some View {
        let ids = Array(selection)
        Group {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = PendingDeletion(name: ids.count == 1 ? "this item" : "\(ids.count) items", files: ids) }.disabled(app.isOffline)
            Button("Favorite", systemImage: "heart") {
                Task { if await app.attempt("Added to Favorites", { try await $0.setFavorite(ids, true) }) { model.setFavorite(Set(ids), true); finish() } }
            }
            Button("Add to Album", systemImage: "rectangle.stack.badge.plus") { nav.sheet = .addToAlbum(ids) }
            Button("Download", systemImage: "arrow.down.circle") {
                Task { await app.download(photos: ids, as: .photos, key: UUID().uuidString, title: "Selected Photos") }
                finish()
            }
            // A phone has no room for more buttons.
            Menu("More", systemImage: "ellipsis") {
                #if os(iOS)
                if app.watch.isAvailable { Button("Send to Apple Watch", systemImage: "applewatch") { app.watch.send(photos: ids); finish() } }
                #endif
                Button("Slideshow", systemImage: "play.rectangle") { slideshow(from: selection); finish() }
                if let album {
                    Button("Remove from Album", systemImage: "rectangle.stack.badge.minus") {
                        Task { if await app.attempt("Removed from \(album.name)", { try await $0.remove(ids, fromPhotoAlbum: album.id) }) { finish(); app.contentsChanged() } }
                    }
                }
            }
        }
        .disabled(selection.isEmpty)
    }
    private func finish() {
        isSelecting = false
        selection = []
    }
    #endif
}

private struct PhotoCell: View {
    let model: PhotoGridModel
    let index: Int
    let side: CGFloat
    let isSelecting: Bool
    let selection: Set<MediaID>
    let action: (Photo) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let photo = model.photo(at: index).map(app.rotator.photo), isSelected = photo.map { selection.contains($0.id) } ?? false
        Button { if let photo { action(photo) } } label: {
            Artwork(Art.thumb(photo), points: CGSize(width: side, height: side), symbol: photo == nil ? "" : "photo", preview: photo?.placeholder)
                .frame(width: side, height: side)
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 4) {
                        if photo?.favorite == true { Image(systemName: "heart.fill") }
                        if photo?.motion != nil { Image(systemName: "livephoto") }
                        if let photo, photo.isVideo { Text(Formatting.clock(Double(photo.durationMs) / 1000)).monospacedDigit() }
                    }
                    .font(.caption2.weight(.bold)).foregroundStyle(.white).shadow(color: .black.opacity(0.7), radius: 2).padding(5)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette)
                            .foregroundStyle(isSelected ? Theme.onAccent : .white, isSelected ? Theme.accent : .clear).font(.title3).shadow(radius: 2).padding(5)
                    }
                }
                .opacity(isSelected ? 0.75 : 1)
                .contentShape(.rect)
                #if os(tvOS)
                .artworkShape().cardHighlight()
                #endif
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        #else
        .buttonStyle(.touch)
        #endif
        .onChange(of: model.generation, initial: true) { model.appeared(index, app) }
        .accessibilityLabel(label(photo)).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    private func label(_ photo: Photo?) -> String {
        guard let photo else { return "Loading" }
        let kind = photo.isVideo ? "Video" : photo.motion != nil ? "Live Photo" : "Photo"
        return photo.taken.flatMap { ServerDate.capture($0) }.map { "\(kind), \($0.formatted(date: .long, time: .shortened))" } ?? kind
    }
}

#if !os(tvOS)
/// Handle at the right edge that jumps to any date.
private struct DateScrubber: View {
    let model: PhotoGridModel
    let scroll: PhotoGridView.ScrollState
    let onJump: (Int) -> Void
    @State private var dragged: Double?

    var body: some View {
        GeometryReader { g in
            let height = g.size.height - 40, fraction = dragged ?? scroll.fraction
            ZStack(alignment: .topTrailing) {
                if dragged != nil {
                    ForEach(marks(height)) { mark in
                        Text(mark.label).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.thinMaterial, in: .capsule).offset(x: -34, y: 20 + height * mark.fraction - 8)
                    }
                }
                HStack(spacing: 8) {
                    if dragged != nil { Text(label(fraction)).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8).floatingSurface().padding(.trailing, 44) }
                    Capsule().fill(dragged == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent)).frame(width: 5, height: 44).padding(.leading, 24).padding(.trailing, 4)
                        .contentShape(.rect)
                        .gesture(DragGesture(coordinateSpace: .named("scrubber")).onChanged { drag in
                            let f = min(1, max(0, (drag.location.y - 20) / height))
                            dragged = f
                            onJump(min(model.timeline.count - 1, Int(f * Double(model.timeline.count))))
                        }.onEnded { _ in dragged = nil })
                }
                .offset(y: 20 + height * fraction - 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .coordinateSpace(.named("scrubber"))
        .animation(Theme.quick, value: dragged == nil)
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: dragged.map(label))
        #endif
        .accessibilityElement()
        .accessibilityLabel("Date").accessibilityValue(label(scroll.fraction))
        .accessibilityAdjustableAction { direction in
            let step = max(1, model.timeline.count / 20), now = Int(scroll.fraction * Double(model.timeline.count))
            onJump(min(model.timeline.count - 1, max(0, direction == .increment ? now + step : now - step)))
        }
    }
    /// Years, without overlapping.
    private func marks(_ height: Double) -> [PhotoTimeline.Mark] {
        var last = -Double.infinity
        return model.marks.filter { m in
            guard m.fraction * height - last > 24 else { return false }
            last = m.fraction * height
            return true
        }
    }
    private func label(_ fraction: Double) -> String {
        let t = model.timeline
        return t.section(at: min(t.count - 1, Int(fraction * Double(t.count)))).map { Formatting.section(day: t.sections[$0].day, grouping: .month) } ?? ""
    }
}

struct PhotoMenu: View {
    let ids: [MediaID]
    let favorite: Bool
    let onFavorite: (Bool) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        Button(favorite ? "Remove from Favorites" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
            Task { if await app.attempt(nil, { try await $0.setFavorite(ids, !favorite) }) { onFavorite(!favorite) } }
        }
        Button("Add to Album…", systemImage: "rectangle.stack.badge.plus") { nav.sheet = .addToAlbum(ids) }
        Button("Download", systemImage: "arrow.down.circle") { Task { await app.download(photos: ids, as: .photos, key: UUID().uuidString, title: "Selected Photos") } }
        #if os(iOS)
        SendToWatchButton { app.watch.send(photos: ids) }
        #endif
        if ids.count == 1 { Button("Edit Details…", systemImage: "pencil") { nav.sheet = .edit(.file(ids[0])) }.disabled(app.isOffline) }
    }
}
#endif

struct PhotoAlbumsView: View {
    @Environment(AppModel.self) private var app
    @State private var isNaming = false
    @State private var name = ""
    var body: some View {
        ResourceView(.photoAlbums) { albums, _ in
            ScrollView {
                CardGrid {
                    ForEach(albums) { a in
                        NavigationLink(value: Route.photoAlbum(a)) {
                            MediaCard(art: Art.thumb(a.cover, .medium), title: a.name, subtitle: Formatting.count(a.count, "item"), size: CGSize(width: Theme.tile, height: Theme.tile), symbol: "rectangle.stack")
                        }
                        .cardButton()
                    }
                }
                .padding(.vertical, 12)
            }
            .overlay { if albums.isEmpty { ContentUnavailableView("No Albums", systemImage: "rectangle.stack", description: Text("Select photos to group them in an album.")) } }
        }
        .navigationTitle("Albums")
        .toolbar { Button("New Album", systemImage: "plus") { name = ""; isNaming = true }.disabled(app.isOffline) }
        .alert("New Album", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { if await app.attempt("Album created", { _ = try await $0.createPhotoAlbum(name, ids: []) }) { app.contentsChanged() } } }
        }
    }
}

struct PhotoFoldersView: View {
    var path: String?
    var body: some View {
        ResourceView(.photoFolders(path)) { folders, _ in
            ScrollView { FolderGrid(folders: folders).padding(.vertical, 12) }
                .overlay { if folders.isEmpty { ContentUnavailableView("No Folders", systemImage: "folder") } }
        }
        .navigationTitle("Folders")
    }
}
private struct FolderGrid: View {
    let folders: [MediaFolder]
    var body: some View {
        CardGrid {
            ForEach(folders) { f in
                NavigationLink(value: Route.photoFolder(f)) {
                    MediaCard(art: Art.thumb(f.cover, .medium), title: f.name, subtitle: Formatting.count(f.count, "item"), size: CGSize(width: Theme.tile, height: Theme.tile), symbol: "folder")
                }
                .cardButton()
            }
        }
    }
}

/// Subfolders and photos of a folder.
struct PhotoFolderView: View {
    let folder: MediaFolder
    @State private var children = Loader<[MediaFolder]>()
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(spacing: 0) {
            if let list = children.value, !list.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) { ForEach(list) { f in NavigationLink(value: Route.photoFolder(f)) { Label(f.name, systemImage: "folder.fill") }.buttonStyle(.bordered) } }
                        .padding(.horizontal, Theme.margin).padding(.vertical, 8)
                }
                .scrollIndicators(.never)
            }
            PhotoGridView(title: folder.name, filter: PhotoFilter(dir: folder.path, recursive: true)).id(folder.path)
        }
        .task(id: folder.path) { await children.load(.photoFolders(folder.path), app) }
    }
}

struct AddToAlbumView: View {
    let ids: [MediaID]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        NavigationStack {
            ResourceView(.photoAlbums) { albums, _ in
                List {
                    Section("New Album") {
                        HStack {
                            TextField("Name", text: $name)
                            Button("Create") { add("Added to \(name)") { [name, ids] in _ = try await $0.createPhotoAlbum(name, ids: ids) } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Section("Your Albums") {
                        ForEach(albums) { a in
                            Button { add("Added to \(a.name)") { [ids] in try await $0.add(ids, toPhotoAlbum: a.id) } } label: {
                                HStack(spacing: 12) {
                                    Artwork(Art.thumb(a.cover), side: 44, symbol: "rectangle.stack").frame(width: 44, height: 44).artworkShape(Theme.Radius.small)
                                    VStack(alignment: .leading) { Text(a.name); Text(Formatting.count(a.count, "item")).font(.footnote).foregroundStyle(.secondary) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                            #if !os(tvOS)
                            .buttonStyle(.touch)
                            #endif
                        }
                    }
                }
            }
            .navigationTitle("Add \(Formatting.count(Int64(ids.count), "Item"))").inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 420, height: 480)
        #endif
    }
    private func add(_ message: String, _ action: @escaping (APIClient) async throws -> Void) {
        Task {
            if await app.attempt(message, action) { app.contentsChanged() }
            dismiss()
        }
    }
}

/// Photos tab of the iPhone.
struct PhotosTabView: View {
    var body: some View {
        PhotoGridView(title: "Photos", filter: .all)
            .toolbar {
                #if os(iOS)
                let placement = ToolbarItemPlacement.topBarLeading
                #else
                let placement = ToolbarItemPlacement.automatic
                #endif
                ToolbarItem(placement: placement) {
                    Menu("Collections", systemImage: "square.grid.2x2") {
                        NavigationLink(value: Route.photoFavorites) { Label("Favorites", systemImage: "heart") }
                        NavigationLink(value: Route.photoAlbums) { Label("Albums", systemImage: "rectangle.stack") }
                        NavigationLink(value: Route.photoFolders) { Label("Folders", systemImage: "folder") }
                        NavigationLink(value: Route.photoVideos) { Label("Videos", systemImage: "video") }
                        #if !os(tvOS)
                        NavigationLink(value: Route.photoMap) { Label("Map", systemImage: "map") }
                        NavigationLink(value: Route.duplicates) { Label("Duplicates", systemImage: "square.on.square") }
                        #endif
                    }
                }
            }
    }
}
