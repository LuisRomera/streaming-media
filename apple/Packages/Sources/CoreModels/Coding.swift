import Foundation

/// Server identifiers are 64-bit; `Int` is only 32 bits wide on older Apple Watch models.
public typealias MediaID = Int64

/// JSON conventions of the server: snake_case keys, naive capture dates kept as text.
public enum ServerJSON {
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

public enum ServerDate {
    /// Capture dates carry no time zone and are shown as local time.
    public static func capture(_ text: String, calendar: Calendar = .current) -> Date? {
        var numbers: [Int] = []
        for part in text.prefix(19).split(whereSeparator: { "-T: ".contains($0) }) {
            guard let n = Int(part) else { return nil }
            numbers.append(n)
        }
        guard numbers.count >= 3 else { return nil }
        numbers += Array(repeating: 0, count: 6 - min(6, numbers.count))
        return calendar.date(from: DateComponents(
            year: numbers[0], month: numbers[1], day: numbers[2],
            hour: numbers[3], minute: numbers[4], second: numbers[5]
        ))
    }

    /// The opposite of `capture`: `2026-01-31T20:15:00`, or only the day.
    public static func text(_ date: Date, hasTime: Bool, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let pad = { (n: Int?, size: Int) in String(repeating: "0", count: max(0, size - String(n ?? 0).count)) + String(n ?? 0) }
        let day = "\(pad(c.year, 4))-\(pad(c.month, 2))-\(pad(c.day, 2))"
        return hasTime ? "\(day)T\(pad(c.hour, 2)):\(pad(c.minute, 2)):\(pad(c.second, 2))" : day
    }

    /// Instants such as `updated_at`, which carry an offset and microseconds.
    public static func instant(_ text: String) -> Date? {
        let whole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        // Foundation only reads milliseconds, so the fraction is added separately.
        guard let dot = text.firstIndex(of: ".") else { return try? whole.parse(text) }
        let end = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
        let fraction = Double("0" + text[dot..<end]) ?? 0
        return (try? whole.parse(String(text[..<dot] + text[end...])))?.addingTimeInterval(fraction)
    }
}
