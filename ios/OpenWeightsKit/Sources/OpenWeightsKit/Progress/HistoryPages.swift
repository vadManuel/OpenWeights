import Foundation
import GRDB

/// What a History row shows besides the session itself.
public struct SessionStats: Sendable, Equatable {
    public var sets = 0
    public var distanceM = 0.0
    public var cardioS = 0
    public init(sets: Int = 0, distanceM: Double = 0, cardioS: Int = 0) {
        self.sets = sets; self.distanceM = distanceM; self.cardioS = cardioS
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
            // The name as History shows it (WorkoutSession.displayName in the app), or any exercise in it.
            let pattern = "%" + q.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            let name: SQL = """
                COALESCE(name, CASE source WHEN 'healthkit' THEN 'Imported workout' ELSE 'Workout' END) LIKE \(pattern) ESCAPE '\\'
                """
            let exercises = try String.fetchAll(db, sql: "SELECT DISTINCT exercise_id FROM session_exercise")
                .filter { (Catalog.shared.exercise($0)?.name ?? $0).lowercased().contains(q) }
            request = exercises.isEmpty ? request.filter(literal: name)
                : request.filter(literal: "(\(name) OR id IN (SELECT session_id FROM session_exercise WHERE exercise_id IN \(exercises)))")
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
        }
        var mondays: [String: String] = [:], weekStarts: [String: String] = [:]
        for s in sessions {
            if mondays[s.localDate] == nil { mondays[s.localDate] = calendar.weekStart(s.localDate) }
            weekStarts[s.id] = mondays[s.localDate]
        }
        return Page(sessions: sessions, stats: stats, weekStarts: weekStarts,
                    next: more ? sessions.last.map { Cursor(startedAt: $0.startedAt, id: $0.id) } : nil)
    }
}
