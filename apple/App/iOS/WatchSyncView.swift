import CoreModels
import DesignSystem
import OfflineStore
import SwiftUI

struct SendToWatchButton: View {
    let action: () -> Void
    @Environment(AppModel.self) private var app
    var body: some View { if app.watch.isPaired { Button("Send to Apple Watch", systemImage: "applewatch.radiowaves.left.and.right", action: action) } }
}

struct WatchSyncView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var watch = app.watch
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: watch.isAvailable ? "applewatch" : "applewatch.slash").font(.largeTitle).foregroundStyle(watch.isReachable ? Theme.accent : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(!watch.isPaired ? "No Apple Watch Paired" : !watch.isInstalled ? "App Not Installed on Watch" : watch.isReachable ? "Connected" : "Not Reachable Now").font(.headline)
                        Text(!watch.isPaired ? "Pair one in the Watch app of this iPhone." : !watch.isInstalled ? "Install it from the Watch app of this iPhone." : watch.isReachable ? "Transfers run right away." : "Transfers continue when your watch is near.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let r = watch.report {
                    LabeledContent("Used on Watch", value: Formatting.bytes(r.used))
                    LabeledContent("Free on Watch", value: Formatting.bytes(r.free))
                }
            }
            if !watch.queue.isEmpty {
                Section {
                    ForEach(watch.queue) { item in
                        HStack(spacing: 12) {
                            icon(item)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.entry.title).lineLimit(1)
                                switch item.state {
                                case .transferring: ProgressView(value: min(1, max(0, watch.progress[item.id] ?? 0))).tint(Theme.accent)
                                case .failed: Text(item.failure ?? "Failed").font(.caption).foregroundStyle(.orange).lineLimit(2)
                                default: Text("Preparing").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if item.state == .failed { Button("Retry", systemImage: "arrow.clockwise") { watch.retry(item) }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                            Text(Formatting.bytes(item.bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .swipeActions { Button("Remove", role: .destructive) { watch.remove([item.id]) } }
                    }
                } header: { Text("Queue") } footer: { Text("About \(Formatting.bytes(watch.pendingBytes)) to send. Large and lossless songs are converted to AAC first.") }
            }
            if !watch.collections.isEmpty {
                Section("Playlists & Albums") {
                    ForEach(watch.collections) { c in
                        LabeledContent { Text("\(c.tracks.count { watch.items["audio-\($0)"]?.state == .synced }) of \(c.tracks.count)") } label: { Label(c.name, systemImage: "music.note.list") }
                            .swipeActions { Button("Remove", role: .destructive) { watch.remove(c) } }
                    }
                }
            }
            if !watch.synced.isEmpty {
                Section("On Apple Watch") {
                    ForEach(watch.synced) { item in
                        HStack(spacing: 12) {
                            icon(item)
                            VStack(alignment: .leading) { Text(item.entry.title).lineLimit(1); if !item.entry.subtitle.isEmpty { Text(item.entry.subtitle).font(.caption).foregroundStyle(.secondary) } }
                            Spacer()
                            Text(Formatting.bytes(item.bytes)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { at in let list = watch.synced; watch.remove(at.map { list[$0].id }) }
                }
            }
            if watch.items.isEmpty { ContentUnavailableView("Nothing Synced", systemImage: "applewatch", description: Text("Only needed to have something without a connection: use “Send to Apple Watch” in the menu of songs, albums, playlists and photos.")).plainRow() }
            Section {
                Toggle("Use the Server from the Watch", isOn: $watch.allowsDirect)
            } footer: { Text("Shows all your music, videos and photos on the watch, without sending them. It receives the address and your session, which it keeps in its Keychain.") }
        }
        .navigationTitle("Watch Sync")
    }
    private func icon(_ item: WatchItem) -> some View {
        Artwork(item.entry.kind == .photo ? Art.thumb(item.entry.file) : Art.artwork(item.entry.track?.cover), side: 40, symbol: item.entry.kind == .photo ? "photo" : "music.note")
            .frame(width: 40, height: 40).artworkShape(Theme.Radius.small)
    }
}
