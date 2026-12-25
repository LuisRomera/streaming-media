import APIClient
import AVFoundation
import Foundation

public enum Lyrics: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        public var id: Int
        public var time: Double
        public var text: String
    }
    case synced([Line])
    case plain(String)

    /// Reads LRC ("[01:23.45]words") and falls back to plain text. Nil when there is nothing to show.
    public init?(text raw: String) {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var timed: [(Double, String)] = [], offset = 0.0, plain: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(line.trimmingCharacters(in: .whitespaces))
            var times: [Double] = [], isTag = false
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let t = Self.time(tag) { times.append(t) } else if let colon = tag.firstIndex(of: ":"), Self.tags.contains(tag[..<colon].lowercased()) {
                    // "[ar:Name]" and similar. A positive offset shows the words earlier.
                    isTag = true
                    if tag.lowercased().hasPrefix("offset:") { offset = (Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000 }
                } else { break }
                rest = rest[rest.index(after: close)...]
            }
            // Word timings of enhanced LRC ("<00:12.00>") aren't used.
            let words = rest.replacing(/<\d+:\d+(?:[.:]\d+)?>/, with: "").trimmingCharacters(in: .whitespaces)
            if times.isEmpty { if !isTag { plain.append(words) } } else { timed += times.map { ($0, words) } }
        }
        if !timed.isEmpty {
            let lines = timed.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.enumerated()
                .map { Line(id: $0, time: max(0, $1.element.0 - offset), text: $1.element.1) }
            self = .synced(lines)
            return
        }
        let joined = plain.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        self = .plain(joined)
    }

    private static let tags: Set<String> = ["ti", "ar", "al", "au", "by", "re", "ve", "la", "length", "offset", "tool", "id", "#"]

    private static func time(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let minutes = Int(parts[0]) else { return nil }
        // Hundredths may follow a colon instead of a dot.
        let seconds = parts.count == 3 ? "\(parts[1]).\(parts[2])" : String(parts[1])
        guard let s = Double(seconds.replacingOccurrences(of: ",", with: ".")), s >= 0 else { return nil }
        return Double(minutes) * 60 + s
    }

    /// Line being sung at `time`, or nil before the first one.
    public static func index(in lines: [Line], at time: Double) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }
}

/// The server has no lyrics, so they are read from the tags of the file itself.
public enum LyricsLoader {
    public static func load(_ source: MediaSource, ext: String?) async -> Lyrics? {
        // AVFoundation doesn't read the comments of FLAC files.
        if ext?.lowercased() == "flac", let text = await flac(source) { return Lyrics(text: text) }
        let asset = source.asset
        if let text = try? await asset.load(.lyrics), let lyrics = Lyrics(text: text) { return lyrics }
        for format in (try? await asset.load(.availableMetadataFormats)) ?? [] {
            for item in (try? await asset.loadMetadata(for: format)) ?? [] {
                let name = [item.identifier?.rawValue, item.key as? String, try? await item.load(.extraAttributes)?[.info] as? String]
                    .compactMap(\.self).joined(separator: " ").lowercased()
                guard name.contains("lyric") || name.contains("uslt") else { continue }
                if let text = try? await item.load(.stringValue), let lyrics = Lyrics(text: text) { return lyrics }
            }
        }
        return nil
    }

    private static func flac(_ source: MediaSource) async -> String? {
        // Tags come before the audio, after an embedded cover at worst.
        let limit = 4 << 20
        if source.isLocal {
            guard let handle = try? FileHandle(forReadingFrom: source.url) else { return nil }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: limit)).flatMap { FLACComments.lyrics(in: $0) }
        }
        for size in [64 << 10, limit] {
            var request = URLRequest(url: source.url)
            HTTPCookie.requestHeaderFields(with: source.cookies).forEach { request.setValue($1, forHTTPHeaderField: $0) }
            request.setValue("bytes=0-\(size - 1)", forHTTPHeaderField: "Range")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 206 else { return nil }
            switch FLACComments.parse(data) {
            case .found(let comments): return FLACComments.lyrics(comments)
            case .none: return nil
            case .truncated: continue
            }
        }
        return nil
    }
}

/// Reader of the "NAME=value" comments of a FLAC file.
public enum FLACComments {
    public enum Result: Equatable { case found([String: String]), none, truncated }

    public static func parse(_ data: Data) -> Result {
        let bytes = [UInt8](data)
        guard bytes.starts(with: Array("fLaC".utf8)) else { return .none }
        var at = 4
        while at + 4 <= bytes.count {
            let isLast = bytes[at] & 0x80 != 0, type = bytes[at] & 0x7F
            let length = Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            at += 4
            if type == 4 {
                guard at + length <= bytes.count else { return .truncated }
                return .found(comments(Array(bytes[at..<(at + length)])))
            }
            if isLast { return .none }
            at += length
        }
        return .truncated
    }

    private static func comments(_ b: [UInt8]) -> [String: String] {
        var at = 0
        func number() -> Int? {
            guard at + 4 <= b.count else { return nil }
            defer { at += 4 }
            return Int(b[at]) | Int(b[at + 1]) << 8 | Int(b[at + 2]) << 16 | Int(b[at + 3]) << 24
        }
        func text() -> String? {
            guard let n = number(), n >= 0, at + n <= b.count else { return nil }
            defer { at += n }
            return String(decoding: b[at..<(at + n)], as: UTF8.self)
        }
        guard text() != nil, let count = number() else { return [:] }
        var out: [String: String] = [:]
        for _ in 0..<min(count, 10_000) {
            guard let line = text() else { break }
            if let eq = line.firstIndex(of: "=") { out[line[..<eq].uppercased()] = String(line[line.index(after: eq)...]) }
        }
        return out
    }

    static func lyrics(_ c: [String: String]) -> String? { c["SYNCEDLYRICS"] ?? c["LYRICS"] ?? c["UNSYNCEDLYRICS"] ?? c["UNSYNCED LYRICS"] }
    static func lyrics(in data: Data) -> String? { if case .found(let c) = parse(data) { lyrics(c) } else { nil } }
}
