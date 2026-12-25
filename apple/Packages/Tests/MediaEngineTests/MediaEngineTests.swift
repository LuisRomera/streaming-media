import AVFoundation
import CoreModels
import Foundation
@testable import MediaEngine
import Testing

func track(_ id: MediaID, ext: String = "mp3") -> Track { Track(id: id, title: "\(id)", artist: "A", album: "B", durationMs: 200_000, ext: ext) }

struct PlayQueueTests {
    func queue(_ n: Int = 5, at i: Int = 0) -> PlayQueue {
        var q = PlayQueue()
        q.replace(with: (0..<n).map { track(MediaID($0)) }, startAt: i)
        return q
    }
    func ids(_ q: PlayQueue) -> [MediaID] { q.items.map(\.track.id) }

    @Test func advancesAndRepeats() {
        var q = queue(2)
        #expect(q.following?.track.id == 1)
        var moved = q.advance()
        #expect(moved && q.current?.track.id == 1 && q.following == nil)
        moved = q.advance()
        #expect(!moved)
        q.repeatMode = .all
        #expect(q.following?.track.id == 0)
        moved = q.advance()
        #expect(moved && q.current?.track.id == 0)
        q.repeatMode = .one
        #expect(q.following?.track.id == 0)
        moved = q.advance()
        #expect(moved && q.current?.track.id == 0)
        // The button moves on even when repeating one song.
        moved = q.advance(manually: true)
        #expect(moved && q.current?.track.id == 1)
        #expect(q.history.map(\.track.id) == [0])
    }
    @Test func editsUpNext() {
        var q = queue(5, at: 1)
        q.playNext([track(10), track(11)])
        #expect(ids(q) == [0, 1, 10, 11, 2, 3, 4])
        // As a list reports dragging the first row below the third.
        q.moveUpNext(from: [0], to: 3)
        #expect(ids(q) == [0, 1, 11, 2, 10, 3, 4])
        q.moveUpNext(from: [4], to: 0)
        #expect(ids(q) == [0, 1, 4, 11, 2, 10, 3])
        q.remove([q.items[2].id, q.items[1].id, q.items[0].id])
        // The current song stays.
        #expect(ids(q) == [1, 11, 2, 10, 3] && q.current?.track.id == 1)
        q.append([track(9)])
        #expect(ids(q).last == 9)
        q.clearUpNext()
        #expect(ids(q) == [1] && q.upNext.isEmpty)
    }
    @Test func shuffleKeepsTheSongAndCanBeUndone() {
        var q = queue(30, at: 7)
        q.setShuffled(true)
        #expect(q.current?.track.id == 7 && q.index == 0 && Set(ids(q)).count == 30 && ids(q) != Array(0..<30))
        q.append([track(99)])
        q.setShuffled(false)
        #expect(ids(q) == Array(0..<30) + [99] && q.current?.track.id == 7 && q.index == 7)
    }
    @Test func emptyQueue() {
        var q = PlayQueue()
        let moved = q.advance() || q.goBack()
        #expect(q.current == nil && !moved && q.following == nil)
        q.append([track(1)])
        #expect(q.current?.track.id == 1)
    }
}

struct LyricsTests {
    @Test func readsTimedLyrics() throws {
        let lyrics = Lyrics(text: "[ar:Someone]\r\n[offset:500]\r\n[00:12.50]Second\r\n[00:01.00][00:20.00]Chorus\n[01:02:25]<01:02.30>Last <01:03.00>word\n")
        guard case .synced(let lines)? = lyrics else {
            Issue.record("not synced")
            return
        }
        #expect(lines.map(\.text) == ["Chorus", "Second", "Chorus", "Last word"])
        #expect(lines.map(\.time) == [0.5, 12, 19.5, 61.75])
        #expect(Lyrics.index(in: lines, at: 0) == nil && Lyrics.index(in: lines, at: 12) == 1 && Lyrics.index(in: lines, at: 500) == 3)
    }
    @Test func readsPlainLyrics() {
        #expect(Lyrics(text: "One\nTwo\n\nThree [live]") == .plain("One\nTwo\n\nThree [live]"))
        #expect(Lyrics(text: "[Verse 1]\nHello") == .plain("[Verse 1]\nHello"))
        #expect(Lyrics(text: " \n ") == nil && Lyrics(text: "[ti:Only tags]") == nil)
    }
    @Test func readsFLACComments() {
        func block(_ type: UInt8, _ body: [UInt8]) -> [UInt8] { [type, UInt8(body.count >> 16), UInt8(body.count >> 8 & 255), UInt8(body.count & 255)] + body }
        func text(_ s: String) -> [UInt8] { let n = s.utf8.count; return [UInt8(n & 255), UInt8(n >> 8), 0, 0] + Array(s.utf8) }
        let comments = text("encoder") + [2, 0, 0, 0] + text("TITLE=x") + text("lyrics=[00:01.00]Hi")
        let file = Data(Array("fLaC".utf8) + block(0, Array(repeating: 0, count: 34)) + block(0x84, comments))
        #expect(FLACComments.lyrics(in: file) == "[00:01.00]Hi")
        #expect(FLACComments.parse(file.prefix(60)) == .truncated)
        #expect(FLACComments.parse(Data("ID3".utf8)) == .none)
    }
}

struct SubtitleTests {
    @Test func findsCues() {
        let t = SubtitleTrack("WEBVTT\n\n1\n00:00:01.000 --> 00:00:04.000 align:start\n<i>Hello</i> &amp; bye\n\n00:03.000 --> 00:05.500\nOverlap\ntwo lines\n\n01:00:00.000 --> 01:00:01.000\nLate\n")
        #expect(t.cues.count == 3)
        #expect(t.text(at: 0.5) == nil && t.text(at: 1) == "Hello & bye")
        #expect(t.text(at: 3.5) == "Hello & bye\nOverlap\ntwo lines" && t.text(at: 5) == "Overlap\ntwo lines")
        #expect(t.text(at: 100) == nil && t.text(at: 3600.5) == "Late")
        #expect(SubtitleTrack("").text(at: 1) == nil)
    }
}

struct WatchTransferTests {
    let minutes4: Int64 = 240_000
    @Test func convertsLosslessAndLargeSongs() {
        #expect(WatchTransferPlan.make(ext: "flac", bytes: 25_000_000, durationMs: minutes4) == .convert(kbps: 160))
        #expect(WatchTransferPlan.make(ext: "WAV", bytes: 40_000_000, durationMs: minutes4) == .convert(kbps: 160))
        // 320 kbps
        #expect(WatchTransferPlan.make(ext: "mp3", bytes: 9_600_000, durationMs: minutes4) == .convert(kbps: 160))
        // Apple Lossless hides in .m4a files.
        #expect(WatchTransferPlan.make(ext: "m4a", bytes: 26_000_000, durationMs: minutes4) == .convert(kbps: 160))
        #expect(WatchTransferPlan.make(ext: "ogg", bytes: 3_000_000, durationMs: minutes4) == .convert(kbps: 160))
        #expect(WatchTransferPlan.make(ext: "mp3", bytes: 100_000_000, durationMs: 60 * 60_000) == .convert(kbps: 128))
        #expect(WatchTransferPlan.make(ext: nil, bytes: 0, durationMs: 0) == .convert(kbps: 160))
    }
    @Test func keepsSmallSongs() {
        // 128 and 192 kbps
        #expect(WatchTransferPlan.make(ext: "mp3", bytes: 3_840_000, durationMs: minutes4) == .original(ext: "mp3"))
        #expect(WatchTransferPlan.make(ext: "m4a", bytes: 5_760_000, durationMs: minutes4) == .original(ext: "m4a"))
        #expect(WatchTransferPlan.convert(kbps: 160).estimatedBytes(original: 0, durationMs: minutes4) == 4_800_000)
    }

    @Test func convertsARealFile() async throws {
        let folder = FileManager.default.temporaryDirectory
        let source = folder.appending(path: "\(UUID().uuidString).wav"), target = folder.appending(path: "\(UUID().uuidString).m4a")
        defer { for f in [source, target] { try? FileManager.default.removeItem(at: f) } }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 10)!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = sinf(Float(i) * 0.05) * 0.5 + Float.random(in: -0.1...0.1) }
            try AVAudioFile(forWriting: source, settings: format.settings).write(from: buffer)
        }
        try await AudioConverter.convertToAAC(source, to: target, kbps: 128)
        let asset = AVURLAsset(url: target)
        #expect(abs(try await asset.load(.duration).seconds - 10) < 0.2)
        let rate = try await asset.loadTracks(withMediaType: .audio)[0].load(.estimatedDataRate)
        #expect((80_000...175_000).contains(rate), "\(rate)")
        await #expect(throws: (any Error).self) { try await AudioConverter.convertToAAC(folder.appending(path: "missing.wav"), to: target, kbps: 128) }
    }
}

struct LoopbackServerTests {
    @Test func servesOnlyItsFolder() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "loop-\(UUID().uuidString)")
        let root = base.appending(path: "root/a b")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("0123456789".utf8).write(to: root.appending(path: "x.ts"))
        try Data("secret".utf8).write(to: base.appending(path: "outside.txt"))
        let server = LoopbackServer(root: base.appending(path: "root"))
        let url = try await server.url(for: "a b/x.ts")
        #expect(url.host() == "127.0.0.1")
        let (data, response) = try await URLSession.shared.data(from: url)
        #expect(String(decoding: data, as: UTF8.self) == "0123456789" && (response as? HTTPURLResponse)?.mimeType == "video/mp2t")
        var range = URLRequest(url: url)
        range.setValue("bytes=2-4", forHTTPHeaderField: "Range")
        let (part, r) = try await URLSession.shared.data(for: range)
        #expect(String(decoding: part, as: UTF8.self) == "234" && (r as? HTTPURLResponse)?.statusCode == 206)

        let port = try #require(url.port)
        for path in ["/x.ts", "/a%20b/x.ts"] {
            let (_, r) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            #expect((r as? HTTPURLResponse)?.statusCode == 404)
        }
        let escape = LoopbackServer.response(to: "GET /s/../../outside.txt HTTP/1.1", root: base.appending(path: "root").standardizedFileURL, secret: "s")
        #expect(String(decoding: escape.0, as: UTF8.self).contains("404"))
        await server.stop()
    }
}

@MainActor struct SlideshowTests {
    @Test func ordersAndLoops() {
        var settings = SlideshowSettings()
        settings.loop = false
        let photos = [PhotoReference(id: 3, isVideo: false), PhotoReference(id: 9, isVideo: true), PhotoReference(id: 2, isVideo: false), PhotoReference(id: 1, isVideo: false)]
        let show = SlideshowController(photos, settings: settings)
        // Oldest first and without videos.
        #expect(show.slides.map(\.id) == [1, 2, 3] && show.upcoming.map(\.id) == [2, 3])
        show.play()
        show.next()
        show.next()
        #expect(show.current?.id == 3 && show.isPlaying)
        show.next()
        #expect(show.isFinished && !show.isPlaying && show.current?.id == 3)
        show.settings.loop = true
        show.next()
        #expect(show.current?.id == 1)
        show.previous()
        #expect(show.current?.id == 3)
        #expect(SlideshowController(photos, settings: settings, startAt: 2).current?.id == 2)
        show.pause()
    }
}
