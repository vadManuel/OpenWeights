import Foundation
import GRDB

/// Every workout on the phone, read once, for the score and the awards. Work sets only;
/// loads in kg, distances in metres.
public struct TrainingLog: Sendable {
    public struct Session: Sendable, Equatable {
        public var id: String
        public var day: String
        public var startedAt: Date
        public var gymId: String?
        public var planId: String?
        public var sets: [WorkSet]
        public var cardio: [Cardio]
        /// Active calories: measured, else estimated; nil without either.
        public var kcal: Double? = nil
        /// Only stretches, no cardio: a stretch session, not a workout (set from the exercises).
        public var stretch = false
    }

    public struct WorkSet: Sendable, Equatable {
        public var exerciseId: String
        public var loadKg: Double?
        public var reps: Int?
        public var timeS: Int?
        public var rpe: Double?
        /// False when the user left this lift's workout out of trends.
        public var counts: Bool
    }

    public struct Cardio: Sendable, Equatable {
        public var modality: String
        public var durationS: Int
        public var distanceM: Double?
    }

    /// What the score and awards need to know about an exercise (catalog or custom).
    public struct ExerciseInfo: Sendable, Equatable {
        public var name: String
        public var pattern: String
        public var measure: Measure
        public var equipment: [String]
        public var primaryMuscles: [String]
    }

    public var sessions: [Session]
    /// Body weight entries, oldest first.
    public var bodyWeights: [(day: String, kg: Double)]
    /// Programs the user finished, with the day of their last logged session.
    public var programsDone: [String]
    var info: [String: ExerciseInfo]

    public func exercise(_ id: String) -> ExerciseInfo? { info[id] }

    public init(sessions: [Session], bodyWeights: [(day: String, kg: Double)] = [], programsDone: [String] = [],
                info: [String: ExerciseInfo] = [:], catalog: Catalog = .shared) {
        self.bodyWeights = bodyWeights
        self.programsDone = programsDone
        var all = info
        for s in sessions { for set in s.sets where all[set.exerciseId] == nil {
            if let e = catalog.exercise(set.exerciseId) {
                all[set.exerciseId] = ExerciseInfo(name: e.name, pattern: e.pattern, measure: e.measure, equipment: e.equipment,
                                                   primaryMuscles: e.primary_muscles)
            }
        } }
        self.info = all
        self.sessions = sessions.sorted { $0.startedAt < $1.startedAt }.map { s in
            var s = s
            s.stretch = s.cardio.isEmpty && !s.sets.isEmpty && s.sets.allSatisfy { all[$0.exerciseId]?.pattern == "mobility" }
            return s
        }
    }

    public static func load(_ db: AppDatabase, catalog: Catalog = .shared) throws -> TrainingLog {
        try db.writer.read { try read($0, catalog: catalog) }
    }

    public static func read(_ db: Database, catalog: Catalog = .shared) throws -> TrainingLog {
        do {
            let excluded = try TrendExclusion.keys(db)
            var sessions: [String: Session] = [:]
            for s in try WorkoutSession.fetchAll(db) {
                sessions[s.id] = Session(id: s.id, day: s.localDate, startedAt: s.startedAt, gymId: s.gymId, planId: s.planId, sets: [], cardio: [])
            }
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.session_id AS sid, e.exercise_id AS ex, l.load_kg AS load, l.reps AS reps, l.time_s AS t, l.rpe AS rpe
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id
                WHERE l.is_warmup = 0 ORDER BY e.position, l.position
                """)
            for r in rows {
                let sid: String = r["sid"], ex: String = r["ex"]
                sessions[sid]?.sets.append(WorkSet(exerciseId: ex, loadKg: r["load"], reps: r["reps"], timeS: r["t"], rpe: r["rpe"],
                                                   counts: !excluded.contains(TrendExclusion.key(sid, ex))))
            }
            for c in try CardioLog.order(Column("position")).fetchAll(db) {
                sessions[c.sessionId]?.cardio.append(Cardio(modality: c.modality, durationS: c.durationS, distanceM: c.distanceM))
            }
            for (id, e) in try Calories.all(db) { sessions[id]?.kcal = e.total }
            // A session with nothing in it isn't a workout.
            let list = sessions.values.filter { !$0.sets.isEmpty || !$0.cardio.isEmpty }
            var info: [String: ExerciseInfo] = [:]
            for c in try CustomExercise.fetchAll(db) {
                info[c.id] = ExerciseInfo(name: c.name, pattern: c.pattern, measure: c.measure, equipment: c.equipment, primaryMuscles: c.primaryMuscles)
            }
            let weights = try BodyMetric.filter(Column("type") == "weight_kg").order(Column("date")).fetchAll(db).map { (day: $0.date, kg: $0.value) }
            var done: [String] = []
            // A program counts as done once there's a workout from it in every one of its weeks
            // ("finished, every week"), dated the day the last week was covered. Reaching its end
            // date alone isn't finishing it.
            for p in try PlanRecord.filter(Column("kind") == "program" && Column("status") == "completed").fetchAll(db) {
                let weeks = p.programPlan?.weeks.count ?? 0
                guard weeks > 0 else { continue }
                let rows = try Row.fetchAll(db, sql: "SELECT plan_id, local_date FROM session WHERE plan_id LIKE ? ORDER BY local_date",
                                            arguments: ["\(p.id):%"])
                var covered = Set<Int>()
                for row in rows {
                    let planId: String = row["plan_id"], day: String = row["local_date"]
                    // "<program id>:w3-2": week 3.
                    guard let ref = planId.split(separator: ":").last, ref.hasPrefix("w"),
                          let week = Int(ref.dropFirst().prefix { $0.isNumber }) else { continue }
                    covered.insert(week)
                    if covered.count >= weeks { done.append(day); break }
                }
            }
            return TrainingLog(sessions: list, bodyWeights: weights, programsDone: done.sorted(), info: info, catalog: catalog)
        }
    }
}
