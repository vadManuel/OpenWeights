import Foundation
import GRDB

// The assistant manages everything the app can: workouts (list, edit, delete, restore),
// profile, goals, schedule, units, injuries, notes, body data, and program responses.
// Wire formats: docs/plan-schema.md → "Managing workouts, profile and more".

// MARK: Recently deleted

/// A deleted workout, or the version before an edit, kept 30 days.
public struct TrashEntry: AppRecord, Equatable {
    public static let databaseTableName = "session_trash"
    public var id: String
    public var sessionId: String
    public var reason: String // deleted | edited
    public var deletedAt: Date
    public var deletedBy: String // user | assistant
    public var payload: StoredWorkout

    public init(id: String = ULID.make(), sessionId: String, reason: String, deletedAt: Date, deletedBy: String, payload: StoredWorkout) {
        self.id = id; self.sessionId = sessionId; self.reason = reason; self.deletedAt = deletedAt
        self.deletedBy = deletedBy; self.payload = payload
    }
}

/// A session exactly as stored, rows and all, so restoring brings it back unchanged.
public struct StoredWorkout: Codable, Sendable, Equatable {
    public var session: WorkoutSession
    public var exercises: [SessionExercise]
    public var sets: [SetLog]
    public var cardio: [CardioLog]

    static func load(_ id: String, _ db: Database) throws -> StoredWorkout? {
        guard let session = try WorkoutSession.fetchOne(db, key: id) else { return nil }
        let exercises = try SessionExercise.filter(Column("session_id") == id).order(Column("position")).fetchAll(db)
        let sets = try SetLog.filter(exercises.map(\.id).contains(Column("session_exercise_id"))).order(Column("position")).fetchAll(db)
        let cardio = try CardioLog.filter(Column("session_id") == id).order(Column("position")).fetchAll(db)
        return StoredWorkout(session: session, exercises: exercises, sets: sets, cardio: cardio)
    }

    func insert(_ db: Database) throws {
        try session.insert(db)
        for e in exercises { try e.insert(db) }
        for s in sets { try s.insert(db) }
        for c in cardio { try c.insert(db) }
    }
}

public enum WorkoutTrash {
    public static let keepDays = 30

    /// Moves a workout to Recently deleted. Returns false if there's no such workout.
    @discardableResult
    public static func delete(_ sessionId: String, by: String, reason: String = "deleted", _ db: Database, now: Date) throws -> Bool {
        guard let stored = try StoredWorkout.load(sessionId, db) else { return false }
        try TrashEntry(sessionId: sessionId, reason: reason, deletedAt: now, deletedBy: by, payload: stored).insert(db)
        try WorkoutSession.deleteOne(db, key: sessionId) // exercises, sets and cardio cascade
        return true
    }

    /// Brings back the newest trash entry for a workout. An edited version swaps places with
    /// the current one, which goes to the trash, so restoring again undoes the restore.
    @discardableResult
    public static func restore(_ sessionId: String, by: String, _ db: Database, now: Date) throws -> Bool {
        guard let entry = try TrashEntry.filter(Column("session_id") == sessionId).order(Column("deleted_at").desc).fetchOne(db) else { return false }
        if try WorkoutSession.exists(db, key: sessionId) {
            try delete(sessionId, by: by, reason: "edited", db, now: now)
        }
        try entry.payload.insert(db)
        try entry.delete(db)
        return true
    }

    public static func list(_ db: Database) throws -> [TrashEntry] {
        try TrashEntry.order(Column("deleted_at").desc).fetchAll(db)
    }

    public static func purge(_ db: Database, now: Date) throws {
        try TrashEntry.filter(Column("deleted_at") < now.addingTimeInterval(-Double(keepDays) * 86_400)).deleteAll(db)
    }
}

// MARK: Changes from the assistant

/// Fields given replace the workout's; exercise and cardio lists replace whole.
public struct WorkoutChanges: Codable, Sendable, Equatable {
    public var started_at: String?
    public var ended_at: String?
    public var name: String?
    public var gym_id: String?
    public var session_rpe: Double?
    public var notes: String?
    public var exercises: [WorkoutRecord.Exercise]?
    public var cardio: [HistoryImport.Cardio]?
}

public struct SettingsChange: Codable, Sendable, Equatable {
    public struct UnitsChange: Codable, Sendable, Equatable {
        public var load: Units.Load?; public var body_weight: Units.Load?
        public var distance: Units.Distance?; public var swim_distance: Units.Swim?
    }
    public struct ProfileChange: Codable, Sendable, Equatable {
        public var experience: String?; public var birth_year: Int?; public var sex: String?
        public var height_cm: Double?; public var training_age_years: Double?; public var cardio_experience: String?
    }
    public struct GoalsChange: Codable, Sendable, Equatable {
        public var primary: String?; public var secondary: [String]?; public var focus_muscles: [String]?; public var notes: String?
    }
    public struct ScheduleChange: Codable, Sendable, Equatable {
        public var target_sessions_per_week: Int?; public var preferred_days: [String]?; public var session_minutes: Int?
    }
    public var units: UnitsChange?
    public var profile: ProfileChange?
    public var goals: GoalsChange?
    public var schedule: ScheduleChange?
}

public struct ConstraintChange: Codable, Sendable, Equatable {
    public struct Constraint: Codable, Sendable, Equatable {
        public var id: String; public var kind: String; public var description: String
        public var muscles: [String]?; public var exercise_ids: [String]?
        public var severity: String?; public var since: String?; public var until: String?
    }
    public var constraint: Constraint?
    public var remove_id: String?
}

public struct NoteChange: Codable, Sendable, Equatable {
    public struct NoteBody: Codable, Sendable, Equatable { public var id: String; public var date: String; public var text: String; public var tags: [String]? }
    public var note: NoteBody?
    public var remove_id: String?
}

public struct BodyMetricsChange: Codable, Sendable, Equatable {
    public struct Metric: Codable, Sendable, Equatable {
        public var type: String; public var date: String; public var value: Double
        /// For body_fat_pct: a scan ("dexa", "bod_pod", "underwater").
        public var scan: String? = nil
    }
    public var metrics: [Metric]
}

/// Body values the assistant changes (update_body_metrics): a new value, a new date, or both.
public struct BodyMetricsUpdate: Codable, Sendable, Equatable {
    public struct Change: Codable, Sendable, Equatable {
        public var type: String; public var date: String; public var new_date: String?; public var value: Double?
        /// Only the value from this source (as list_body_metrics shows it).
        public var source: String? = nil
    }
    public var changes: [Change]
}

/// Body values the assistant deletes (delete_body_metrics), by type and date.
public struct BodyMetricsDelete: Codable, Sendable, Equatable {
    public struct Key: Codable, Sendable, Equatable {
        public var type: String; public var date: String
        /// Only the value from this source; all of that type and day without it.
        public var source: String? = nil
    }
    public var metrics: [Key]
}

extension InboxApplier {
    func applyWorkoutDelete(_ ids: [String], _ db: Database, now: Date) throws {
        for id in ids { try WorkoutTrash.delete(id, by: "assistant", db, now: now) }
    }

    func applyWorkoutRestore(_ ids: [String], _ db: Database, now: Date) throws {
        for id in ids { try WorkoutTrash.restore(id, by: "assistant", db, now: now) }
    }

    /// Keeps the session id; the version before goes to Recently deleted as "edited".
    func applyWorkoutUpdate(_ sessionId: String, _ c: WorkoutChanges, _ db: Database, now: Date, timeZone: TimeZone = .current) throws {
        guard var stored = try StoredWorkout.load(sessionId, db) else { return }
        try WorkoutTrash.delete(sessionId, by: "assistant", reason: "edited", db, now: now)
        var s = stored.session
        if let v = c.started_at.flatMap(HistoryImport.date) { s.startedAt = v; s.localDate = LocalCalendar(timeZone: timeZone).day(v) }
        if let v = c.ended_at.flatMap(HistoryImport.date) { s.endedAt = v }
        if let v = c.name { s.name = v.isEmpty ? nil : v }
        if let v = c.gym_id { s.gymId = v.isEmpty ? nil : v }
        if let v = c.session_rpe { s.sessionRpe = v }
        if let v = c.notes { s.notes = v.isEmpty ? nil : v }
        stored.session = s
        if let list = c.exercises {
            stored.exercises = []; stored.sets = []
            for (p, e) in list.enumerated() {
                let row = SessionExercise(sessionId: sessionId, position: p, exerciseId: e.exercise_id, substitutedFor: e.substituted_for)
                stored.exercises.append(row)
                for (k, set) in e.sets.enumerated() {
                    stored.sets.append(SetLog(sessionExerciseId: row.id, position: k, isWarmup: set.warmup == true, loadKg: set.load_kg,
                                              reps: set.reps, timeS: set.time_s, distanceM: set.distance_m, rpe: set.rpe,
                                              completedAt: s.endedAt ?? s.startedAt))
                }
            }
        }
        if let list = c.cardio {
            stored.cardio = list.enumerated().map { k, c in
                CardioLog(sessionId: sessionId, position: k, modality: c.modality, indoor: c.indoor, durationS: c.duration_s,
                          distanceM: c.distance_m, avgHr: c.avg_hr, maxHr: c.max_hr, avgPowerW: c.avg_power_w,
                          inclinePct: c.incline_pct, rpe: c.rpe, resistance: c.resistance, climbs: c.climbs)
            }
        }
        try stored.insert(db)
    }

    func applySettings(_ c: SettingsChange, _ db: Database) throws {
        if let u = c.units {
            var units = try AppDatabase.setting(db, .units, as: Units.self) ?? .metric
            if let v = u.load { units.load = v }
            if let v = u.body_weight { units.body_weight = v }
            if let v = u.distance { units.distance = v }
            if let v = u.swim_distance { units.swim_distance = v }
            try AppDatabase.setSetting(db, .units, units)
        }
        if let p = c.profile {
            var profile = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
            if let v = p.experience { profile.experience = v }
            if let v = p.birth_year { profile.birth_year = v }
            if let v = p.sex { profile.sex = v }
            if let v = p.height_cm { profile.height_cm = v }
            if let v = p.training_age_years { profile.training_age_years = v }
            if let v = p.cardio_experience { profile.cardio_experience = v }
            try AppDatabase.setSetting(db, .profile, profile)
        }
        if let g = c.goals {
            var goals = try AppDatabase.setting(db, .goals, as: Goals.self) ?? Goals()
            if let v = g.primary { goals.primary = v }
            if let v = g.secondary { goals.secondary = v }
            if let v = g.focus_muscles { goals.focus_muscles = v }
            if let v = g.notes { goals.notes = v.isEmpty ? nil : v }
            try AppDatabase.setSetting(db, .goals, goals)
        }
        if let sc = c.schedule {
            var schedule = try AppDatabase.setting(db, .schedule, as: SchedulePrefs.self) ?? SchedulePrefs()
            if let v = sc.target_sessions_per_week { schedule.target_sessions_per_week = v }
            if let v = sc.preferred_days { schedule.preferred_days = v }
            if let v = sc.session_minutes { schedule.session_minutes = v }
            try AppDatabase.setSetting(db, .schedule, schedule)
        }
    }

    func applyConstraint(_ c: ConstraintChange, _ db: Database) throws {
        if let id = c.remove_id { try ConstraintRecord.deleteOne(db, key: id) }
        if let k = c.constraint {
            try ConstraintRecord(id: k.id, kind: k.kind, description: k.description, muscles: k.muscles ?? [],
                                 exerciseIds: k.exercise_ids ?? [], severity: k.severity, since: k.since, until: k.until).save(db)
        }
    }

    func applyNote(_ c: NoteChange, _ db: Database) throws {
        if let id = c.remove_id { try Note.deleteOne(db, key: id) }
        if let n = c.note { try Note(id: n.id, date: n.date, text: n.text, tags: n.tags ?? []).save(db) }
    }

    func applyBodyMetrics(_ c: BodyMetricsChange, _ db: Database) throws {
        for m in c.metrics {
            let scan = m.type == "body_fat_pct" ? m.scan.flatMap(ScanKind.init(rawValue:)) : nil
            if let scan {
                // A scan replaces that day's scan of the same kind; the day's estimates stay.
                try BodyMetric.filter(Column("type") == m.type && Column("date") == m.date && Column("source") == scan.rawValue).deleteAll(db)
            } else if m.type == "body_fat_pct" {
                // A plain number replaces a typed one; estimates, scans and the scale stay.
                try BodyMetric.filter(Column("type") == m.type && Column("date") == m.date && ["assistant", "user"].contains(Column("source"))).deleteAll(db)
            } else {
                // One value per type and day: a new one replaces the old.
                try BodyMetric.filter(Column("type") == m.type && Column("date") == m.date).deleteAll(db)
            }
            try BodyMetric(id: ULID.make(), type: m.type, date: m.date, value: m.value, source: scan?.rawValue ?? "assistant").insert(db)
        }
        // Measurements from the assistant give a body-fat estimate too (#12).
        for day in Set(c.metrics.filter { ["neck_cm", "waist_cm", "hips_cm"].contains($0.type) }.map(\.date)) {
            try Calories.updateTapeBodyFat(db, on: day)
        }
        for day in Set(c.metrics.filter { $0.type.hasSuffix("_mm") }.map(\.date)) {
            try Calories.updateCaliperBodyFat(db, on: day)
        }
    }

    /// Deletes the values, whatever their source. A tape or caliper value takes that day's
    /// body-fat estimate from it too (worked out again from what's left, if it can be).
    func applyBodyMetricsDelete(_ c: BodyMetricsDelete, _ db: Database) throws {
        for m in c.metrics {
            var rows = BodyMetric.filter(Column("type") == m.type && Column("date") == m.date)
            if let source = m.source { rows = rows.filter(Column("source") == source) }
            try rows.deleteAll(db)
        }
        for day in Set(c.metrics.filter { $0.type.hasSuffix("_cm") || $0.type.hasSuffix("_mm") }.map(\.date)) {
            try Calories.recomputeBodyFat(db, on: day)
        }
    }

    /// Moves or changes values: the entry's value (or the new one) lands on the new day as the
    /// assistant's, replacing that day's value of the type; body fat is worked out again.
    func applyBodyMetricsUpdate(_ c: BodyMetricsUpdate, _ db: Database) throws {
        var days: Set<String> = []
        for ch in c.changes {
            // Body fat: one source at a time (a scan keeps its kind), never Health's.
            var mine = BodyMetric.filter(Column("type") == ch.type && Column("source") != "healthkit")
            if let source = ch.source { mine = mine.filter(Column("source") == source) }
            else if ch.type == "body_fat_pct" { mine = mine.filter(["assistant", "user"].contains(Column("source"))) }
            let old = try mine.filter(Column("date") == ch.date).order(Column("source") == "user").fetchAll(db).last
            guard let value = ch.value ?? old?.value else { continue }
            let day = ch.new_date ?? ch.date
            let source = old.flatMap { ScanKind(rawValue: $0.source)?.rawValue } ?? "assistant"
            try mine.filter(Column("date") == ch.date).deleteAll(db)
            try mine.filter(Column("date") == day).deleteAll(db)
            try BodyMetric(id: ULID.make(), type: ch.type, date: day, value: value, source: source).insert(db)
            if ch.type.hasSuffix("_cm") || ch.type.hasSuffix("_mm") { days.formUnion([ch.date, day]) }
        }
        for d in days { try Calories.recomputeBodyFat(db, on: d) }
    }

    func applyProgramResponse(_ programId: String, accept: Bool, _ db: Database) throws {
        if accept {
            try db.execute(sql: "UPDATE plan SET status = 'replaced' WHERE kind = 'program' AND status = 'active' AND id != ?", arguments: [programId])
            try db.execute(sql: "UPDATE plan SET status = 'active' WHERE id = ? AND kind = 'program'", arguments: [programId])
        } else {
            try db.execute(sql: "UPDATE plan SET status = 'skipped' WHERE id = ? AND kind = 'program'", arguments: [programId])
        }
    }
}

// MARK: Full history for the assistant

/// One workout as the assistant sees it (loads kg, distances m).
public struct WorkoutRecord: Codable, Sendable, Equatable {
    public struct Exercise: Codable, Sendable, Equatable {
        public var exercise_id: String
        public var substituted_for: String?
        public var sets: [HistoryImport.Set]
    }
    public var session_id: String
    public var external_id: String?
    public var source: String
    public var started_at: String
    public var ended_at: String?
    public var local_date: String
    public var name: String?
    public var gym_id: String?
    public var plan_id: String?
    public var session_rpe: Double?
    public var notes: String?
    public var paused_s: Int?
    /// Active calories: measured by a wearable, else the app's estimate (1.2).
    public var active_kcal: Int?
    public var active_kcal_measured: Bool?
    public var exercises: [Exercise]
    public var cardio: [HistoryImport.Cardio]

    init(_ w: StoredWorkout, includeNotes: Bool, kcal: Calories.Estimate? = nil) {
        active_kcal = kcal.map { Int($0.total.rounded()) }
        active_kcal_measured = kcal?.isMeasured == true ? true : nil
        let s = w.session
        session_id = s.id; external_id = s.externalId; source = s.source
        started_at = HistoryImport.iso(s.startedAt); ended_at = s.endedAt.map(HistoryImport.iso); local_date = s.localDate
        name = s.name; gym_id = s.gymId; plan_id = s.planId; session_rpe = s.sessionRpe
        notes = includeNotes ? s.notes : nil; paused_s = s.pausedS
        let setsBy = Dictionary(grouping: w.sets, by: \.sessionExerciseId)
        exercises = w.exercises.map { e in
            Exercise(exercise_id: e.exerciseId, substituted_for: e.substitutedFor,
                     sets: (setsBy[e.id] ?? []).sorted { $0.position < $1.position }.map {
                         .init(reps: $0.reps, load_kg: $0.loadKg, time_s: $0.timeS, distance_m: $0.distanceM, rpe: $0.rpe,
                               warmup: $0.isWarmup ? true : nil)
                     })
        }
        cardio = w.cardio.map {
            .init(modality: $0.modality, indoor: $0.indoor, duration_s: max(1, $0.durationS), distance_m: $0.distanceM,
                  avg_hr: $0.avgHr, max_hr: $0.maxHr, avg_power_w: $0.avgPowerW, incline_pct: $0.inclinePct, rpe: $0.rpe,
                  resistance: $0.resistance, climbs: $0.climbs)
        }
    }
}

public struct HistoryDoc: Codable, Sendable, Equatable {
    public struct Deleted: Codable, Sendable, Equatable {
        public var trash_id: String
        public var reason: String
        public var deleted_at: String
        public var deleted_by: String
        public var workout: WorkoutRecord
    }
    /// One body value as stored (kg, cm, mm, %, bpm, ms, hours), for the assistant to read,
    /// fix and delete. Only when body data is shared.
    public struct BodyEntry: Codable, Sendable, Equatable {
        public var type: String
        public var date: String
        public var value: Double
        public var source: String?
        /// Body fat: the value after the latest scan's correction (BodyFat.swift).
        public var corrected: Double? = nil
    }
    public var schema_version = "1.2"
    public var as_of: String
    public var workouts: [WorkoutRecord]
    public var recently_deleted: [Deleted]
    public var body_metrics: [BodyEntry]? = nil

    public static func build(_ app: AppDatabase, now: Date = .now, timeZone: TimeZone = .current) throws -> HistoryDoc {
        try app.writer.read { db in
            let sharing = try AppDatabase.setting(db, .sharing, as: Sharing.self) ?? Sharing()
            let notes = sharing.notes
            let sessions = try WorkoutSession.order(Column("started_at")).fetchAll(db)
            let exercises = Dictionary(grouping: try SessionExercise.order(Column("position")).fetchAll(db), by: \.sessionId)
            let sets = Dictionary(grouping: try SetLog.fetchAll(db), by: \.sessionExerciseId)
            let cardio = Dictionary(grouping: try CardioLog.order(Column("position")).fetchAll(db), by: \.sessionId)
            let kcal = try Calories.all(db)
            let workouts = sessions.map { s in
                let ex = exercises[s.id] ?? []
                return WorkoutRecord(StoredWorkout(session: s, exercises: ex, sets: ex.flatMap { sets[$0.id] ?? [] }, cardio: cardio[s.id] ?? []),
                                     includeNotes: notes, kcal: kcal[s.id])
            }
            let trash = try WorkoutTrash.list(db).map {
                Deleted(trash_id: $0.id, reason: $0.reason, deleted_at: HistoryImport.iso($0.deletedAt), deleted_by: $0.deletedBy,
                        workout: WorkoutRecord($0.payload, includeNotes: notes))
            }
            var body: [BodyEntry]?
            if sharing.body {
                let rows = try BodyMetric.order(Column("date").desc).fetchAll(db)
                let fat = BodyFat(rows: rows)
                body = rows.map { r in
                    var e = BodyEntry(type: r.type, date: r.date, value: r.value, source: r.source)
                    if r.type == "body_fat_pct", let m = BodyFatMethod.of(source: r.source),
                       let c = fat.correct(m, measured: r.value, on: r.date).corrected {
                        e.corrected = (c * 10).rounded() / 10
                    }
                    return e
                }
            }
            return HistoryDoc(as_of: LocalCalendar(timeZone: timeZone).timestamp(now), workouts: workouts, recently_deleted: trash, body_metrics: body)
        }
    }
}
