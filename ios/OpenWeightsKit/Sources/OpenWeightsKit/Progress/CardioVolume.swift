import Foundation

/// Cardio: minutes a week, averaged over the last 4 weeks. Every cardio entry counts (runs,
/// rides, rows, elliptical, stairs, and walks if they're brought in); pace doesn't, since an easy
/// run is not a sign of losing fitness. It sits beside the strength score, never inside it.
public struct CardioVolume: Sendable, Equatable {
    public struct Week: Sendable, Equatable, Identifiable {
        public var id: String { start }
        /// The Monday.
        public var start: String
        /// Minutes done that week.
        public var minutes: Double
        /// Minutes a week over the 4 weeks ending that week (or today, for this week).
        public var average: Double
    }

    public struct Kind: Sendable, Equatable, Identifiable {
        public var id: String { modality }
        public var modality: String
        public var name: String
        public var minutes: Double
    }

    /// A workout longer than this is a timer left running, not cardio.
    public static let longest = 12 * 3600
    static let windowDays = 28

    struct Entry: Sendable, Equatable { var day: Int; var modality: String; var minutes: Double }
    let entries: [Entry]          // by day
    let today: Int

    /// Nil when there's no cardio at all.
    public static func compute(_ log: TrainingLog, today: String) -> CardioVolume? {
        let todayN = CivilDay.number(today)
        var entries: [Entry] = []
        for s in log.sessions where s.day <= today {
            for c in s.cardio where c.durationS > 0 && c.durationS <= longest {
                entries.append(Entry(day: CivilDay.number(s.day), modality: c.modality, minutes: Double(c.durationS) / 60))
            }
        }
        guard !entries.isEmpty else { return nil }
        return CardioVolume(entries: entries.sorted { $0.day < $1.day }, today: todayN)
    }

    /// The first day with cardio.
    public var first: String { CivilDay.string(entries[0].day) }

    /// Minutes a week over the 4 weeks ending on a day.
    public func perWeek(on day: String) -> Double { perWeek(endingOn: min(CivilDay.number(day), today)) }

    /// Minutes a week over the last 4 weeks.
    public var current: Double { perWeek(endingOn: today) }

    func perWeek(endingOn end: Int) -> Double {
        let start = end - Self.windowDays + 1
        return entries.reduce(0) { $1.day >= start && $1.day <= end ? $0 + $1.minutes : $0 } / Double(Self.windowDays / 7)
    }

    /// Every week from the one holding `since` (or the first cardio) to this one.
    public func weeks(since: String? = nil) -> [Week] {
        let from = CivilDay.weekStart(since.map(CivilDay.number) ?? entries[0].day)
        var byWeek: [Int: Double] = [:]
        for e in entries { byWeek[CivilDay.weekStart(e.day), default: 0] += e.minutes }
        var out: [Week] = []
        var w = from
        while w <= today {
            out.append(Week(start: CivilDay.string(w), minutes: byWeek[w] ?? 0, average: perWeek(endingOn: min(w + 6, today))))
            w += 7
        }
        return out
    }

    /// Minutes by kind since a day (all time if nil), most first.
    public func byKind(since: String? = nil) -> [Kind] {
        let from = since.map(CivilDay.number) ?? .min
        var sum: [String: Double] = [:]
        for e in entries where e.day >= from { sum[e.modality, default: 0] += e.minutes }
        return sum.filter { $0.value >= 0.5 }.map { Kind(modality: $0.key, name: Self.name($0.key), minutes: $0.value) }
            .sorted { $0.minutes > $1.minutes }
    }

    public static func name(_ modality: String) -> String {
        switch modality {
        case "run": "Run"; case "bike": "Ride"; case "row": "Row"; case "walk": "Walk"; case "hike": "Hike"
        case "swim": "Swim"; case "elliptical": "Elliptical"; case "stair": "Stairs"; case "jump_rope": "Jump rope"
        case "climb": "Climbing"; case "ski_erg": "Ski erg"; case "other": "Other"
        default: modality.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
