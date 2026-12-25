import APIClient
import CoreModels
import Foundation

/// A converted video kept as HLS segments.
///
/// The server converts on demand into a short-lived session that it throws away, so there is no
/// permanent playlist for `AVAssetDownloadURLSession` to download. Instead, segments are saved as
/// they are produced and a complete playlist is written next to them.
public struct HLSArchive: Codable, Sendable, Equatable {
    public struct Segment: Codable, Sendable, Equatable {
        public var name: String
        public var duration: Double
        public init(name: String, duration: Double) {
            self.name = name
            self.duration = duration
        }
    }
    /// Each interruption starts another part, whose clock begins at zero again.
    public struct Part: Codable, Sendable, Equatable {
        public var map: String?
        public var segments: [Segment]
        public init(map: String? = nil, segments: [Segment] = []) {
            self.map = map
            self.segments = segments
        }
    }
    public var parts: [Part] = []
    public var isComplete = false
    public init() {}

    public var duration: Double { parts.reduce(0) { $0 + $1.segments.reduce(0) { $0 + $1.duration } } }

    /// Playlist of everything saved, playable without the server.
    public var playlist: String {
        let longest = parts.flatMap(\.segments).map(\.duration).max() ?? 1
        var out = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(longest.rounded(.up)))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        for (i, part) in parts.enumerated() where !part.segments.isEmpty {
            if i > 0 { out += "#EXT-X-DISCONTINUITY\n" }
            if let map = part.map { out += "#EXT-X-MAP:URI=\"\(map)\"\n" }
            for s in part.segments { out += "#EXTINF:\(String(format: "%.6f", s.duration)),\n\(s.name)\n" }
        }
        return out + "#EXT-X-ENDLIST\n"
    }

    /// Contents of a playlist made by the server.
    public struct Remote: Sendable, Equatable {
        public var map: String?
        public var segments: [Segment] = []
        public var ended = false
        public init(_ text: String) {
            var duration: Double?
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("#EXTINF:") {
                    duration = Double(line.dropFirst(8).prefix { $0 != "," })
                } else if line.hasPrefix("#EXT-X-MAP:"), let r = line.range(of: "URI=\"") {
                    map = String(line[r.upperBound...].prefix { $0 != "\"" })
                } else if line.hasPrefix("#EXT-X-ENDLIST") {
                    ended = true
                } else if !line.hasPrefix("#"), let d = duration {
                    segments.append(Segment(name: String(line), duration: d))
                    duration = nil
                }
            }
        }
    }

    static let stateFile = "archive.json", playlistFile = "index.m3u8"

    /// Saves the whole video into `folder`, continuing where a previous attempt stopped.
    static func save(file: MediaID, duration: Double, client: APIClient, folder: URL, player: String,
                     progress: @Sendable (_ fraction: Double, _ bytes: Int64) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stateURL = folder.appending(path: stateFile)
        var archive = (try? JSONDecoder().decode(HLSArchive.self, from: Data(contentsOf: stateURL))) ?? HLSArchive()
        var bytes = folderSize(folder)
        var fruitless = 0

        func store() throws {
            try JSONEncoder().encode(archive).write(to: stateURL, options: .atomic)
            try Data(archive.playlist.utf8).write(to: folder.appending(path: playlistFile), options: .atomic)
        }

        while !archive.isComplete {
            try Task.checkCancellation()
            let resumed = archive.duration
            // Slightly after the end, so that the server picks the keyframe where the last segment stopped.
            let session = try await client.startHLS(file, HLSRequest(
                start: resumed > 0 ? resumed + 0.05 : 0, player: player, order: UInt64(Date.now.timeIntervalSince1970 * 1000)))
            let base = String(session.url.prefix(upTo: session.url.lastIndex(of: "/").map { session.url.index(after: $0) } ?? session.url.endIndex))
            let part = archive.parts.count
            archive.parts.append(Part())
            var saved = 0
            do {
                while true {
                    let remote = HLSArchive.Remote(String(decoding: try await client.data("GET", session.url), as: UTF8.self))
                    if let map = remote.map, archive.parts[part].map == nil {
                        let name = "p\(part)-\(map)"
                        try await client.data("GET", base + map).write(to: folder.appending(path: name), options: .atomic)
                        archive.parts[part].map = name
                    }
                    for segment in remote.segments.dropFirst(saved) {
                        let data = try await client.data("GET", base + segment.name)
                        let name = "p\(part)-\(segment.name)"
                        try data.write(to: folder.appending(path: name), options: .atomic)
                        archive.parts[part].segments.append(Segment(name: name, duration: segment.duration))
                        saved += 1
                        bytes += Int64(data.count)
                        try store()
                        progress(duration > 0 ? min(0.999, archive.duration / duration) : 0, bytes)
                    }
                    if remote.ended {
                        archive.isComplete = true
                        break
                    }
                    try await Task.sleep(for: .seconds(1))
                }
            } catch let error as APIError where error.status == 404 {
                // The session expired while the app was suspended: another one continues from here.
            } catch {
                await client.stopHLS(session.id)
                throw error
            }
            await client.stopHLS(session.id)
            if archive.parts[part].segments.isEmpty { archive.parts.removeLast() }
            fruitless = saved == 0 ? fruitless + 1 : 0
            if fruitless >= 3 { throw APIError.badResponse("the conversion stops at \(Formatting.clock(resumed))") }
            try store()
        }
    }

    static func folderSize(_ folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var sum: Int64 = 0
        while let f = files?.nextObject() as? URL { sum += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return sum
    }
}
