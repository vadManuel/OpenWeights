import Foundation
import GRDB

/// What a machine's logged loads say about its stack: numbers that are round in the other
/// unit (154 lb is 70 kg) were most likely read off a stack marked in it.
public enum MachineHistory {
    /// The guess: the stack's likely unit, and up to two loads both ways.
    public struct Guess: Sendable, Equatable {
        /// "lb" or "kg".
        public var unit: String
        /// As printed on the stack: 47.5, 70.
        public var printed: [Double]
        /// As logged, in the user's unit: 104.5, 154.
        public var logged: [Double]
    }

    /// Loads logged at a gym on exercises that use this machine, in kg, distinct.
    public static func loads(_ db: AppDatabase, machine: String, gymId: String, catalog: Catalog = .shared) throws -> [Double] {
        let ids = catalog.exercises.filter { e in ([e.equipment] + e.equipment_alternatives).contains { $0.contains(machine) } }.map(\.id)
        guard !ids.isEmpty else { return [] }
        return try db.writer.read { db in
            try Double.fetchAll(db, sql: """
                SELECT DISTINCT l.load_kg FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id
                JOIN session s ON s.id = e.session_id
                WHERE s.gym_id = ? AND l.load_kg > 0 AND e.exercise_id IN (\(databaseQuestionMarks(count: ids.count)))
                ORDER BY s.started_at DESC LIMIT 200
                """, arguments: StatementArguments([gymId] + ids))
        }
    }

    /// The unit the loads look printed in, when it isn't the user's: most of them land on a
    /// round number in the other unit (2.5 kg or 5 lb steps) and fewer on one in the user's.
    /// Nil when the loads say nothing either way.
    public static func guess(kg loads: [Double], units: Units) -> Guess? {
        let user = units.load
        let other: Units.Load = user == .kg ? .lb : .kg
        func value(_ kg: Double, _ u: Units.Load) -> Double { u == .kg ? kg : kg / Units.kgPerLb }
        func round(_ v: Double, _ u: Units.Load, tolerance: Double) -> Double? {
            let step = u == .kg ? 2.5 : 5
            let r = (v / step).rounded() * step
            return abs(v - r) <= tolerance ? r : nil
        }
        // Typed in the user's unit, so the user's numbers are exact and the other unit's are
        // off by the rounding of the conversion (70 kg typed as 154 lb is 69.85 kg).
        let inOther = loads.compactMap { kg in round(value(kg, other), other, tolerance: other == .kg ? 0.3 : 0.7).map { (kg, $0) } }
        let inUser = loads.filter { round(value($0, user), user, tolerance: 0.05) != nil }
        guard inOther.count >= 2, inOther.count > inUser.count else { return nil }
        let picked = inOther.filter { round(value($0.0, user), user, tolerance: 0.05) == nil }
        let examples = Array((picked.isEmpty ? inOther : picked).sorted { $0.1 < $1.1 }.prefix(2))
        return Guess(unit: other.rawValue, printed: examples.map(\.1),
                     logged: examples.map { (value($0.0, user) * 10).rounded() / 10 })
    }
}
