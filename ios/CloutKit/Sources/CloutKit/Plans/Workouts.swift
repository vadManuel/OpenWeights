import Foundation
import GRDB

/// A workout being logged. Built from a planned session (or empty), edited by the UI,
/// then saved by `Workouts.finish`. Loads here are in the user's units.
public struct WorkoutDraft: Codable, Sendable, Equatable {
    public struct PlannedSet: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var kind: String? // top | backoff | ...
        public var targetReps: Reps?
        public var targetTimeS: Int?
        public var targetDistanceM: Double?
        public var targetRpe: Double?
        public var suggestedLoad: Double?
        // What actually happened:
        public var done = false
        public var load: Double?
        public var reps: Int?
        public var timeS: Int?
        public var distanceM: Double?
        public var rpe: Double?

        public init(kind: String? = nil, targetReps: Reps? = nil, targetTimeS: Int? = nil, targetDistanceM: Double? = nil,
                    targetRpe: Double? = nil, suggestedLoad: Double? = nil) {
            self.kind = kind; self.targetReps = targetReps; self.targetTimeS = targetTimeS
            self.targetDistanceM = targetDistanceM; self.targetRpe = targetRpe; self.suggestedLoad = suggestedLoad
            load = suggestedLoad; reps = targetReps?.low; timeS = targetTimeS; distanceM = targetDistanceM
        }
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var exerciseId: String
        public var name: String
        public var measure: Measure
        public var substitutedFor: String?
        public var cue: String?
        public var restS: Int?
        public var group: Int // items sharing a group are a superset/circuit
        public var sets: [PlannedSet]
        /// No history for an RPE target: work up to the target effort and the app learns from it.
        public var calibrate: Bool
    }

    public var planId: String?
    public var name: String
    public var gymId: String?
    public var startedAt: Date
    public var intent: String?
    public var items: [Item]

    public var plannedSetCount: Int { items.reduce(0) { $0 + $1.sets.count } }
    public var doneSetCount: Int { items.reduce(0) { $0 + $1.sets.filter(\.done).count } }
}

public struct Workouts: Sendable {
    public let db: AppDatabase
    public let catalog: Catalog
    public let timeZone: TimeZone

    public init(db: AppDatabase, catalog: Catalog = .shared, timeZone: TimeZone = .current) {
        self.db = db; self.catalog = catalog; self.timeZone = timeZone
    }

    public func units() throws -> Units { try db.setting(.units, as: Units.self) ?? .metric }

    /// Best recent estimated 1RM (kg) from the last three sessions with the exercise.
    public func currentE1rmKg(_ exerciseId: String) throws -> Double? {
        try db.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT s.local_date AS day, l.load_kg AS load, l.reps AS reps, l.rpe AS rpe
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND l.is_warmup = 0 AND l.load_kg IS NOT NULL AND l.reps IS NOT NULL
                ORDER BY s.started_at DESC LIMIT 200
                """, arguments: [exerciseId])
            var byDay: [String: Double] = [:]
            var order: [String] = []
            for r in rows {
                let day: String = r["day"]
                guard let e = TrainingMath.e1rm(load: r["load"], reps: r["reps"], rpe: r["rpe"]) else { continue }
                if byDay[day] == nil { order.append(day) }
                byDay[day] = max(byDay[day] ?? 0, e)
            }
            return order.prefix(3).compactMap { byDay[$0] }.max()
        }
    }

    public func gym(_ id: String?) throws -> Gym? {
        try db.writer.read { db in
            if let id, let g = try Gym.fetchOne(db, key: id) { return g }
            let settings = try AppDatabase.setting(db, .gymSettings, as: GymSettings.self)
            return try settings.flatMap { try Gym.fetchOne(db, key: $0.default_gym_id) } ?? Gym.fetchOne(db)
        }
    }

    func info(_ id: String, custom: [String: CustomExercise]) -> (name: String, measure: Measure, ex: Catalog.Exercise?) {
        if let c = custom[id] { return (c.name, c.measure, nil) }
        if let e = catalog.exercise(id) { return (e.name, e.measure, e) }
        return (id, .loadReps, nil)
    }

    /// Builds the workout for one planned session at a gym (the plan's, or another the user switched to).
    public func draft(plan: PlanRecord?, session: SessionPlan, gym: Gym?, now: Date = .now) throws -> WorkoutDraft {
        let units = try units()
        let resolver = LoadResolver(units: units, catalog: catalog)
        let owned = catalog.owned(gym?.items ?? [])
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        var items: [WorkoutDraft.Item] = []

        for (g, block) in session.blocks.enumerated() where block.type != "cardio" {
            for p in block.exercises ?? [] {
                // Use the planned exercise if the gym can do it, else the first alternate that fits.
                var chosen = p.exercise_id
                var substitutedFor: String?
                if let ex = catalog.exercise(p.exercise_id), !catalog.canDo(equipment: ex.equipment, alternatives: ex.equipment_alternatives, owned: owned),
                   let alt = (p.alternates ?? []).first(where: { id in
                       catalog.exercise(id).map { catalog.canDo(equipment: $0.equipment, alternatives: $0.equipment_alternatives, owned: owned) } ?? false
                   }) {
                    chosen = alt
                    substitutedFor = p.exercise_id
                }
                let i = info(chosen, custom: custom)
                let e1rm = try currentE1rmKg(chosen)
                let implement = i.ex.map { resolver.implement(for: $0, gym: gym) }
                var topSet: Double?
                var sets: [WorkoutDraft.PlannedSet] = []
                for group in p.sets {
                    let target = resolver.target(group.intensity, reps: group.reps, measure: i.measure, e1rmKg: e1rm, topSet: topSet)
                    let load = target.map { t in implement.map { resolver.round(t, with: $0) } ?? TrainingMath.roundedLoad(t) }
                    if group.kind == "top", topSet == nil { topSet = load }
                    for _ in 0..<group.count {
                        sets.append(.init(kind: group.kind, targetReps: group.reps, targetTimeS: group.time_s,
                                          targetDistanceM: group.distance_m, targetRpe: group.intensity.rpe, suggestedLoad: load))
                    }
                }
                let needsHistory = i.measure == .loadReps && e1rm == nil && p.sets.contains { $0.intensity.rpe != nil && $0.intensity.load == nil }
                items.append(.init(exerciseId: chosen, name: substitutedFor == nil ? p.name : i.name, measure: i.measure,
                                   substitutedFor: substitutedFor, cue: p.cue, restS: p.rest_s, group: g, sets: sets,
                                   calibrate: needsHistory))
            }
        }
        return WorkoutDraft(planId: plan?.id, name: session.name, gymId: gym?.id, startedAt: now, intent: session.intent, items: items)
    }

    public func emptyDraft(gym: Gym?, now: Date = .now) -> WorkoutDraft {
        WorkoutDraft(planId: nil, name: "Workout", gymId: gym?.id, startedAt: now, intent: nil, items: [])
    }

    public func item(for exerciseId: String, group: Int) throws -> WorkoutDraft.Item {
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        let i = info(exerciseId, custom: custom)
        return .init(exerciseId: exerciseId, name: i.name, measure: i.measure, group: group,
                     sets: [.init(targetReps: i.measure == .time ? nil : .exact(8), targetTimeS: i.measure == .time ? 30 : nil)],
                     calibrate: false)
    }

    /// Saves completed sets as a session and updates the plan it came from.
    @discardableResult
    public func finish(_ draft: WorkoutDraft, sessionRpe: Double?, notes: String? = nil, endedAt: Date = .now) throws -> String {
        let units = try units()
        let cal = LocalCalendar(timeZone: timeZone)
        return try db.writer.write { db in
            let session = WorkoutSession(startedAt: draft.startedAt, endedAt: endedAt, localDate: cal.day(draft.startedAt),
                                         name: draft.name, gymId: draft.gymId, planId: draft.planId, sessionRpe: sessionRpe, notes: notes)
            try session.insert(db)
            var position = 0
            for item in draft.items where item.sets.contains(where: \.done) {
                let e = SessionExercise(sessionId: session.id, position: position, exerciseId: item.exerciseId, substitutedFor: item.substitutedFor)
                try e.insert(db)
                position += 1
                for (j, s) in item.sets.filter(\.done).enumerated() {
                    try SetLog(sessionExerciseId: e.id, position: j, loadKg: s.load.map { units.kg(fromLoad: $0) }, reps: s.reps,
                               timeS: s.timeS, distanceM: s.distanceM, rpe: s.rpe, completedAt: endedAt).insert(db)
                }
            }
            if let planId = draft.planId, var plan = try PlanRecord.fetchOne(db, key: planId) {
                let pct = draft.plannedSetCount == 0 ? 100 : (Double(draft.doneSetCount) / Double(draft.plannedSetCount) * 100).rounded()
                plan.status = pct >= 90 ? "completed" : "partial"
                plan.completedSessionId = session.id
                plan.completionPct = pct
                plan.substitutions = draft.items.filter { $0.substitutedFor != nil }.count
                try plan.update(db)
            }
            return session.id
        }
    }
}
