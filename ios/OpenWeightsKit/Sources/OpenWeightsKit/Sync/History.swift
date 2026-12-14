import Foundation
import GRDB

/// Past workouts: what `import_history` sends the phone, and the `history` part of an
/// export. Mirrors `HistoryImport` in server/src/plan.ts. Loads are kg, distances meters.
public struct HistoryImport: Codable, Sendable, Equatable {
    public struct Set: Codable, Sendable, Equatable {
        public var reps: Int?
        public var load_kg: Double?
        public var time_s: Int?
        public var distance_m: Double?
        public var rpe: Double?
        public var warmup: Bool?
    }

    public struct Exercise: Codable, Sendable, Equatable {
        public var exercise_id: String
        public var sets: [Set]
    }

    public struct Cardio: Codable, Sendable, Equatable {
        public var modality: String
        public var indoor: Bool?
        public var duration_s: Int
        public var distance_m: Double?
        public var avg_hr: Double?
        public var max_hr: Double?
        public var avg_power_w: Double?
        public var incline_pct: Double?
        public var rpe: Double?
        public var resistance: Double? = nil
        public var climbs: [Climb]? = nil
    }

    public struct Session: Codable, Sendable, Equatable {
        public var external_id: String
        public var started_at: String // ISO 8601 with offset
        public var ended_at: String?
        public var name: String?
        public var notes: String?
        public var session_rpe: Double?
        public var exercises: [Exercise]?
        public var cardio: [Cardio]?
    }

    public var source: String
    public var sessions: [Session]
    public var new_exercises: [NewExercise]?
    /// Corrections: each session replaces the imported one with the same external id.
    public var replace: Bool?
}

extension HistoryImport {
    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Saves the sessions the phone doesn't have yet (by external id), or with `replace`,
    /// swaps imported sessions for the corrected ones. Returns how many were written.
    @discardableResult
    func apply(_ db: Database, timeZone: TimeZone, now: Date) throws -> Int {
        try NewExercise.save(new_exercises ?? [], db, now: now)
        let cal = LocalCalendar(timeZone: timeZone)
        var added = 0
        for s in sessions {
            guard let start = Self.date(s.started_at) else { continue }
            let externalId = s.external_id
            let existing = WorkoutSession.filter(Column("external_id") == externalId)
            if try existing.fetchCount(db) > 0 {
                guard replace == true else { continue }
                // Only imported sessions: one logged in the app is never overwritten. Sets and
                // cardio go with the session (ON DELETE CASCADE).
                try existing.filter(Column("source") == "import").deleteAll(db)
                if try existing.fetchCount(db) > 0 { continue }
            }
            let session = WorkoutSession(startedAt: start, endedAt: s.ended_at.flatMap(Self.date), localDate: cal.day(start),
                                         name: s.name, sessionRpe: s.session_rpe, notes: s.notes,
                                         source: "import", externalId: externalId)
            try session.insert(db)
            for (p, e) in (s.exercises ?? []).enumerated() {
                let row = SessionExercise(sessionId: session.id, position: p, exerciseId: e.exercise_id)
                try row.insert(db)
                for (k, set) in e.sets.enumerated() {
                    try SetLog(sessionExerciseId: row.id, position: k, isWarmup: set.warmup == true, loadKg: set.load_kg,
                               reps: set.reps, timeS: set.time_s, distanceM: set.distance_m, rpe: set.rpe,
                               completedAt: session.endedAt ?? start).insert(db)
                }
            }
            for (k, c) in (s.cardio ?? []).enumerated() {
                try CardioLog(sessionId: session.id, position: k, modality: c.modality, indoor: c.indoor, durationS: c.duration_s,
                              distanceM: c.distance_m, avgHr: c.avg_hr, maxHr: c.max_hr, avgPowerW: c.avg_power_w,
                              inclinePct: c.incline_pct, rpe: c.rpe, resistance: c.resistance, climbs: c.climbs).insert(db)
            }
            added += 1
        }
        return added
    }
}

extension NewExercise {
    /// Keeps exercises the assistant defined (in a plan, program or import) so the app can
    /// name and log them. Existing ids are left alone.
    static func save(_ list: [NewExercise], _ db: Database, now: Date) throws {
        for n in list where try CustomExercise.fetchOne(db, key: n.id) == nil {
            try CustomExercise(id: n.id, name: n.name, pattern: n.pattern, measure: n.measure, primaryMuscles: n.primary_muscles,
                               secondaryMuscles: n.secondary_muscles ?? [], equipment: n.equipment,
                               equipmentAlternatives: n.equipment_alternatives ?? [], instructions: n.instructions,
                               addedBy: "assistant", createdAt: now).insert(db)
        }
    }

    init(_ c: CustomExercise) {
        self.init(id: c.id, name: c.name, pattern: c.pattern, measure: c.measure, primary_muscles: c.primaryMuscles,
                  secondary_muscles: c.secondaryMuscles, equipment: c.equipment, equipment_alternatives: c.equipmentAlternatives,
                  instructions: c.instructions)
    }
}

// MARK: Export

/// Everything the app keeps, as one JSON file, plus a CSV of every set.
///
/// The JSON's `history` is in `import_history`'s shape, so an export can be imported again
/// (on a new phone, via the assistant). `tables` holds every table as stored, for anything
/// else. The account (its secret connector token) is left out.
public enum DataExport {
    public static let format = "openweights-export"
    public static let version = 1
    static let skippedTables: Swift.Set<String> = ["setting", "applied_item", "grdb_migrations", "sqlite_sequence"]
    static let skippedSettings: Swift.Set<String> = ["account"]

    /// `deviceSettings` are kept outside the database (the App color lives in the App Group so the
    /// widgets can read it); they join `settings` under their own keys.
    public static func json(_ db: AppDatabase, appVersion: String, deviceSettings: [String: JSONValue] = [:], now: Date = .now) throws -> Data {
        try db.writer.read { db in
            var root: [String: JSONValue] = [
                "format": .string(format),
                "version": .number(Double(version)),
                "exported_at": .string(HistoryImport.iso(now)),
                "app_version": .string(appVersion),
            ]
            // Settings (units, profile, goals, schedule, gyms by day, sharing, …), minus the account.
            var settings: [String: JSONValue] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT key, value FROM setting ORDER BY key") {
                let key: String = row["key"]
                guard !skippedSettings.contains(key) else { continue }
                let text: String = row["value"]
                settings[key] = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .string(text)
            }
            settings.merge(deviceSettings) { stored, _ in stored }
            root["settings"] = .object(settings)
            root["history"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(history(db)))
            var tables: [String: JSONValue] = [:]
            let names = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
            for name in names where !skippedTables.contains(name) {
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM \"\(name)\"")
                tables[name] = .array(rows.map { row in
                    .object(Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, value(row[$0] as DatabaseValue)) }))
                })
            }
            root["tables"] = .object(tables)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try enc.encode(JSONValue.object(root))
        }
    }

    /// Every logged session in `import_history`'s shape.
    static func history(_ db: Database) throws -> HistoryImport {
        let custom = try CustomExercise.fetchAll(db)
        var sessions: [HistoryImport.Session] = []
        for s in try WorkoutSession.order(Column("started_at")).fetchAll(db) {
            let exercises = try SessionExercise.filter(Column("session_id") == s.id).order(Column("position")).fetchAll(db).map { e in
                HistoryImport.Exercise(exercise_id: e.exerciseId, sets: try SetLog.filter(Column("session_exercise_id") == e.id)
                    .order(Column("position")).fetchAll(db).map {
                        .init(reps: $0.reps, load_kg: $0.loadKg, time_s: $0.timeS, distance_m: $0.distanceM, rpe: $0.rpe,
                              warmup: $0.isWarmup ? true : nil)
                    })
            }
            let cardio = try CardioLog.filter(Column("session_id") == s.id).order(Column("position")).fetchAll(db).map {
                HistoryImport.Cardio(modality: $0.modality, indoor: $0.indoor, duration_s: max(1, $0.durationS), distance_m: $0.distanceM,
                                     avg_hr: $0.avgHr, max_hr: $0.maxHr, avg_power_w: $0.avgPowerW, incline_pct: $0.inclinePct, rpe: $0.rpe,
                                     resistance: $0.resistance, climbs: $0.climbs)
            }
            sessions.append(.init(external_id: s.externalId ?? "openweights:\(s.id)", started_at: HistoryImport.iso(s.startedAt),
                                  ended_at: s.endedAt.map(HistoryImport.iso), name: s.name, notes: s.notes, session_rpe: s.sessionRpe,
                                  exercises: exercises.isEmpty ? nil : exercises, cardio: cardio.isEmpty ? nil : cardio))
        }
        return HistoryImport(source: "openweights", sessions: sessions, new_exercises: custom.isEmpty ? nil : custom.map(NewExercise.init))
    }

    /// One row per set (and per cardio block), in the user's units.
    public static func csv(_ db: AppDatabase, units: Units, catalog: Catalog = .shared, timeZone: TimeZone = .current) throws -> String {
        try db.writer.read { db in
            let custom = Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0.name) })
            let gyms = Dictionary(uniqueKeysWithValues: try Gym.fetchAll(db).map { ($0.id, $0.name) })
            let unit = units.load.rawValue
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
            var lines = ["Date,Workout,Gym,Exercise,Exercise ID,Set,Warm-up,Weight (\(unit)),Reps,Duration (s),Distance (m),RPE,Session RPE"]
            for s in try WorkoutSession.order(Column("started_at")).fetchAll(db) {
                let head = [f.string(from: s.startedAt), s.name ?? "", s.gymId.flatMap { gyms[$0] } ?? ""]
                let rpe = s.sessionRpe.map { TrainingMath.number($0) } ?? ""
                for e in try SessionExercise.filter(Column("session_id") == s.id).order(Column("position")).fetchAll(db) {
                    let name = catalog.exercise(e.exerciseId)?.name ?? custom[e.exerciseId] ?? e.exerciseId
                    for (k, l) in try SetLog.filter(Column("session_exercise_id") == e.id).order(Column("position")).fetchAll(db).enumerated() {
                        lines.append(row(head + [name, e.exerciseId, "\(k + 1)", l.isWarmup ? "yes" : "",
                                                 l.loadKg.map { TrainingMath.number(units.load(fromKg: $0), places: 2) } ?? "",
                                                 l.reps.map(String.init) ?? "", l.timeS.map(String.init) ?? "",
                                                 l.distanceM.map { TrainingMath.number($0, places: 1) } ?? "",
                                                 l.rpe.map { TrainingMath.number($0) } ?? "", rpe]))
                    }
                }
                for c in try CardioLog.filter(Column("session_id") == s.id).order(Column("position")).fetchAll(db) {
                    lines.append(row(head + [c.modality, "cardio:\(c.modality)", "1", "", "", "", "\(c.durationS)",
                                             c.distanceM.map { TrainingMath.number($0, places: 1) } ?? "",
                                             c.rpe.map { TrainingMath.number($0) } ?? "", rpe]))
                }
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    static func row(_ fields: [String]) -> String {
        fields.map { f in f.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"\(f.replacingOccurrences(of: "\"", with: "\"\""))\"" : f }
            .joined(separator: ",")
    }

    /// A stored value as JSON; text that holds JSON (settings, payloads, lists) is unpacked.
    static func value(_ v: DatabaseValue) -> JSONValue {
        switch v.storage {
        case .null: return .null
        case .int64(let i): return .number(Double(i))
        case .double(let d): return .number(d)
        case .string(let s):
            if let first = s.first, first == "{" || first == "[", let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) {
                return parsed
            }
            return .string(s)
        case .blob(let b): return .string(b.base64EncodedString())
        }
    }
}
