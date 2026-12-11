import Foundation
import GRDB

/// One lift's workout left out of its trend, bests and suggested loads: a typo (405 for
/// 205) or an off day. The sets stay in the history; putting it back undoes it.
public struct TrendExclusion: AppRecord, Equatable {
    public static let databaseTableName = "trend_exclusion"
    public var id: String { Self.key(sessionId, exerciseId) }
    public var sessionId: String
    public var exerciseId: String
    public var createdAt: Date

    public init(sessionId: String, exerciseId: String, createdAt: Date = .now) {
        self.sessionId = sessionId; self.exerciseId = exerciseId; self.createdAt = createdAt
    }

    static func key(_ sessionId: String, _ exerciseId: String) -> String { "\(sessionId)/\(exerciseId)" }

    /// For queries joining `session s` and `session_exercise e`: true when the row counts.
    static let counts = "NOT EXISTS (SELECT 1 FROM trend_exclusion x WHERE x.session_id = s.id AND x.exercise_id = e.exercise_id)"

    /// Every left-out pair as "session/exercise".
    static func keys(_ db: Database) throws -> Set<String> {
        Set(try TrendExclusion.fetchAll(db).map(\.id))
    }
}

extension AppDatabase {
    /// Leaves the workout out (true) or puts it back (false).
    public func setLeftOut(_ leftOut: Bool, sessionId: String, exerciseId: String, now: Date = .now) throws {
        try writer.write { db in
            if leftOut {
                try TrendExclusion(sessionId: sessionId, exerciseId: exerciseId, createdAt: now).save(db)
            } else {
                try db.execute(sql: "DELETE FROM trend_exclusion WHERE session_id = ? AND exercise_id = ?", arguments: [sessionId, exerciseId])
            }
        }
    }
}
