import CoreModels
import Foundation
import Testing
import WidgetData

struct WidgetDataTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func player(playing: Bool = true, elapsed: Double = 30) -> WidgetPlayer {
        let track = Track(id: 1, title: "Lanterns", artist: "Marlowe Finch", album: "Harbor Songs", durationMs: 90_000, ext: "flac")
        return WidgetPlayer(server: UUID(), queue: [.init(id: UUID(), track: track)], index: 0, isPlaying: playing, elapsed: elapsed, date: now)
    }

    @Test func positionFollowsTheClock() {
        let p = player()
        #expect(p.elapsed(at: now) == 30 && p.elapsed(at: now + 15) == 45 && p.elapsed(at: now + 600) == 90)
        #expect(p.fraction(at: now + 15) == 0.5)
        #expect(p.end == now + 60 && p.start == now - 30)
        #expect(player(playing: false).elapsed(at: now + 15) == 30)
        let stopped = p.stopped(at: now + 600)
        #expect(!stopped.isPlaying && stopped.elapsed(at: now + 900) == 90)
    }

    @Test func isDrawnUntilTheSongEnds() {
        let moments = player().moments(from: now)
        #expect(moments.first == now && moments.count == 6 && moments.allSatisfy { $0 < now + 60 })
        #expect(player(playing: false).moments(from: now) == [now])
        #expect(player().moments(from: now + 600) == [now + 600])
        // An hour isn't hundreds of drawings.
        var long = player()
        long.queue[0].track.durationMs = 3_600_000
        #expect(long.moments(from: now).count <= 13)
    }

    @Test func radioHasNoEnd() {
        var p = player(elapsed: 5)
        p.queue[0].track = Radio(id: 3, name: "RockFM", url: "https://example.com/a.mp3", genre: "Rock").track
        #expect(p.isLive && p.elapsed(at: now + 7200) == 7205 && p.fraction(at: now + 60) == 0 && p.end > now + 86_400)
        #expect(p.moments(from: now).count == 12 && p.stopped(at: now + 10).elapsed == 15)
        #expect(p.detail == "Rock")
        p.note = "Europe - Carrie"
        #expect(p.detail == "Europe - Carrie")
        // Kept by a version without radio.
        #expect(throws: Never.self) { try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(player().queue[0].track)) }
    }

    @Test func isOnlyDrawnAgainWhenItChanges() {
        let shown = player()
        var later = shown
        later.date = now + 20
        later.elapsed = 50.4
        #expect(later.looksLike(shown, at: now + 20))
        later.elapsed = 10
        #expect(!later.looksLike(shown, at: now + 20))
        var paused = shown
        paused.isPlaying = false
        #expect(!paused.looksLike(shown, at: now))
    }

    @Test func memoriesChangeWithTheDay() throws {
        let zone = try #require(TimeZone(identifier: "UTC")), today = Memory.day(now, in: zone), tomorrow = Memory.day(now + 86_400, in: zone)
        let photos = WidgetPhotos(memories: [.init(day: today, year: 2020, count: 3, image: "a"), .init(day: today, year: 2021, count: 1, image: "b")], latest: ["c"])
        let slides = photos.slides(from: now, zone: zone)
        #expect(slides.count == 16 && slides[0].memory != nil && slides[0].image != slides[1].image)
        #expect(slides.filter { Memory.day($0.date, in: zone) == tomorrow }.allSatisfy { $0.image == "c" && $0.memory == nil })
        #expect(WidgetPhotos().slides(from: now).isEmpty)
    }

    @Test func rotatingSlidesCyclePhotos() {
        let photos = WidgetPhotos(memories: [.init(day: "2026-12-25", year: 2020, count: 1, image: "m1")], latest: ["p1", "p2"])
        let slides = photos.rotatingSlides(from: now, minutes: 15, count: 6)
        #expect(slides.count == 6 && slides[0].image != slides[1].image)
        #expect(Set(slides.map(\.image)) == Set(["p1", "p2", "m1"]))
        #expect(WidgetPhotos().rotatingSlides(from: now).isEmpty)
    }

    @Test(arguments: [WidgetLink.player, .retroPlayer, .video(7), .title(12), .memories("2026-12-25"), .photos])
    func linksComeBack(_ link: WidgetLink) { #expect(WidgetLink(link.url) == link) }

    @Test func ignoresOtherLinks() {
        for url in ["https://example.com/video/1", "streamingmedia-widget:///video/x", "streamingmedia-widget:///", "streamingmedia-widget:///files/1"] {
            #expect(WidgetLink(URL(string: url)!) == nil)
        }
    }

    @Test func storeKeepsPartsAndImages() throws {
        let store = WidgetStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { store.clear() }
        #expect(store.load(.player, as: WidgetPlayer.self) == nil)
        let p = player()
        try store.save(p, .player)
        #expect(store.load(.player) == p)
        let name = WidgetStore.name("thumb/7/lg/r90-1x")
        #expect(name == "thumb-7-lg-r90-1x.jpg")
        try store.save(image: Data([1]), as: name)
        try store.save(image: Data([1]), as: "old.jpg")
        store.prune(keeping: [name])
        #expect(store.hasImage(name) && !store.hasImage("old.jpg"))
    }
}
