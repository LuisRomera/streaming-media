import CoreModels
import Foundation
import Testing

struct TimelineTests {
    let buckets = [
        PhotoBucket(day: "2024-05-02", count: 3), PhotoBucket(day: "2024-05-01", count: 2),
        PhotoBucket(day: "2024-04-30", count: 1), PhotoBucket(day: "2023-12-31", count: 4),
        PhotoBucket(day: PhotoBucket.undated, count: 2),
    ]

    @Test(arguments: [
        (PhotoTimeline.Grouping.day, [3, 2, 1, 4, 2]), (.month, [5, 1, 4, 2]), (.year, [6, 4, 2]),
    ])
    func grouping(_ grouping: PhotoTimeline.Grouping, _ counts: [Int]) {
        let t = PhotoTimeline(buckets: buckets, grouping: grouping)
        #expect(t.sections.map(\.count) == counts)
        #expect(t.count == 12)
        // Sections cover everything without gaps.
        #expect(t.sections.reduce(0) { $1.start == $0 ? $0 + $1.count : -1 } == 12)
    }

    @Test func chunksCoverEverythingOnce() {
        let many = (1...28).map { PhotoBucket(day: String(format: "2024-02-%02d", 29 - $0), count: $0 == 5 ? 95 : 7) }
        let t = PhotoTimeline(buckets: many, grouping: .month, chunkSize: 40)
        #expect(t.chunks.allSatisfy { $0.limit <= 40 && $0.from <= $0.to })
        #expect(t.chunks.reduce(0) { $1.start == $0 ? $0 + $1.limit : -1 } == t.count)
        // A crowded day is paged.
        #expect(t.chunks.filter { $0.from == "2024-02-24" && $0.to == "2024-02-24" }.map(\.offset) == [0, 40, 80])
        for i in stride(from: 0, to: t.count, by: 13) {
            let c = t.chunks[t.chunk(at: i)!]
            #expect((c.start..<(c.start + c.limit)).contains(i))
        }
        #expect(t.chunk(at: t.count) == nil && t.chunk(at: -1) == nil)
    }

    @Test func yearMarks() {
        let marks = PhotoTimeline.years(buckets)
        #expect(marks.map(\.label) == ["2024", "2023", "—"] && marks.map(\.index) == [0, 6, 10])
        #expect(marks[1].fraction == 0.5)
    }

    @Test func removingPhotos() {
        // The first day loses one, the third disappears and the undated ones lose the last.
        let left = PhotoTimeline.removing([1, 5, 11], from: buckets)
        #expect(left.map(\.day) == ["2024-05-02", "2024-05-01", "2023-12-31", PhotoBucket.undated])
        #expect(left.map(\.count) == [2, 2, 4, 1])
        #expect(PhotoTimeline.removing([], from: buckets) == buckets && PhotoTimeline.removing(Array(0..<12), from: buckets).isEmpty)
    }

    @Test func emptyTimeline() {
        let t = PhotoTimeline(buckets: [], grouping: .day)
        #expect(t.count == 0 && t.sections.isEmpty && t.chunks.isEmpty && t.section(at: 0) == nil)
    }

    @Test func labels() throws {
        let now = try #require(ServerDate.capture("2024-05-02T10:00:00"))
        #expect(Formatting.section(day: "2024-05-02", grouping: .day, now: now) == "Today")
        #expect(Formatting.section(day: "2024-05-01", grouping: .day, now: now) == "Yesterday")
        #expect(Formatting.section(day: "2023-12-31", grouping: .year, now: now) == "2023")
        #expect(Formatting.section(day: PhotoBucket.undated, grouping: .day, now: now) == "No Date")
        #expect(Formatting.clock(3725) == "1:02:05" && Formatting.clock(65) == "1:05" && Formatting.clock(.nan) == "0:00")
    }
}
