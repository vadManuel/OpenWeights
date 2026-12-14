import Foundation
import GRDB

/// How a machine is set up for one exercise at one gym: the sled's weight on a plate-loaded
/// machine, the pulley notch and attachment on a cable, a seat or pad note. Saved from the
/// set screen and shown the next time ("Saved from last time"). Local to this phone; backups
/// include it.
public struct ExerciseSetup: Codable, FetchableRecord, PersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "exercise_setup"
    public static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy { .convertFromSnakeCase }
    public static var databaseColumnEncodingStrategy: DatabaseColumnEncodingStrategy { .convertToSnakeCase }

    /// The gym's id, or "" for a workout with no gym.
    public var gymId: String
    public var exerciseId: String
    /// Kilograms, like every stored load.
    public var sledKg: Double?
    /// Pulley notch, counted from the bottom.
    public var pulley: Int?
    public var attachment: String?
    /// Seat, pad or anything else: "Thigh pad on notch 4".
    public var note: String?
    /// Which of the gym's machines of this kind (0 = the first), when it has more than one.
    public var machine: Int?
    public var updatedAt: Date

    public init(gymId: String, exerciseId: String, sledKg: Double? = nil, pulley: Int? = nil,
                attachment: String? = nil, note: String? = nil, machine: Int? = nil, updatedAt: Date = .now) {
        self.gymId = gymId; self.exerciseId = exerciseId; self.sledKg = sledKg; self.pulley = pulley
        self.attachment = attachment; self.note = note; self.machine = machine; self.updatedAt = updatedAt
    }

    /// Nothing saved worth showing.
    public var isEmpty: Bool {
        sledKg == nil && pulley == nil && (attachment ?? "").isEmpty && (note ?? "").isEmpty && (machine ?? 0) == 0
    }

    /// Attachments to pick from on a cable.
    public static let attachments = ["Single handle", "Two handles", "Straight bar", "V-handle", "Rope", "Lat bar", "Ankle strap"]
}

extension AppDatabase {
    /// Every saved setup at a gym, by exercise id.
    public func setups(gymId: String?) throws -> [String: ExerciseSetup] {
        try writer.read { db in
            let rows = try ExerciseSetup.filter(Column("gym_id") == (gymId ?? "")).fetchAll(db)
            return Dictionary(rows.map { ($0.exerciseId, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// Saves a setup, or removes it when nothing is left in it. A new sled weight changes
    /// what every logged set of that machine at that gym weighed in total (the plates were
    /// the same), so those loads move by the difference in the same write: history, records
    /// and the next target stay comparable.
    public func saveSetup(_ setup: ExerciseSetup) throws {
        try writer.write { db in
            let old = try Double.fetchOne(db, sql: "SELECT sled_kg FROM exercise_setup WHERE gym_id = ? AND exercise_id = ?",
                                          arguments: [setup.gymId, setup.exerciseId])
            let delta = (setup.sledKg ?? 0) - (old ?? 0)
            if abs(delta) > 0.0001 {
                try db.execute(sql: """
                    UPDATE set_log SET load_kg = load_kg + ?
                    WHERE load_kg IS NOT NULL AND session_exercise_id IN (
                      SELECT e.id FROM session_exercise e JOIN session s ON s.id = e.session_id
                      WHERE e.exercise_id = ? AND s.gym_id IS ?)
                    """, arguments: [delta, setup.exerciseId, setup.gymId.isEmpty ? nil : setup.gymId])
            }
            if setup.isEmpty {
                try db.execute(sql: "DELETE FROM exercise_setup WHERE gym_id = ? AND exercise_id = ?", arguments: [setup.gymId, setup.exerciseId])
            } else {
                try setup.save(db)
            }
        }
    }
}
