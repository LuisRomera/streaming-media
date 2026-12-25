import Foundation

public struct SubtitleCue: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String
}

/// Cues of a WebVTT (or SRT) file. The server converts every text format to WebVTT.
public struct SubtitleTrack: Sendable, Equatable {
    public let cues: [SubtitleCue]
    /// Longest cue, which bounds how far back a lookup has to go.
    private let longest: Double

    public init(_ text: String) {
        var cues: [SubtitleCue] = []
        let normal = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for block in normal.split(separator: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let sides = lines[i].components(separatedBy: "-->")
            guard sides.count == 2, let start = Self.time(sides[0]),
                  let end = Self.time(sides[1].trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }) else { continue }
            let words = lines[(i + 1)...].joined(separator: "\n")
                .replacing(/<[^>]*>|\{\\[^}]*\}/, with: "")
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: "\u{A0}")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty, end > start { cues.append(SubtitleCue(start: start, end: end, text: words)) }
        }
        self.cues = cues.sorted { $0.start < $1.start }
        longest = cues.map { $0.end - $0.start }.max() ?? 0
    }

    private static func time(_ s: some StringProtocol) -> Double? {
        var total = 0.0
        for part in s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":") {
            guard let n = Double(part) else { return nil }
            total = total * 60 + n
        }
        return total
    }

    /// Text on screen at `time`; several cues may overlap.
    public func text(at time: Double) -> String? {
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        var found: [String] = [], i = low - 1
        while i >= 0, cues[i].start >= time - longest {
            if cues[i].end > time { found.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return found.isEmpty ? nil : found.joined(separator: "\n")
    }
}
