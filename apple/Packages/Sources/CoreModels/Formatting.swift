import Foundation

public enum Formatting {
    /// 3725 -> "1:02:05"
    public static func clock(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds)) : 0
        let pad = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
        return s >= 3600 ? "\(s / 3600):\(pad(s / 60 % 60)):\(pad(s % 60))" : "\(s / 60):\(pad(s % 60))"
    }

    public static func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }

    /// "1 hr 32 min"
    public static func runtime(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
    public static func duration(ms: Int64) -> String { runtime(minutes: max(1, Int((Double(ms) / 60_000).rounded()))) }
    public static func remaining(ms: Int64) -> String { "\(duration(ms: ms)) left" }

    public static func episodeCode(season: Int, number: Int) -> String {
        season == 0 ? "Special \(number)" : "S\(season), E\(number)"
    }

    public static func language(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code != "und" else { return nil }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// Files say "spa", "es" or "es-ES" for the same one.
    public static func sameLanguage(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, !a.isEmpty else { return false }
        let short = { (code: String) in
            let base = code.lowercased().split { $0 == "-" || $0 == "_" }.first.map(String.init) ?? code
            return Locale.LanguageCode(base).identifier(.alpha2) ?? base
        }
        return short(a) == short(b)
    }

    public static func count(_ n: Int64, _ one: String, _ many: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? one : many ?? one + "s")"
    }

    /// Section title of the timeline for the newest day in it.
    public static func section(day: String, grouping: PhotoTimeline.Grouping, now: Date = .now) -> String {
        guard day != PhotoBucket.undated, let date = ServerDate.capture(day) else { return "No Date" }
        switch grouping {
        case .year: return String(day.prefix(4))
        case .month: return date.formatted(.dateTime.month(.wide).year())
        case .day:
            let calendar = Calendar.current
            if calendar.isDate(date, inSameDayAs: now) { return "Today" }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
                return "Yesterday"
            }
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.wide)
            return date.formatted(sameYear ? style : style.year())
        }
    }
}
