import CoreModels
import Foundation
@testable import OfflineStore
import Testing

struct DownloadStateTests {
    @Test func normalLife() {
        var s = DownloadState.queued
        for (event, expected) in [(DownloadState.Event.start, DownloadState.downloading), (.pause, .paused), (.resume, .queued), (.start, .downloading),
                                  (.fail, .failed), (.retry, .queued), (.start, .downloading), (.finish, .finished)] {
            s = s.applying(event) ?? s
            #expect(s == expected)
        }
    }
    @Test func lateCallbacksAreIgnored() {
        #expect(DownloadState.finished.applying(.fail) == nil)
        #expect(DownloadState.finished.applying(.start) == nil)
        #expect(DownloadState.finished.applying(.pause) == nil)
        #expect(DownloadState.paused.applying(.fail) == nil)
        #expect(DownloadState.paused.applying(.start) == nil)
        // The last bytes may arrive while pausing.
        #expect(DownloadState.paused.applying(.finish) == .finished)
    }
}

struct SyncQueueTests {
    let server = UUID(), start = Date(timeIntervalSince1970: 1_700_000_000)
    func progress(_ position: Int64, at offset: Double = 0, base: PendingChange.Baseline? = .init(positionMs: 0, watched: false)) -> PendingChange {
        PendingChange(server: server, file: 5, action: .progress(positionMs: position, durationMs: 100_000), baseline: base, changedAt: start + offset)
    }

    @Test func mergeKeepsTheNewestAndTheFirstBaseline() {
        let first = progress(10_000, base: .init(positionMs: 3_000, watched: false))
        let second = progress(50_000, at: 60, base: .init(positionMs: 10_000, watched: false))
        let merged = SyncQueue.merge(first, second)
        #expect(merged.action == second.action && merged.baseline?.positionMs == 3_000)
        // Out of order: the older change doesn't win.
        #expect(SyncQueue.merge(second, first).action == second.action)
        #expect(SyncQueue.merge(nil, first) == first)
    }

    @Test func sendsWhenNothingChangedOnTheServer() {
        #expect(SyncQueue.decide(progress(50_000), server: .init(positionMs: 500, watched: false), updatedAt: nil) == .send)
        // Also backwards: rewatching from an earlier point.
        #expect(SyncQueue.decide(progress(5_000, base: .init(positionMs: 60_000, watched: false)), server: .init(positionMs: 60_000, watched: false), updatedAt: nil) == .send)
    }

    @Test func newestWinsWhenTheTimeIsKnown() {
        let server = PendingChange.Baseline(positionMs: 80_000, watched: false)
        #expect(SyncQueue.decide(progress(50_000), server: server, updatedAt: start - 60) == .send)
        #expect(SyncQueue.decide(progress(50_000), server: server, updatedAt: start + 60) == .discard)
    }

    @Test func neverLosesProgressWhenTheTimeIsUnknown() {
        #expect(SyncQueue.decide(progress(50_000), server: .init(positionMs: 80_000, watched: false), updatedAt: nil) == .discard)
        #expect(SyncQueue.decide(progress(90_000), server: .init(positionMs: 80_000, watched: false), updatedAt: nil) == .send)
        #expect(SyncQueue.decide(progress(50_000), server: .init(positionMs: 0, watched: true), updatedAt: nil) == .discard)
    }

    @Test func watchedChanges() {
        func change(_ watched: Bool) -> PendingChange {
            PendingChange(server: server, file: 5, action: .watched(watched, title: 1, episode: nil), baseline: .init(positionMs: 0, watched: !watched), changedAt: start)
        }
        #expect(SyncQueue.decide(change(true), server: .init(positionMs: 0, watched: false), updatedAt: nil) == .send)
        #expect(SyncQueue.decide(change(true), server: .init(positionMs: 0, watched: true), updatedAt: nil) == .discard)
        #expect(SyncQueue.isFinished(93_000, 100_000) && !SyncQueue.isFinished(92_000, 100_000) && !SyncQueue.isFinished(5, 0))
    }
}

struct LibraryStoreTests {
    let server = UUID()
    func item(_ file: MediaID, _ kind: DownloadKind = .audio) -> DownloadItem {
        DownloadItem(server: server, file: file, kind: kind, title: "T\(file)", subtitle: "", artwork: nil, expected: 100, ext: "mp3", payload: Data("{}".utf8))
    }

    @Test func downloadsSurviveReopening() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)/library.store")
        var one = item(1)
        do {
            let store = try LibraryStore.open(at: url)
            await store.save([one, item(2)])
            one.state = .downloading
            await store.save([one])
            await store.setResumeData(Data([1, 2]), for: one.id)
            await store.save(DownloadGroup(server: server, kind: .album, key: "9", title: "Album", subtitle: "", artwork: nil, files: [2, 1]))
            await store.deleteDownloads([item(2).id])
        }
        let store = try LibraryStore.open(at: url)
        let saved = await store.downloads()
        #expect(saved.count == 1 && saved.first?.state == .downloading && saved.first?.path == "\(server.uuidString)/1/media.mp3")
        #expect(await store.takeResumeData(for: one.id) == Data([1, 2]))
        #expect(await store.takeResumeData(for: one.id) == nil)
        #expect(await store.groups().first?.files == [2, 1])
    }

    @Test func damagedStoresAreReplaced() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)/library.store")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 5000).write(to: url)
        let store = try LibraryStore.open(at: url)
        await store.cache(Data("[]".utf8), "k")
        #expect(await store.cached([String].self, "k") == [])
    }

    @Test func pendingChangesAreMergedPerFile() async throws {
        let store = try LibraryStore.open(inMemory: true)
        let old = PendingChange(server: server, file: 1, action: .progress(positionMs: 10, durationMs: 100), baseline: .init(positionMs: 1, watched: false), changedAt: .now - 100)
        let new = PendingChange(server: server, file: 1, action: .progress(positionMs: 50, durationMs: 100), baseline: nil)
        await store.enqueue(old)
        await store.enqueue(new)
        let pending = await store.pending(server: server)
        #expect(pending.count == 1 && pending.first?.action == new.action && pending.first?.baseline?.positionMs == 1)
        // Sending the old one doesn't remove a change made meanwhile.
        await store.resolve(old)
        #expect(await store.pending().count == 1)
        await store.resolve(pending[0])
        #expect(await store.pending().isEmpty)
    }

    @Test func playHistory() async throws {
        let store = try LibraryStore.open(inMemory: true)
        for id: MediaID in [1, 2, 1, 3] { await store.recordPlay(Track(id: id, title: "\(id)", artist: "A", album: "B", durationMs: 1, ext: "mp3"), server: server) }
        #expect(await store.recentlyPlayed(server: server).map(\.id) == [3, 1, 2])
        #expect(await store.mostPlayed(server: server).first?.id == 1)
        #expect(await store.recentlyPlayed(server: UUID()).isEmpty)
    }

    @Test func responsesAreCachedAndTrimmed() async throws {
        let store = try LibraryStore.open(inMemory: true)
        for i in 0..<5 { await store.cache(Data("[\"\(i)\"]".utf8), "k\(i)") }
        await store.cache(Data("[\"new\"]".utf8), "k0")
        #expect(await store.cached([String].self, "k0") == ["new"])
        await store.trimCache(keep: 2)
        #expect(await store.cached([String].self, "k0") == ["new"])
        #expect(await store.cached([String].self, "k1") == nil)
    }
}

struct HLSArchiveTests {
    @Test func readsServerPlaylists() {
        let r = HLSArchive.Remote("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4.170833,\nseg00000.m4s\n#EXTINF:2.0,\nseg00001.m4s\n")
        #expect(r.map == "init.mp4" && r.segments == [.init(name: "seg00000.m4s", duration: 4.170833), .init(name: "seg00001.m4s", duration: 2)] && !r.ended)
        #expect(HLSArchive.Remote("#EXTM3U\n#EXT-X-ENDLIST").ended)
    }
    @Test func writesACompletePlaylist() {
        var a = HLSArchive()
        a.parts = [.init(segments: [.init(name: "p0-seg00000.ts", duration: 4), .init(name: "p0-seg00001.ts", duration: 4.2)]), .init(),
                   .init(map: "p2-init.mp4", segments: [.init(name: "p2-seg00000.m4s", duration: 3)])]
        #expect(abs(a.duration - 11.2) < 0.001)
        let text = a.playlist
        #expect(text.contains("#EXT-X-TARGETDURATION:5\n") && text.hasSuffix("#EXT-X-ENDLIST\n") && text.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
        #expect(text.components(separatedBy: "#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"p2-init.mp4\"").count == 2)
        #expect(HLSArchive.Remote(text).segments.count == 3)
    }
}
