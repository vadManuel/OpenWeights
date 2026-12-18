import Foundation
import GRDB

/// What a History row shows besides the session itself.
public struct SessionStats: Sendable, Equatable {
    public var sets = 0
    public var distanceM = 0.0
    public var cardioS = 0
    /// Active calories as shown (measured exactly, estimates to the nearest 10); nil: none.
    public var kcal: Int? = nil
    public var kcalMeasured = false
    /// A stretch session: how many stretches (nil for a workout).
    public var stretches: Int? = nil
    public init(sets: Int = 0, distanceM: Double = 0, cardioS: Int = 0, kcal: Int? = nil, kcalMeasured: Bool = false) {
        self.sets = sets; self.distanceM = distanceM; self.cardioS = cardioS; self.kcal = kcal; self.kcalMeasured = kcalMeasured
    }
}

/// History a page at a time, newest first, so a long Apple Health history opens as fast as a
/// short one. Search runs here too: it has to see workouts that aren't loaded yet.
public enum HistoryPages {
    public static let size = 60

    /// Where the next page starts: the last session shown.
    public struct Cursor: Sendable, Equatable {
        public var startedAt: Date
        public var id: String
    }

    public struct Page: Sendable {
        public var sessions: [WorkoutSession]
        public var stats: [String: SessionStats]
        /// The Monday of each session's week, by session id.
        public var weekStarts: [String: String]
        /// Nil when there's nothing older.
        public var next: Cursor?
    }

    public static func page(_ db: Database, after cursor: Cursor? = nil, matching query: String = "",
                            limit: Int = size, calendar: LocalCalendar) throws -> Page {
        var request = WorkoutSession.order(Column("started_at").desc, Column("id").desc)
        if let c = cursor {
            request = request.filter(Column("started_at") < c.startedAt
                                     || (Column("started_at") == c.startedAt && Column("id") < c.id))
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            // The words as a name or exercise; or, when part of it reads as a date ("dec 12",
            // "saturday", "2025", "12/10", "2026-12-10"), that date with the other words as a name.
            var match = try textMatch(q, db)
            if let d = dateMatch(q) {
                let rest = try d.rest.isEmpty ? nil : textMatch(d.rest, db)
                match = rest.map { "(\(match) OR (\(d.sql) AND \($0)))" } ?? "(\(match) OR \(d.sql))"
            }
            request = request.filter(literal: match)
        }
        var sessions = try request.limit(limit + 1).fetchAll(db)
        let more = sessions.count > limit
        if more { sessions.removeLast() }

        var stats: [String: SessionStats] = [:]
        let ids = sessions.map(\.id)
        if !ids.isEmpty {
            for r in try SQLRequest<Row>(literal: """
                SELECT e.session_id AS id, COUNT(l.id) AS sets FROM set_log l
                JOIN session_exercise e ON e.id = l.session_exercise_id
                WHERE e.session_id IN \(ids) GROUP BY e.session_id
                """).fetchAll(db) {
                stats[r["id"], default: .init()].sets = r["sets"]
            }
            for r in try SQLRequest<Row>(literal: """
                SELECT session_id AS id, SUM(distance_m) AS d, SUM(duration_s) AS t FROM cardio_log
                WHERE session_id IN \(ids) GROUP BY session_id
                """).fetchAll(db) {
                stats[r["id"], default: .init()].distanceM = r["d"] ?? 0
                stats[r["id"], default: .init()].cardioS = r["t"] ?? 0
            }
            let stretchIds = try Stretching.sessionIds(db, among: ids)
            if !stretchIds.isEmpty {
                for r in try SQLRequest<Row>(literal: """
                    SELECT session_id AS id, COUNT(DISTINCT exercise_id) AS n FROM session_exercise
                    WHERE session_id IN \(Array(stretchIds)) GROUP BY session_id
                    """).fetchAll(db) { stats[r["id"], default: .init()].stretches = r["n"] }
            }
            for (id, e) in try Calories.all(db, ids: ids) {
                stats[id, default: .init()].kcal = e.shown
                stats[id, default: .init()].kcalMeasured = e.isMeasured
            }
        }
        var mondays: [String: String] = [:], weekStarts: [String: String] = [:]
        for s in sessions {
            if mondays[s.localDate] == nil { mondays[s.localDate] = calendar.weekStart(s.localDate) }
            weekStarts[s.id] = mondays[s.localDate]
        }
        return Page(sessions: sessions, stats: stats, weekStarts: weekStarts,
                    next: more ? sessions.last.map { Cursor(startedAt: $0.startedAt, id: $0.id) } : nil)
    }

    /// The name as History shows it (WorkoutSession.displayName in the app), or any exercise in it.
    static func textMatch(_ q: String, _ db: Database) throws -> SQL {
        let pattern = "%" + q.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        let name: SQL = """
            COALESCE(name, CASE source WHEN 'healthkit' THEN 'Imported workout' ELSE 'Workout' END) LIKE \(pattern) ESCAPE '\\'
            """
        let exercises = try String.fetchAll(db, sql: "SELECT DISTINCT exercise_id FROM session_exercise")
            .filter { (Catalog.shared.exercise($0)?.name ?? $0).lowercased().contains(q) }
        return exercises.isEmpty ? "(\(name))"
            : "(\(name) OR id IN (SELECT session_id FROM session_exercise WHERE exercise_id IN \(exercises)))"
    }

    /// The parts of a search that read as a date, as a condition on local_date, and the words left.
    static func dateMatch(_ q: String) -> (sql: SQL, rest: String)? {
        var conditions: [SQL] = []
        var rest: [String] = []
        let english = Locale(identifier: "en_US")
        func names(_ f: (DateFormatter) -> [String]?) -> [String] {
            [english, Locale.current].flatMap { l -> [String] in
                let d = DateFormatter(); d.locale = l
                return (f(d) ?? []).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            }
        }
        let months = names(\.monthSymbols), shortMonths = names(\.shortMonthSymbols)
        let days = names(\.weekdaySymbols), shortDays = names(\.shortWeekdaySymbols)
        func index(_ t: String, _ full: [String], _ short: [String], _ n: Int) -> Int? {
            for (i, name) in (full + short).enumerated() where name == t || (t.count >= 3 && name.hasPrefix(t)) { return i % n }
            return nil
        }
        for raw in q.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) {
            let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let digits = t.replacingOccurrences(of: "(st|nd|rd|th)$", with: "", options: .regularExpression)
            if let m = index(t, months, shortMonths, 12) {
                conditions.append("substr(local_date, 6, 2) = \(String(format: "%02d", m + 1))")
            } else if let w = index(t, days, shortDays, 7) {
                conditions.append("strftime('%w', local_date) = \(String(w))")   // weekdaySymbols start on Sunday
            } else if t.range(of: #"^\d{4}-\d{2}(-\d{2})?$"#, options: .regularExpression) != nil {
                conditions.append("local_date LIKE \(t + "%")")
            } else if let parts = Optional(t.split(separator: "/").compactMap { Int($0) }), parts.count >= 2, parts.count == t.split(separator: "/").count,
                      (1...12).contains(parts[0]), (1...31).contains(parts[1]) {
                conditions.append("substr(local_date, 6, 5) = \(String(format: "%02d-%02d", parts[0], parts[1]))")
                if parts.count == 3 { conditions.append("substr(local_date, 1, 4) = \(String(parts[2] < 100 ? 2000 + parts[2] : parts[2]))") }
            } else if let y = Int(t), t.count == 4, (1990...2100).contains(y) {
                conditions.append("substr(local_date, 1, 4) = \(t)")
            } else if let d = Int(digits), digits.count <= 2, (1...31).contains(d) {
                conditions.append("substr(local_date, 9, 2) = \(String(format: "%02d", d))")
            } else {
                rest.append(raw)
            }
        }
        guard !conditions.isEmpty else { return nil }
        return (conditions.dropFirst().reduce(conditions[0]) { "\($0) AND \($1)" }, rest.joined(separator: " "))
    }
}
