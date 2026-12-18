import Foundation
import GRDB

// Apple Health, the parts that don't need HealthKit: what a Health workout becomes here,
// which OpenWeights workouts go to Health, and keeping the two in step after deletes and
// edits. The app reads and writes HealthKit and hands this plain values.

/// What the user chose for Apple Health.
public struct HealthSettings: Codable, Sendable, Equatable {
    /// The user went through iOS's permission sheet (apps can't see what was allowed to read).
    public var connected: Bool
    public var saveWorkouts: Bool
    /// Kinds of workout brought in from Health, by cardio modality ("other": yoga, HIIT…).
    /// Missing: the default, everything but walks (an Apple Watch logs most walks).
    public var kinds: [String: Bool]
    /// The "what came in" sheet after the first read was shown.
    public var firstReadShown: Bool

    public init(connected: Bool = false, saveWorkouts: Bool = true, kinds: [String: Bool] = [:], firstReadShown: Bool = false) {
        self.connected = connected; self.saveWorkouts = saveWorkouts; self.kinds = kinds; self.firstReadShown = firstReadShown
    }

    public func brings(_ modality: String) -> Bool { kinds[modality] ?? (modality != "walk") }
}

/// When Health was last read. Not in backups: after a restore everything is read again.
public struct HealthReadState: Codable, Sendable, Equatable {
    public var workoutsReadAt: Date?
    public var metricsReadAt: Date?
    /// Every workout read again for its calories, once, after they started being read.
    public var caloriesReadAt: Date?
    public init(workoutsReadAt: Date? = nil, metricsReadAt: Date? = nil, caloriesReadAt: Date? = nil) {
        self.workoutsReadAt = workoutsReadAt; self.metricsReadAt = metricsReadAt; self.caloriesReadAt = caloriesReadAt
    }
}

/// A workout from Apple Health, as the app read it.
public struct HealthWorkout: Sendable, Equatable {
    public var id: String          // the HKWorkout's UUID
    public var start: Date
    public var end: Date
    /// Cardio modality ("run", "bike", "walk"…, "other"), or nil for strength training.
    public var modality: String?
    public var name: String        // "Run", "Ride", "Yoga"
    public var sourceName: String  // "Apple Watch", "Fitbod"
    public var indoor: Bool?
    public var distanceM: Double?
    public var avgHr: Double?
    public var maxHr: Double?
    public var elevationGainM: Double?
    /// Active energy the workout recorded (kcal).
    public var activeKcal: Double?

    public init(id: String, start: Date, end: Date, modality: String?, name: String, sourceName: String,
                indoor: Bool? = nil, distanceM: Double? = nil, avgHr: Double? = nil, maxHr: Double? = nil, elevationGainM: Double? = nil,
                activeKcal: Double? = nil) {
        self.id = id; self.start = start; self.end = end; self.modality = modality; self.name = name; self.sourceName = sourceName
        self.indoor = indoor; self.distanceM = distanceM; self.avgHr = avgHr; self.maxHr = maxHr; self.elevationGainM = elevationGainM
        self.activeKcal = activeKcal
    }

    /// Calories counted as measured: only with heart rate, so a wearable was on (an app's own
    /// guess without one is just another estimate).
    public var measuredKcal: Double? {
        guard let k = activeKcal, k > 0, k < 10_000, avgHr != nil else { return nil }
        return k
    }
}

/// One value per day from Health (weight, resting HR…), in canonical units.
public struct HealthSample: Sendable, Equatable {
    public var type: String // weight_kg | body_fat_pct | resting_hr | hrv_ms | sleep_hours | vo2max
    public var date: String // YYYY-MM-DD
    public var value: Double
    public init(type: String, date: String, value: Double) { self.type = type; self.date = date; self.value = value }
}

/// An OpenWeights workout to save to Health.
public struct HealthWorkoutToSave: Sendable, Equatable {
    public var sessionId: String
    public var start: Date
    public var end: Date
    /// nil: strength training. "stretch": a stretch session (Flexibility). Else the modality of
    /// its only kind of cardio.
    public var modality: String?
    public var indoor: Bool?
    public var distanceM: Double?
    public var name: String?
}

public enum HealthSync {
    /// A Health workout this close to an imported one's start (or end) is the same workout.
    public static let matchWindow: TimeInterval = 15 * 60
    /// Days of resting HR, HRV, sleep and VO₂ max read the first time.
    public static let recentDays = 365

    public struct ReadResult: Sendable, Equatable {
        /// Imported workouts that got their start and end from Health.
        public var timed = 0
        public var added = 0
        public var removed = 0
        /// Health workouts that could come in, by modality, whether that kind is on or off.
        public var available: [String: Int] = [:]
        public init() {}

        /// Totals over the batches of a long read.
        public mutating func add(_ r: ReadResult) {
            timed += r.timed; added += r.added; removed += r.removed
            available.merge(r.available, uniquingKeysWith: +)
        }
    }

    // MARK: Reading

    /// Applies Health workouts that start in `window` (start included, end not; nil: all of
    /// Health). Workouts deleted in Health leave History if they started in the window.
    @discardableResult
    public static func apply(_ workouts: [HealthWorkout], window: DateInterval?, settings: HealthSettings,
                             _ db: Database, timeZone: TimeZone) throws -> ReadResult {
        var result = ReadResult()
        let cal = LocalCalendar(timeZone: timeZone)
        let hidden = Set(try String.fetchAll(db, sql: "SELECT id FROM health_hidden"))
        var linked = Set(try String.fetchAll(db, sql: "SELECT health_id FROM session WHERE health_id IS NOT NULL"))

        // Deleted in Health. An empty read proves nothing (read access may be off).
        if !workouts.isEmpty {
            let present = Set(workouts.map(\.id))
            var gone = WorkoutSession.filter(Column("source") == "healthkit")
            if let window { gone = gone.filter(Column("started_at") >= window.start && Column("started_at") < window.end) }
            for s in try gone.fetchAll(db) where !present.contains(s.healthId ?? "") {
                try s.delete(db)
                linked.remove(s.healthId ?? "")
                result.removed += 1
            }
        }

        for w in workouts.sorted(by: { $0.start < $1.start }) where !hidden.contains(w.id) {
            if linked.contains(w.id) {
                if let m = w.modality { result.available[m, default: 0] += 1 }
                // Read before calories were: they come in now. Never onto the app's own copy.
                try db.execute(sql: """
                    UPDATE session SET measured_kcal = ?, measured_kcal_source = ?
                    WHERE health_id = ? AND source != 'app' AND measured_kcal IS NOT ?
                    """, arguments: [w.measuredKcal, w.measuredKcal == nil ? nil : w.sourceName, w.id, w.measuredKcal])
                continue
            }
            if try fillTimes(of: w, db, cal: cal) {
                linked.insert(w.id); result.timed += 1; continue
            }
            if var s = try overlappedWorkout(w, db) {
                // The same session, e.g. the Watch running while sets were logged here: its
                // calories are this workout's.
                if let k = w.measuredKcal, s.measuredKcal != k {
                    s.measuredKcal = k; s.measuredKcalSource = w.sourceName
                    try s.update(db)
                }
                continue
            }
            // Strength from another app (Fitbod, Strong…) only times imports: its sets aren't in Health.
            guard let modality = w.modality else { continue }
            result.available[modality, default: 0] += 1
            guard settings.brings(modality) else { continue }
            // Two apps saving the same ride (Strava and Wahoo, Strava and the Watch): one is enough.
            if try duplicatesHealthWorkout(w, modality: modality, db) { continue }
            try add(w, modality: modality, db, cal: cal)
            linked.insert(w.id)
            result.added += 1
        }
        return result
    }

    /// The imported workout with no end time that starts (or ends) within the window of this
    /// one gets its times. Workouts recorded here are never changed.
    static func fillTimes(of w: HealthWorkout, _ db: Database, cal: LocalCalendar) throws -> Bool {
        let near = try WorkoutSession
            .filter(Column("source") == "import" && Column("ended_at") == nil && Column("health_id") == nil)
            .filter(Column("started_at") >= w.start.addingTimeInterval(-matchWindow) && Column("started_at") <= w.end.addingTimeInterval(matchWindow))
            .fetchAll(db)
        func gap(_ s: WorkoutSession) -> TimeInterval {
            min(abs(s.startedAt.timeIntervalSince(w.start)), abs(s.startedAt.timeIntervalSince(w.end)))
        }
        guard var s = near.filter({ gap($0) <= matchWindow }).min(by: { gap($0) < gap($1) }) else { return false }
        s.startedAt = w.start
        s.endedAt = w.end
        s.localDate = cal.day(w.start)
        s.healthId = w.id
        s.healthSource = w.sourceName
        s.measuredKcal = w.measuredKcal
        s.measuredKcalSource = w.measuredKcal == nil ? nil : w.sourceName
        try s.update(db)
        return true
    }

    /// A workout here (not from Health) covering at least half of this one: the same session,
    /// e.g. an Apple Watch strength workout running while the user logged sets here. The one
    /// that overlaps most.
    static func overlappedWorkout(_ w: HealthWorkout, _ db: Database) throws -> WorkoutSession? {
        let length = max(60, w.end.timeIntervalSince(w.start))
        let candidates = try WorkoutSession
            .filter(Column("source") != "healthkit")
            .filter(Column("started_at") <= w.end && Column("started_at") >= w.start.addingTimeInterval(-6 * 3600))
            .fetchAll(db)
        func overlap(_ s: WorkoutSession) -> TimeInterval {
            let end = s.endedAt ?? s.startedAt.addingTimeInterval(3600)
            return min(end, w.end).timeIntervalSince(max(s.startedAt, w.start))
        }
        return candidates.filter { overlap($0) >= length / 2 }.max { overlap($0) < overlap($1) }
    }

    /// Two workouts of the same kind overlapping by at least half of the shorter one.
    static func same(_ a: (start: Date, end: Date), _ b: (start: Date, end: Date)) -> Bool {
        let shorter = max(60, min(a.end.timeIntervalSince(a.start), b.end.timeIntervalSince(b.start)))
        return min(a.end, b.end).timeIntervalSince(max(a.start, b.start)) >= shorter / 2
    }

    /// A workout already brought in from Health, of the same kind, covering this one.
    static func duplicatesHealthWorkout(_ w: HealthWorkout, modality: String, _ db: Database) throws -> Bool {
        let rows = try Row.fetchAll(db, sql: """
            SELECT s.started_at AS start, s.ended_at AS end FROM session s JOIN cardio_log c ON c.session_id = s.id
            WHERE s.source = 'healthkit' AND c.modality = ? AND s.started_at <= ? AND s.started_at >= ?
            """, arguments: [modality, w.end, w.start.addingTimeInterval(-24 * 3600)])
        return rows.contains { r in
            let start: Date = r["start"]
            return same((start, (r["end"] as Date?) ?? start), (w.start, w.end))
        }
    }

    /// Removes Health workouts that came in twice before the check above existed, keeping the
    /// one with the most in it (distance, heart rate). Returns how many went.
    @discardableResult
    public static func removeDuplicates(_ db: Database) throws -> Int {
        struct W { var id: String; var start: Date; var end: Date; var modality: String; var richness: Int }
        let rows = try Row.fetchAll(db, sql: """
            SELECT s.id, s.started_at AS start, s.ended_at AS end, c.modality,
                   (c.distance_m IS NOT NULL) + (c.avg_hr IS NOT NULL) AS richness
            FROM session s JOIN cardio_log c ON c.session_id = s.id
            WHERE s.source = 'healthkit' ORDER BY s.started_at
            """)
        let list = rows.map { r -> W in
            let start: Date = r["start"]
            return W(id: r["id"], start: start, end: (r["end"] as Date?) ?? start, modality: r["modality"], richness: r["richness"])
        }
        var gone: Set<String> = []
        for (i, a) in list.enumerated() where !gone.contains(a.id) {
            var j = i + 1
            while j < list.count, list[j].start <= a.end {
                let b = list[j]
                if !gone.contains(b.id), b.modality == a.modality, same((a.start, a.end), (b.start, b.end)) {
                    // Keep the richer one; on a tie, the one that came in first.
                    if b.richness > a.richness { gone.insert(a.id); break } else { gone.insert(b.id) }
                }
                j += 1
            }
        }
        for id in gone { try db.execute(sql: "DELETE FROM session WHERE id = ?", arguments: [id]) }
        return gone.count
    }

    static func add(_ w: HealthWorkout, modality: String, _ db: Database, cal: LocalCalendar) throws {
        let session = WorkoutSession(startedAt: w.start, endedAt: w.end, localDate: cal.day(w.start), name: w.name,
                                     source: "healthkit", externalId: "healthkit:\(w.id)", healthId: w.id, healthSource: w.sourceName,
                                     measuredKcal: w.measuredKcal, measuredKcalSource: w.measuredKcal == nil ? nil : w.sourceName)
        try session.insert(db)
        try CardioLog(sessionId: session.id, modality: modality, indoor: w.indoor,
                      durationS: max(0, Int(w.end.timeIntervalSince(w.start).rounded())), distanceM: w.distanceM,
                      avgHr: w.avgHr, maxHr: w.maxHr, elevationGainM: w.elevationGainM).insert(db)
    }

    /// Turning a kind off takes the ones already brought in out of History (they stay in Health).
    /// Turning it on needs a full read, which the app does next.
    public static func setKind(_ modality: String, on: Bool, settings: inout HealthSettings, _ db: Database) throws {
        settings.kinds[modality] = on
        guard !on else { return }
        try db.execute(sql: """
            DELETE FROM session WHERE source = 'healthkit'
              AND id IN (SELECT session_id FROM cardio_log WHERE modality = ?)
            """, arguments: [modality])
    }

    /// Keeps one value per type and day from Health. A value typed here (or from the
    /// assistant) on the same day wins. Body fat from Health (a smart scale) stays beside the
    /// day's tape and caliper estimates and scans: it's one more reading.
    @discardableResult
    public static func apply(_ samples: [HealthSample], _ db: Database) throws -> Int {
        var n = 0
        let apart = ["healthkit", "tape", "caliper"] + ScanKind.sources
        for s in samples {
            let ignored = s.type == "body_fat_pct" ? apart : ["healthkit"]
            let other = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM body_metric WHERE type = ? AND date = ? AND source NOT IN (\(ignored.map { "'\($0)'" }.joined(separator: ", ")))",
                                         arguments: [s.type, s.date]) ?? 0
            if other > 0 {
                try db.execute(sql: "DELETE FROM body_metric WHERE type = ? AND date = ? AND source = 'healthkit'", arguments: [s.type, s.date])
                continue
            }
            try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, ?, ?, ?, 'healthkit')",
                           arguments: [ULID.make(), s.type, s.date, s.value])
            n += 1
        }
        return n
    }

    // MARK: Saving

    /// Workouts recorded here that aren't in Health yet. Imports and Health's own never go back.
    public static func toSave(_ db: Database) throws -> [HealthWorkoutToSave] {
        let sessions = try WorkoutSession
            .filter(Column("source") == "app" && Column("health_id") == nil && Column("ended_at") != nil)
            .order(Column("started_at")).fetchAll(db)
        return try sessions.compactMap { s in
            guard let end = s.endedAt, end > s.startedAt else { return nil }
            let exercises = try String.fetchAll(db, sql: "SELECT exercise_id FROM session_exercise WHERE session_id = ?", arguments: [s.id])
            let lifts = exercises.count
            let cardio = try CardioLog.filter(Column("session_id") == s.id).fetchAll(db)
            guard lifts > 0 || !cardio.isEmpty else { return nil }
            let kinds = Set(cardio.map(\.modality))
            if Stretching.isStretchSession(exerciseIds: exercises, hasCardio: !cardio.isEmpty) {
                return HealthWorkoutToSave(sessionId: s.id, start: s.startedAt, end: end, modality: "stretch", name: s.name)
            }
            let modality = lifts == 0 && kinds.count == 1 ? kinds.first : nil
            let meters = modality == nil ? nil : cardio.compactMap(\.distanceM).reduce(0, +)
            return HealthWorkoutToSave(sessionId: s.id, start: s.startedAt, end: end, modality: modality,
                                       indoor: modality == nil ? nil : cardio.first?.indoor,
                                       distanceM: meters.flatMap { $0 > 0 ? $0 : nil }, name: s.name)
        }
    }

    public static func markSaved(_ sessionId: String, healthId: String, _ db: Database) throws {
        try db.execute(sql: "UPDATE session SET health_id = ? WHERE id = ? AND health_id IS NULL", arguments: [healthId, sessionId])
    }

    /// After deletes, edits and restores (by the user or the assistant): which saved copies to
    /// remove from Health. Edited and restored workouts lose their link and are saved again;
    /// deleted Health and imported workouts aren't read again.
    public static func reconcile(_ db: Database, now: Date) throws -> [String] {
        var hidden = Set(try String.fetchAll(db, sql: "SELECT id FROM health_hidden"))
        func hide(_ id: String, _ reason: String) throws {
            try db.execute(sql: "INSERT OR IGNORE INTO health_hidden (id, reason, at) VALUES (?, ?, ?)", arguments: [id, reason, now])
            hidden.insert(id)
        }
        var live: [String: WorkoutSession] = [:]
        for s in try WorkoutSession.filter(Column("health_id") != nil).fetchAll(db) { live[s.healthId!] = s }
        var remove: [String] = []
        for entry in try WorkoutTrash.list(db) {
            let old = entry.payload.session
            guard let h = old.healthId, !hidden.contains(h) else { continue }
            if old.source == "app" {
                // Deleted: the copy goes. Edited: it's replaced (the live version is saved again).
                if entry.reason == "deleted", live[h] != nil { continue }
                remove.append(h)
                try hide(h, "removed")
            } else if live[h] == nil {
                try hide(h, "deleted")
            }
        }
        // Restored, or the version kept after an edit: link to a removed copy → save again.
        for (h, s) in live where hidden.contains(h) {
            if s.source == "app" {
                try db.execute(sql: "UPDATE session SET health_id = NULL WHERE id = ?", arguments: [s.id])
            } else {
                try db.execute(sql: "DELETE FROM health_hidden WHERE id = ?", arguments: [h])
            }
        }
        return remove
    }
}
