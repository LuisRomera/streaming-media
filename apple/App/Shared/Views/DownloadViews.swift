import APIClient
import CoreModels
import DesignSystem
import OfflineStore
import SwiftUI

struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        #if os(tvOS)
        ContentUnavailableView("Apple TV Streams Everything", systemImage: "appletv",
                               description: Text("tvOS doesn't let apps keep files: it deletes them whenever it needs the space. Download on your iPhone, iPad or Mac instead. This Apple TV only keeps a small cache of artwork and pages, up to 300 MB."))
            .navigationTitle("Downloads")
        #else
        let mine = app.downloads.items.values.filter { $0.server == app.serverID }
        let busy = mine.filter { $0.state != .finished }.sorted { ($0.added, $0.id) < ($1.added, $1.id) }
        let groups = app.downloads.groups.filter { $0.server == app.serverID }
        List {
            OfflineRow()
            if app.downloads.isConverting {
                Label("The server is converting a video. Keep the app open until it finishes.", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary)
            }
            if !busy.isEmpty {
                Section("In Progress") {
                    ForEach(busy) { DownloadRow(item: $0) }
                    if busy.contains(where: { $0.state.isActive }) { Button("Pause All") { busy.filter(\.state.isActive).forEach { app.downloads.pause($0.id) } } }
                    if busy.contains(where: { $0.state == .paused || $0.state == .failed }) { Button("Resume All") { busy.filter { !$0.state.isActive }.forEach { app.downloads.resume($0.id) } } }
                }
            }
            section("Movies & TV", groups, [.movie, .season])
            section("Music", groups, [.album, .playlist, .songs])
            section("Photos", groups, [.photoAlbum, .photoFolder, .photos])
            if groups.isEmpty, busy.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle", description: Text("Movies, episodes, albums, playlists and photos you download can be used without your server."))
                    .frame(maxWidth: .infinity).plainRow()
            } else {
                Section { NavigationLink(value: Route.storage) { LabeledContent("Storage", value: Formatting.bytes(app.downloads.usage.downloads)) } }
            }
        }
        .navigationTitle("Downloads")
        #endif
    }
    #if !os(tvOS)
    @ViewBuilder private func section(_ title: String, _ all: [DownloadGroup], _ kinds: Set<DownloadGroup.Kind>) -> some View {
        let groups = all.filter { kinds.contains($0.kind) }
        if !groups.isEmpty {
            Section(title) {
                ForEach(groups) { g in
                    NavigationLink(value: Route.downloadGroup(g.id)) {
                        HStack(spacing: 14) {
                            let tall = g.kind == .movie || g.kind == .season
                            Artwork(g.artwork, points: CGSize(width: 54, height: tall ? 81 : 54), symbol: tall ? "film" : "music.note").frame(width: 54, height: tall ? 81 : 54).artworkShape(Theme.Radius.small)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(g.title).font(.headline).lineLimit(2)
                                if !g.subtitle.isEmpty { Text(g.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                                let items = app.downloads.items(in: g), done = items.count { $0.state == .finished }
                                Text(done < items.count ? "\(done) of \(items.count) downloaded" : Formatting.bytes(items.reduce(0) { $0 + $1.received })).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove(g) } } }
                    .contextMenu { Button("Remove Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove(g) } } }
                }
            }
        }
    }
    #endif
}

struct OfflineRow: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Section {
            Toggle(isOn: $app.offlineMode) { Label("Offline Mode", systemImage: "airplane") }
        } footer: {
            Text(app.offlineMode ? "The app makes no network requests." : app.reach == .offline ? "Your server can't be reached, so only saved content is available." : "Uses only what is on this device. It also turns on by itself when your server can't be reached.")
        }
    }
}

private struct DownloadRow: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: 12) {
            Artwork(item.artwork, side: 44, symbol: item.kind == .audio ? "music.note" : "photo").frame(width: 44, height: 44).artworkShape(Theme.Radius.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).lineLimit(1)
                if item.state == .downloading { DownloadBar(progress: app.downloads.progress(of: item.id)) } else {
                    Text(item.state == .failed ? item.failure ?? "Failed" : item.state == .paused ? "Paused" : "Waiting").font(.caption).foregroundStyle(item.state == .failed ? .orange : .secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Group {
                if item.state.isActive { Button("Pause", systemImage: "pause.circle") { app.downloads.pause(item.id) } } else {
                    Button(item.state == .failed ? "Retry" : "Resume", systemImage: item.state == .failed ? "arrow.clockwise.circle" : "play.circle") { app.downloads.resume(item.id) }
                }
                Button("Cancel", systemImage: "xmark.circle") { Task { await app.downloads.remove([item.id]) } }
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.borderless)
        }
    }
}
private struct DownloadBar: View {
    let progress: DownloadProgress
    var body: some View {
        HStack { ProgressView(value: min(1, max(0, progress.fraction))).tint(Theme.accent); Text(Formatting.bytes(progress.received)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
    }
}

struct DownloadGroupView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var nav
    var body: some View {
        if let group = app.downloads.groups.first(where: { $0.id == id }) {
            let items = app.downloads.items(in: group), done = items.filter { $0.state == .finished }
            Group {
                switch group.kind {
                case .album, .playlist, .songs: music(group, done)
                case .movie, .season: video(items)
                case .photoAlbum, .photoFolder, .photos: photos(done)
                }
            }
            .navigationTitle(group.title).inlineTitle()
            .toolbar { Button("Remove Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove(group) } } }
        } else { ContentUnavailableView("Removed", systemImage: "trash") }
    }
    private func music(_ group: DownloadGroup, _ items: [DownloadItem]) -> some View {
        let tracks = items.compactMap { $0.decoded(Track.self) }
        return List {
            CollectionHeader(art: group.artwork, title: group.title, subtitle: group.subtitle, detail: Formatting.bytes(items.reduce(0) { $0 + $1.received }), tracks: tracks) { EmptyView() }
                .plainRow().listRowInsets(EdgeInsets())
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { app.audio.play(tracks, startAt: i) } }
        }
        .listStyle(.plain)
    }
    private func video(_ items: [DownloadItem]) -> some View {
        List(items) { item in
            Button { Task { await app.play(video: item.file) } } label: {
                HStack(spacing: 14) {
                    Artwork(item.artwork, points: CGSize(width: 110, height: 62), symbol: "film").frame(width: 110, height: 62).artworkShape(Theme.Radius.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.subtitle.isEmpty ? item.title : item.subtitle).font(.headline).lineLimit(2)
                        Text(Formatting.bytes(item.received)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    DownloadBadge(item: item)
                }
                .contentShape(.rect)
            }
            #if !os(tvOS)
            .buttonStyle(.plain)
            #endif
            .disabled(item.state != .finished)
            .contextMenu { Button("Remove Download", systemImage: "trash", role: .destructive) { Task { await app.downloads.remove([item.id]) } } }
        }
    }
    private func photos(_ items: [DownloadItem]) -> some View {
        let photos = items.compactMap { $0.decoded(PhotoDetail.self) }.map {
            Photo(id: $0.id, taken: $0.undated ? nil : $0.takenAt, width: $0.width, height: $0.height, isVideo: $0.isVideo, durationMs: $0.durationMs, favorite: $0.favorite, rotation: $0.rotation)
        }
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 3)], spacing: 3) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                    Button { nav.viewer = PhotoViewer(photos, index: i, canDelete: false) } label: {
                        Artwork(Art.thumb(app.rotator.photo(p)), points: CGSize(width: 120, height: 120)).aspectRatio(1, contentMode: .fill)
                            .overlay(alignment: .bottomTrailing) { if p.isVideo { Image(systemName: "video.fill").font(.caption2).foregroundStyle(.white).padding(5) } }
                    }
                    .buttonStyle(.plain).accessibilityLabel(p.isVideo ? "Video" : "Photo")
                }
            }
        }
        .toolbar { Button("Slideshow", systemImage: "play.rectangle") { nav.slideshow = .init(photos.map { PhotoReference(id: $0.id, isVideo: $0.isVideo, rotation: $0.rotation) }) }.disabled(photos.isEmpty) }
    }
}

struct StorageView: View {
    @Environment(AppModel.self) private var app
    @State private var cache = 0
    @State private var confirms = false
    @AppStorage("imageCacheMB") private var cacheLimit = 500

    var body: some View {
        @Bindable var downloads = app.downloads
        var usage = downloads.usage
        let _ = usage.cache = Int64(cache)
        let parts: [(String, Int64, Color)] = [("Videos", usage.video, .blue), ("Music", usage.audio, Theme.accent), ("Photos", usage.photo, .orange), ("Image Cache", usage.cache, .gray)]
        List {
            Section {
                let total = max(1, usage.downloads + usage.cache)
                GeometryReader { g in
                    HStack(spacing: 2) { ForEach(parts.filter { $0.1 > 0 }, id: \.0) { p in p.2.frame(width: max(3, (g.size.width - 8) * Double(p.1) / Double(total))) } }
                }
                .frame(height: 18).background(.quaternary).clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
                ForEach(parts, id: \.0) { p in LabeledContent { Text(Formatting.bytes(p.1)) } label: { Label { Text(p.0) } icon: { Circle().fill(p.2).frame(width: 11, height: 11) } } }
                if let free = DownloadManager.freeSpace(downloads.root) { LabeledContent("Free on This Device", value: Formatting.bytes(free)) }
            }
            #if !os(tvOS)
            Section("Downloads") {
                Picker("Maximum Size", selection: $downloads.limit) {
                    Text("No Limit").tag(Int64(0))
                    ForEach([5, 10, 25, 50, 100, 250], id: \.self) { Text("\($0) GB").tag(Int64($0) * 1_000_000_000) }
                }
                Toggle("Download over Wi-Fi Only", isOn: $downloads.wifiOnly)
                Button("Remove All Downloads", role: .destructive) { confirms = true }.disabled(downloads.items.isEmpty)
            }
            let largest = downloads.items.values.filter { $0.state == .finished }.sorted { ($0.received, $0.id) > ($1.received, $1.id) }.prefix(20)
            if !largest.isEmpty {
                Section("Largest Items") {
                    ForEach(largest) { item in
                        HStack {
                            VStack(alignment: .leading) { Text(item.title); if !item.subtitle.isEmpty { Text(item.subtitle).font(.caption).foregroundStyle(.secondary) } }.lineLimit(1)
                            Spacer()
                            Text(Formatting.bytes(item.received)).foregroundStyle(.secondary)
                            Button("Delete", systemImage: "trash") { Task { await downloads.remove([item.id]) } }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.red)
                        }
                    }
                }
            }
            #endif
            Section {
                #if !os(tvOS)
                Picker("Maximum Size", selection: $cacheLimit) { ForEach([200, 500, 1000, 2000], id: \.self) { Text("\($0) MB").tag($0) } }
                    .onChange(of: cacheLimit) { _, mb in Task { await app.images.setDiskLimit(mb << 20); await measure() } }
                #endif
                Button("Clear Cache") { Task { await app.images.clear(); await app.store.clearCache(); await measure() } }
            } header: { Text("Image Cache") } footer: {
                #if os(tvOS)
                Text("Apple TV doesn't keep downloads. The system can empty this cache at any time.")
                #else
                Text("Clearing the cache keeps your downloads. Pages open again once your server is reachable.")
                #endif
            }
        }
        .navigationTitle("Storage")
        .task { await measure() }
        .confirmationDialog("Remove all downloads?", isPresented: $confirms, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { Task { await app.downloads.removeAll() } }
        } message: { Text("Everything stays on your server.") }
    }
    private func measure() async { cache = await app.images.diskUsage() }
}
