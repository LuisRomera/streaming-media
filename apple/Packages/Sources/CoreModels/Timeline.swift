import Foundation

/// Layout maths of the photo timeline. Everything follows from the number of photos per day,
/// so any date can be reached without loading what lies in between.
public struct PhotoTimeline: Sendable, Equatable {
    public enum Grouping: String, Sendable, CaseIterable, Codable {
        case day, month, year
        var prefix: Int { switch self { case .day: 10; case .month: 7; case .year: 4 } }
    }

    /// A header plus the photos under it.
    public struct Section: Sendable, Equatable, Identifiable {
        /// Newest day of the section.
        public var day: String
        /// Position of the first photo in the whole timeline.
        public var start: Int
        public var count: Int
        public var id: String { day }
        public var range: Range<Int> { start..<(start + count) }
    }

    /// One request to `/photos/items`.
    public struct Chunk: Sendable, Equatable, Hashable {
        public var from: String
        public var to: String
        public var offset: Int
        public var limit: Int
        public var start: Int
    }

    public let count: Int
    public let sections: [Section]
    public let chunks: [Chunk]

    public init(buckets: [PhotoBucket], grouping: Grouping, chunkSize: Int = 200) {
        var sections: [Section] = [], chunks: [Chunk] = [], open: Chunk?, index = 0
        for bucket in buckets where bucket.count > 0 {
            if let last = sections.last, last.day.prefix(grouping.prefix) == bucket.day.prefix(grouping.prefix) {
                sections[sections.count - 1].count += bucket.count
            } else {
                sections.append(Section(day: bucket.day, start: index, count: bucket.count))
            }
            if let current = open, current.limit + bucket.count > chunkSize {
                chunks.append(current)
                open = nil
            }
            if bucket.count > chunkSize {
                // Crowded days are paged.
                for offset in stride(from: 0, to: bucket.count, by: chunkSize) {
                    chunks.append(Chunk(from: bucket.day, to: bucket.day, offset: offset,
                                        limit: min(chunkSize, bucket.count - offset), start: index + offset))
                }
            } else if var current = open {
                current.from = bucket.day
                current.limit += bucket.count
                open = current
            } else {
                open = Chunk(from: bucket.day, to: bucket.day, offset: 0, limit: bucket.count, start: index)
            }
            index += bucket.count
        }
        if let open { chunks.append(open) }
        count = index
        self.sections = sections
        self.chunks = chunks
    }

    /// The days that are left without the photos at `positions`, in ascending order.
    public static func removing(_ positions: [Int], from buckets: [PhotoBucket]) -> [PhotoBucket] {
        var left: [PhotoBucket] = [], start = 0, next = positions[...]
        for var bucket in buckets {
            start += bucket.count
            let gone = next.prefix { $0 < start }.count
            next = next.dropFirst(gone)
            bucket.count -= gone
            if bucket.count > 0 { left.append(bucket) }
        }
        return left
    }

    /// Chunk that contains the photo at `index`.
    public func chunk(at index: Int) -> Int? { Self.find(chunks.count, index, count) { chunks[$0].start } }
    public func section(at index: Int) -> Int? { Self.find(sections.count, index, count) { sections[$0].start } }

    private static func find(_ n: Int, _ index: Int, _ total: Int, start: (Int) -> Int) -> Int? {
        guard index >= 0, index < total else { return nil }
        var low = 0, high = n - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if start(mid) <= index { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Marks for the date scrubber: each year (or month) with its relative position.
    public struct Mark: Sendable, Equatable, Identifiable {
        public var label: String
        public var day: String
        public var index: Int
        public var fraction: Double
        public var id: String { day }
    }
    public static func years(_ buckets: [PhotoBucket]) -> [Mark] {
        let total = max(1, buckets.reduce(0) { $0 + $1.count })
        var marks: [Mark] = [], index = 0
        for b in buckets {
            let year = b.day == PhotoBucket.undated ? "—" : String(b.day.prefix(4))
            if marks.last?.label != year {
                marks.append(Mark(label: year, day: b.day, index: index, fraction: Double(index) / Double(total)))
            }
            index += b.count
        }
        return marks
    }
}
