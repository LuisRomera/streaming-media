import APIClient
import CoreModels
import DesignSystem
import ServerConfig
import SwiftUI

/// Movies and shows saved for later, on every device.
struct WatchlistView: View {
    var body: some View {
        ResourceView(.watchlist, isRecent: true) { titles, _ in
            ScrollView {
                CardGrid(minimum: Theme.tile * 0.72) {
                    ForEach(titles) { t in NavigationLink(value: Route.title(t.id)) { PosterCard(card: t) }.cardButton() }
                }
                .padding(.vertical, 12)
            }
            .overlay {
                if titles.isEmpty { ContentUnavailableView("Nothing Saved", systemImage: "bookmark", description: Text("Use the bookmark in the page of a movie or a show to keep it here.")) }
            }
        }
        .navigationTitle("My List")
    }
}

/// Adds a title to My List or takes it out.
struct WatchlistButton: View {
    let title: TitleDetail
    let isListed: Bool
    @Environment(AppModel.self) private var app
    var body: some View {
        Button(isListed ? "Remove from My List" : "Add to My List", systemImage: isListed ? "bookmark.fill" : "bookmark") {
            Task {
                if await app.attempt(isListed ? "Removed from My List" : "Added to My List", { [title, isListed] in try await $0.setListed(!isListed, title: title.id) }) { app.contentsChanged() }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.pill)
    }
}

/// Photos of today's date in earlier years. Takes no space without them, or when the server is older.
struct MemoriesShelf: View {
    @State private var loader = Loader<[Memory]>()
    @Environment(AppModel.self) private var app
    /// Draws it again when coming back on another day.
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let day = Memory.day(), year = Int(day.prefix(4)) ?? 0
        Group {
            if let years = loader.value, !years.isEmpty {
                Shelf("On This Day") {
                    ForEach(years) { m in
                        if let cover = m.items.first {
                            NavigationLink(value: Route.memories(day)) {
                                Artwork(Art.thumb(app.rotator.photo(cover), .medium), points: size, preview: cover.placeholder)
                                    .frame(width: size.width, height: size.height)
                                    .overlay(alignment: .bottomLeading) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(String(m.year)).font(.title3.weight(.bold))
                                            Text("\(Formatting.count(Int64(year - m.year), "year")) ago · \(Formatting.count(m.count, "item"))").font(.footnote)
                                        }
                                        .lineLimit(1).foregroundStyle(.white).padding(12)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                        .background { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
                                    }
                                    .artworkShape().cardHighlight()
                                    .accessibilityElement(children: .combine)
                            }
                            .cardButton()
                        }
                    }
                } more: { NavigationLink(value: Route.memories(day)) { ShelfLink("On This Day") }.buttonStyle(.plain) }
            } else { Color.clear.frame(height: 0).accessibilityHidden(true) }
        }
        .task(id: ReloadKey(key: day, revision: app.revision, offline: app.isOffline)) { await loader.load(.memories(day), app) }
    }
    private var size: CGSize { CGSize(width: Theme.tile * 1.45, height: Theme.tile * 1.08) }
}

#if !os(tvOS)
import MapKit

/// Where the photos were taken. The map comes from Apple, which only learns the area on screen.
struct PhotoMapView: View {
    var body: some View {
        ResourceView(.photoMap(.world, zoom: 1), isRecent: true) { map, _ in
            if let area = map.area.flatMap(GeoArea.init) { Places(all: area, first: map.groups) } else {
                ContentUnavailableView("No Photos with a Location", systemImage: "map",
                                       description: Text("Phones save where a photo was taken when their camera is allowed to know the location."))
            }
        }
        .navigationTitle("Map").inlineTitle()
    }

    private struct Places: View {
        @State private var groups: [PhotoMap.Group]
        @State private var position: MapCameraPosition
        @State private var view: Resource<PhotoMap>?
        @State private var width: CGFloat = 400
        @Environment(AppModel.self) private var app
        @Environment(Navigator.self) private var nav

        init(all: GeoArea, first: [PhotoMap.Group]) {
            _groups = State(initialValue: first)
            // A margin around the places, and never closer than a neighbourhood.
            let span = MKCoordinateSpan(latitudeDelta: min(150, max(0.02, (all.north - all.south) * 1.4)), longitudeDelta: min(350, max(0.02, (all.east - all.west) * 1.4)))
            _position = State(initialValue: .region(MKCoordinateRegion(center: .init(latitude: (all.south + all.north) / 2, longitude: (all.west + all.east) / 2), span: span)))
        }
        var body: some View {
            Map(position: $position) {
                ForEach(groups) { g in
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: g.latitude, longitude: g.longitude)) {
                        Button { nav.push(.photoArea(g.area)) } label: { Pin(group: g) }.buttonStyle(.plain)
                    }
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControls { MapCompass(); MapScaleView() }
            .background { GeometryReader { g in Color.clear.onChange(of: g.size.width, initial: true) { _, w in width = w } } }
            .onMapCameraChange(frequency: .onEnd) { context in
                let r = context.region
                view = .photoMap(GeoArea(latitude: r.center.latitude, longitude: r.center.longitude, height: r.span.latitudeDelta, width: r.span.longitudeDelta),
                                 zoom: PhotoMap.zoom(degrees: r.span.longitudeDelta, points: width))
            }
            .task(id: ReloadKey(key: view?.key ?? "", revision: app.revision, offline: app.isOffline)) {
                // Not through the cache: every movement of the map is another answer.
                guard let view, let client = app.client, !app.isOffline else { return }
                do { groups = try await client.load(view).groups } catch is CancellationError {} catch { app.show(error) }
            }
        }
    }

    private struct Pin: View {
        let group: PhotoMap.Group
        var body: some View {
            Artwork(Art.thumb(group.cover, .small, rotation: group.rotation), side: 52)
                .frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 9, style: .continuous))
                .padding(2).background(.white, in: .rect(cornerRadius: 11, style: .continuous)).shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                .overlay(alignment: .topTrailing) {
                    if group.count > 1 {
                        Text(group.count.formatted()).font(.caption2.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent, in: .capsule).offset(x: 8, y: -7)
                    }
                }
                .contentShape(.rect)
                .accessibilityElement().accessibilityLabel(Formatting.count(group.count, "photo")).accessibilityAddTraits(.isButton)
        }
    }
}

/// Files stored more than once. Nothing is deleted without choosing and confirming it.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var app
    @State private var found: Duplicates?
    @State private var error: (any Error)?
    @State private var canDelete = true
    /// File to keep in each group, when it isn't the suggested one.
    @State private var chosen: [MediaID: MediaID] = [:]
    @State private var confirming: [DuplicateGroup] = []
    @State private var isConfirming = false
    @State private var isDeleting = false

    var body: some View {
        Group {
            if let found { list(found) } else if let error { Unavailable(error: error, isRecent: true) { await load() } } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Duplicates")
        .toolbar {
            if let groups = found?.groups, groups.count > 1 {
                Button("Delete All Copies Shown", systemImage: "trash") { confirm(groups) }.disabled(!canDelete || isDeleting)
            }
        }
        .confirmationDialog("Delete \(Formatting.count(copies, "copy", "copies"))?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { [confirming] in Task { await remove(confirming) } }
        } message: { Text("One of each stays, with the albums and favorites of its copies. The others can be recovered from the trash of your server for 30 days. Servers without a trash delete them for good.") }
        .task(id: app.isOffline) { await load() }
    }
    private var copies: Int64 { confirming.reduce(0) { $0 + Int64($1.files.count) - 1 } }

    private func list(_ found: Duplicates) -> some View {
        List {
            if let r = found.running {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Comparing files, \(r.done.formatted()) of \(r.total.formatted())").font(.subheadline)
                        ProgressView(value: Double(r.done), total: Double(max(1, r.total)))
                    }
                }
            }
            if !canDelete, !found.groups.isEmpty {
                Label("The photo folders are read-only for the server, so copies can't be deleted from here. With Docker, set PHOTOS_MODE=rw in the .env file and start it again.", systemImage: "lock")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if !found.groups.isEmpty {
                Text(Formatting.count(found.copies, "extra copy", "extra copies") + " taking up " + Formatting.bytes(found.bytes)
                     + (found.total > found.groups.count ? ". Showing \(found.groups.count) of \(found.total.formatted()) groups." : "."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(found.groups) { section($0) }
        }
        .overlay {
            if found.groups.isEmpty, found.running == nil {
                ContentUnavailableView("No Duplicates", systemImage: "checkmark.circle", description: Text("Every photo and video is stored only once. Pictures that look alike but aren't the same file don't count."))
            }
        }
        .refreshable { await load() }
    }
    private func section(_ group: DuplicateGroup) -> some View {
        let keep = kept(group)
        return Section {
            if let first = group.files.first {
                HStack(spacing: 14) {
                    Artwork(Art.thumb(first.id, .small, rotation: first.rotation), side: 76, symbol: first.isVideo ? "video" : "photo").frame(width: 76, height: 76).artworkShape(Theme.Radius.small)
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = first.takenAt.flatMap({ ServerDate.capture($0) }) { Text(date.formatted(date: .long, time: .shortened)) }
                        Text("\(Formatting.count(Int64(group.files.count), "copy", "copies")), \(Formatting.bytes(group.size)) each").foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
            }
            ForEach(group.files) { file in
                let stays = file.id == keep
                Button { chosen[group.id] = file.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: stays ? "checkmark.circle.fill" : "circle").foregroundStyle(stays ? Theme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).foregroundStyle(stays ? .primary : .secondary)
                            Text(file.dir).font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
                            if file.favorite || file.albums > 0 {
                                HStack(spacing: 8) {
                                    if file.favorite { Label("Favorite", systemImage: "heart.fill") }
                                    if file.albums > 0 { Label(Formatting.count(file.albums, "album"), systemImage: "rectangle.stack") }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if stays { Text("Keep").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(stays ? .isSelected : [])
            }
            Button(group.files.count > 2 ? "Delete the Others" : "Delete the Other", systemImage: "trash", role: .destructive) { confirm([group]) }
                .disabled(!canDelete || isDeleting)
        }
    }

    private func kept(_ group: DuplicateGroup) -> MediaID { group.files.first { $0.id == chosen[group.id] }?.id ?? group.id }
    private func confirm(_ groups: [DuplicateGroup]) {
        confirming = groups
        isConfirming = true
    }

    /// Asks to compare what was added since the last time, and follows it while the screen is open.
    private func load() async {
        error = nil
        do {
            guard let client = app.client, !app.isOffline else { throw APIError.offline }
            var now = try await client.findDuplicates()
            canDelete = (try? await client.canDeletePhotos()) ?? true
            found = now
            while now.running != nil {
                try await Task.sleep(for: .seconds(1))
                now = try await client.duplicates()
                found = now
            }
        } catch is CancellationError {} catch {
            self.error = error
            if found != nil { app.show(error) }
        }
    }
    private func remove(_ groups: [DuplicateGroup]) async {
        isDeleting = true
        defer { isDeleting = false }
        var removed = 0, failure: String?
        let done = await app.attempt { client in
            for start in stride(from: 0, to: groups.count, by: 20) {
                let part = groups[start..<min(start + 20, groups.count)].map { g in
                    let keep = kept(g)
                    return APIClient.DuplicateChoice(keep: keep, remove: g.files.map(\.id).filter { $0 != keep })
                }
                let result = try await client.removeDuplicates(part)
                removed += result.removed
                failure = failure ?? result.failed.first?.error
            }
        }
        if let failure { app.show(APIError.server(status: 409, message: failure)) } else if done {
            app.toast = Toast(message: "\(Formatting.count(Int64(removed), "copy", "copies")) moved to the trash")
        }
        if removed > 0 { app.contentsChanged() }
        await load()
    }
}

/// Links that show an album to people without an account.
struct ShareAlbumView: View {
    let album: PhotoAlbum
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var shares: [Share]?
    @State private var error: (any Error)?
    @State private var days = 7
    @State private var server: URL?
    @State private var isCreating = false

    var body: some View {
        NavigationStack {
            Group {
                if let shares { form(shares) } else if let error { Unavailable(error: error, isRecent: true) { await load() } } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Share “\(album.name)”").inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 480, height: 520)
        #else
        // The one of the window is behind the sheet.
        .overlay { ToastOverlay() }
        #endif
        .task {
            // The address for outside home, when there is one: it also works for other people.
            server = addresses.first { !isLocal($0) } ?? addresses.first
            await load()
        }
    }
    private var addresses: [URL] { app.servers.active?.urls ?? [] }
    private func isLocal(_ url: URL) -> Bool { url.host(percentEncoded: false).map(ServerAddress.isLocal) ?? true }

    private func form(_ shares: [Share]) -> some View {
        Form {
            Section {
                Picker("The link lasts", selection: $days) {
                    Text("1 day").tag(1)
                    Text("1 week").tag(7)
                    Text("1 month").tag(30)
                    Text("3 months").tag(90)
                }
                if addresses.count > 1 { Picker("Address", selection: $server) { ForEach(addresses, id: \.self) { Text($0.host() ?? $0.absoluteString).tag(URL?.some($0)) } } }
                Button("Create Link", systemImage: "link") {
                    Task {
                        isCreating = true
                        await app.attempt { [album, days] in try await $0.share(album.id, days: days) }
                        isCreating = false
                        await load()
                    }
                }
                .disabled(isCreating)
            } footer: {
                Text("Anyone with the link can see this album without a password, including what you add to it later, until the link expires. They can't see anything else. Videos are sent as they are, with their date and place if they have them.")
            }
            if let server, !shares.isEmpty {
                Section {
                    ForEach(shares) { row($0, $0.url(server)) }
                } header: { Text("Links") } footer: {
                    if isLocal(server) { Text("“\(server.host() ?? "")” is an address of your home network: the links only work there, or through your VPN.") }
                }
            }
        }
        .formStyle(.grouped)
    }
    private func row(_ share: Share, _ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(url.absoluteString).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            HStack(spacing: 18) {
                if let end = ServerDate.instant(share.expiresAt) { Text("Until \(end.formatted(date: .abbreviated, time: .shortened))").font(.footnote).foregroundStyle(.secondary) }
                Spacer()
                ShareLink(item: url)
                Button("Copy Link", systemImage: "doc.on.doc") {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    #else
                    UIPasteboard.general.url = url
                    #endif
                    app.toast = Toast(message: "Link copied")
                }
                Button("Stop Sharing", systemImage: "trash", role: .destructive) {
                    Task {
                        await app.attempt("The link no longer works") { try await $0.stopSharing(share.id) }
                        await load()
                    }
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }
    private func load() async {
        do {
            guard let client = app.client, !app.isOffline else { throw APIError.offline }
            shares = try await client.shares(of: album.id)
        } catch is CancellationError {} catch { if shares == nil { self.error = error } else { app.show(error) } }
    }
}
#endif
