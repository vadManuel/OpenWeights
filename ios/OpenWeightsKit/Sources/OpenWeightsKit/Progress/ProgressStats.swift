import Foundation
import GRDB

/// The Progress tab: consistency, strength trends and weekly sets per muscle, all from the
/// sessions on the phone. Loads are kg; the screens convert.
public enum ProgressRange: String, CaseIterable, Sendable, Identifiable {
    case threeMonths, year, all
    public var id: String { rawValue }
    public var label: String { switch self { case .threeMonths: "3 months"; case .year: "12 months"; case .all: "All" } }

    /// First day included, or nil for everything.
    public func start(today: String, calendar: LocalCalendar) -> String? {
        switch self {
        case .threeMonths: calendar.adding(days: -91, to: today)
        case .year: calendar.adding(days: -364, to: today)
        case .all: nil
        }
    }
}

public struct ProgressStats: Sendable {
    public struct Week: Sendable, Equatable, Identifiable {
        public var id: String { start }
        public var start: String
        public var workouts: Int
        /// Active calories that week (measured, else estimated).
        public var kcal: Double = 0
    }

    public struct Consistency: Sendable, Equatable {
        public var weeks: [Week]
        public var averagePerWeek: Double
        /// Weeks in a row with at least one workout, up to this week (or last, if this
        /// week has none yet).
        public var streak: Int
        /// Active calories a week over the last 12 full weeks (nil when no workout has any).
        public var kcalAverage: Double? = nil
    }

    /// One workout's best set for a lift, as an estimated 1-rep max.
    public struct Point: Sendable, Equatable, Identifiable {
        public var id: String { day }
        public var day: String
        public var e1rmKg: Double
        /// The set it came from.
        public var loadKg: Double
        public var reps: Int
        /// Points more than 3 weeks apart start a new segment: the trend restarts and the
        /// chart doesn't draw a line across the break.
        public var segment = 0
    }

    public struct Lift: Sendable, Equatable, Identifiable {
        public var id: String { exerciseId }
        public var exerciseId: String
        public var name: String
        public var points: [Point]
        /// The best of the last 3 workouts at each point (same count as `points`), the
        /// same "current" the app uses to suggest loads. Restarts after a break.
        public var trend: [Double]
        public var workouts: Int
        /// The best estimate before the range, so a record means a record of all time.
        public var bestBeforeKg: Double? = nil
        /// Workouts in the range the user left out: drawn apart, counted nowhere.
        public var leftOut: [Point] = []
        public var currentKg: Double { trend.last ?? 0 }
        /// The latest workout set the highest estimate ever (not just in the range).
        public var latestIsBest: Bool {
            guard let last = points.last?.e1rmKg else { return false }
            let earlier = (points.dropLast().map(\.e1rmKg) + [bestBeforeKg].compactMap { $0 }).max()
            return earlier.map { last > $0 + 0.01 } ?? false
        }
        /// Trend now minus trend at the start of the range.
        public var changeKg: Double { (trend.last ?? 0) - (trend.first ?? 0) }
    }

    public struct Best: Sendable, Equatable {
        public var loadKg: Double
        public var reps: Int
        public var day: String
    }

    /// The longest hold at the load of the most recent hold (a hold at a lighter load isn't a record).
    public struct HoldBest: Sendable, Equatable {
        public var seconds: Int
        public var loadKg: Double?
        public var day: String
    }

    public struct LiftDetail: Sendable, Equatable {
        public var lift: Lift
        public var heaviest: Best?
        public var bestE1rm: Point?
        public var recent: [RecentSession]
        public var longestHold: HoldBest? = nil
    }

    public struct RecentSession: Sendable, Equatable, Identifiable {
        public var id: String { sessionId }
        public var sessionId: String
        public var day: String
        public var sets: [SetLog]
        public var bestE1rmKg: Double?
        /// Left out of the trend, bests and suggested loads.
        public var leftOut = false
    }

    public struct MuscleSets: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public var name: String
        /// The last 7 days.
        public var thisWeek: Double
        /// Weekly average of the 4 weeks before that.
        public var average: Double
    }

    /// Muscle groups shown, from the catalog's muscles.
    public static let groups: [(name: String, muscles: Set<String>)] = [
        ("Back", ["lats", "upper_back", "traps", "lower_back"]),
        ("Chest", ["chest"]),
        ("Shoulders", ["front_delts", "side_delts", "rear_delts"]),
        ("Arms", ["biceps", "triceps", "forearms"]),
        ("Legs", ["quads", "hamstrings", "glutes", "adductors", "abductors", "calves"]),
        ("Core", ["abs", "obliques"]),
    ]

    let db: AppDatabase
    let catalog: Catalog
    let calendar: LocalCalendar

    public init(db: AppDatabase, catalog: Catalog = .shared, timeZone: TimeZone = .current) {
        self.db = db; self.catalog = catalog; calendar = LocalCalendar(timeZone: timeZone)
    }

    // MARK: Consistency

    public func consistency(_ range: ProgressRange, today: String) throws -> Consistency {
        let (days, kcalByDay) = try db.writer.read { db -> ([String], [String: Double]) in
            let days = try String.fetchAll(db, sql: "SELECT local_date FROM session ORDER BY local_date")
            let from = range.start(today: today, calendar: calendar) ?? "0000-00-00"
            let rows = try Row.fetchAll(db, sql: "SELECT id, local_date FROM session WHERE local_date >= ?", arguments: [from])
            let dayOf = Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as String, $0["local_date"] as String) })
            var kcal: [String: Double] = [:]
            for (id, e) in try Calories.all(db, ids: Array(dayOf.keys)) { if let d = dayOf[id] { kcal[d, default: 0] += e.total } }
            return (days, kcal)
        }
        let thisWeek = calendar.weekStart(today)
        // From the range's start, or the first workout if that's later (a new user's 12
        // months shouldn't average over weeks before they started).
        let first = max(range.start(today: today, calendar: calendar) ?? "", days.first ?? today)
        var counts: [String: Int] = [:]
        for d in days where d >= first && d <= today { counts[calendar.weekStart(d), default: 0] += 1 }
        var kcal: [String: Double] = [:]
        for (d, k) in kcalByDay where d >= first && d <= today { kcal[calendar.weekStart(d), default: 0] += k }
        var weeks: [Week] = []
        var w = calendar.weekStart(first)
        while w <= thisWeek {
            weeks.append(Week(start: w, workouts: counts[w] ?? 0, kcal: kcal[w] ?? 0))
            w = calendar.adding(days: 7, to: w)
        }
        let total = weeks.reduce(0) { $0 + $1.workouts }
        // The current week is still going: average over full weeks unless it's the only one.
        let full = weeks.count > 1 ? weeks.count - 1 + (counts[thisWeek] ?? 0 > 0 ? 1 : 0) : 1
        var streak = 0
        var allWeeks: Set<String> = []
        for d in days where d <= today { allWeeks.insert(calendar.weekStart(d)) }
        var k = allWeeks.contains(thisWeek) ? thisWeek : calendar.adding(days: -7, to: thisWeek)
        while allWeeks.contains(k) { streak += 1; k = calendar.adding(days: -7, to: k) }
        // Calories a week: the last 12 full weeks (this week too when it's the only one).
        let recent = weeks.count > 1 ? Array(weeks.dropLast().suffix(12)) : weeks
        let kcalAverage = kcal.isEmpty ? nil : recent.reduce(0) { $0 + $1.kcal } / Double(max(1, recent.count))
        return Consistency(weeks: weeks, averagePerWeek: Double(total) / Double(max(1, full)), streak: streak, kcalAverage: kcalAverage)
    }

    // MARK: Strength

    /// Lifts with an estimated 1RM in the range, most-trained first.
    public func lifts(_ range: ProgressRange, today: String, limit: Int? = nil) throws -> [Lift] {
        let from = range.start(today: today, calendar: calendar) ?? "0000-00-00"
        let rows = try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.exercise_id AS ex, s.local_date AS day, l.load_kg AS load, l.reps AS reps, l.rpe AS rpe,
                       \(TrendExclusion.counts) AS counts
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE l.is_warmup = 0 AND l.load_kg > 0 AND l.reps > 0 AND s.local_date >= ? AND s.local_date <= ?
                ORDER BY s.local_date
                """, arguments: [from, today])
        }
        var best: [String: [String: Point]] = [:]
        var out: [String: [String: Point]] = [:]
        for r in rows {
            let load: Double = r["load"], reps: Int = r["reps"]
            guard let e = TrainingMath.e1rm(load: load, reps: reps, rpe: r["rpe"]) else { continue }
            let ex: String = r["ex"], day: String = r["day"], counts: Bool = r["counts"]
            let point = Point(day: day, e1rmKg: e, loadKg: load, reps: reps)
            if counts {
                if (best[ex]?[day]?.e1rmKg ?? 0) < e { best[ex, default: [:]][day] = point }
            } else if (out[ex]?[day]?.e1rmKg ?? 0) < e { out[ex, default: [:]][day] = point }
        }
        let names = try exerciseNames()
        // The best before the range, per exercise (same e1RM rule: the logged effort counts).
        var before: [String: Double] = [:]
        for r in try db.writer.read({ db in
            try Row.fetchAll(db, sql: """
                SELECT e.exercise_id AS ex, l.load_kg AS load, l.reps AS reps, l.rpe AS rpe
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE l.is_warmup = 0 AND l.load_kg > 0 AND l.reps > 0 AND s.local_date < ? AND \(TrendExclusion.counts)
                """, arguments: [from])
        }) {
            let load: Double = r["load"], reps: Int = r["reps"], ex: String = r["ex"]
            if let e = TrainingMath.e1rm(load: load, reps: reps, rpe: r["rpe"]), e > before[ex] ?? 0 { before[ex] = e }
        }
        var lifts = best.compactMap { ex, byDay -> Lift? in
            guard catalog.exercise(ex).map({ $0.measure == .loadReps }) ?? true else { return nil }
            let points = segmented(byDay.values.sorted { $0.day < $1.day })
            return Lift(exerciseId: ex, name: names(ex), points: points, trend: Self.trend(points), workouts: points.count, bestBeforeKg: before[ex],
                        leftOut: (out[ex] ?? [:]).values.sorted { $0.day < $1.day })
        }
        lifts.sort { $0.workouts != $1.workouts ? $0.workouts > $1.workouts : $0.name < $1.name }
        return limit.map { Array(lifts.prefix($0)) } ?? lifts
    }

    public func detail(_ exerciseId: String, range: ProgressRange, today: String) throws -> LiftDetail? {
        guard let lift = try lifts(range, today: today).first(where: { $0.exerciseId == exerciseId }) else { return nil }
        let heaviest = lift.points.max { ($0.loadKg, $0.reps) < ($1.loadKg, $1.reps) }
        let recent = try db.writer.read { db -> [RecentSession] in
            let leftOut = try TrendExclusion.keys(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.id AS eid, s.id AS sid, s.local_date AS day FROM session_exercise e JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? ORDER BY s.started_at DESC LIMIT 5
                """, arguments: [exerciseId])
            return try rows.map { r in
                let sets = try SetLog.filter(Column("session_exercise_id") == (r["eid"] as String) && Column("is_warmup") == false)
                    .order(Column("position")).fetchAll(db)
                let best = sets.compactMap { s in s.loadKg.flatMap { l in s.reps.flatMap { TrainingMath.e1rm(load: l, reps: $0, rpe: s.rpe) } } }.max()
                let sid: String = r["sid"]
                return RecentSession(sessionId: sid, day: r["day"], sets: sets, bestE1rmKg: best,
                                     leftOut: leftOut.contains(TrendExclusion.key(sid, exerciseId)))
            }
        }
        return LiftDetail(lift: lift,
                          heaviest: heaviest.map { Best(loadKg: $0.loadKg, reps: $0.reps, day: $0.day) },
                          bestE1rm: lift.points.max { $0.e1rmKg < $1.e1rmKg }, recent: recent,
                          longestHold: try longestHold(exerciseId))
    }

    /// Hold sets (seconds, no reps) of an exercise: the longest at the latest hold's load.
    public func longestHold(_ exerciseId: String) throws -> HoldBest? {
        try db.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.time_s AS t, l.load_kg AS kg, s.local_date AS day FROM set_log l
                JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND l.reps IS NULL AND l.time_s IS NOT NULL AND l.is_warmup = 0
                ORDER BY s.started_at DESC
                """, arguments: [exerciseId])
            guard let latest = rows.first else { return nil }
            let load: Double? = latest["kg"]
            let same = rows.filter { r in
                let kg: Double? = r["kg"]
                return abs((kg ?? 0) - (load ?? 0)) < 0.05
            }
            guard let best = same.max(by: { ($0["t"] as Int) < ($1["t"] as Int) }) else { return nil }
            return HoldBest(seconds: best["t"], loadKg: load, day: best["day"])
        }
    }

    static let breakDays = 21

    func segmented(_ points: [Point]) -> [Point] {
        var out = points
        for i in out.indices.dropFirst() {
            let gap = calendar.days(from: out[i - 1].day, to: out[i].day)
            out[i].segment = out[i - 1].segment + (gap > Self.breakDays ? 1 : 0)
        }
        return out
    }

    /// Best of up to the last 3 points of the same segment: it doesn't lag behind a rising
    /// lift, one bad day doesn't sink it, and after a break it starts from where the user is
    /// now, not from before the break.
    static func trend(_ points: [Point]) -> [Double] {
        points.indices.map { i in
            var best = 0.0
            var k = i
            while k >= 0, k > i - 3, points[k].segment == points[i].segment { best = max(best, points[k].e1rmKg); k -= 1 }
            return best
        }
    }

    // MARK: Volume

    /// Work sets per muscle group in the last 7 days, against the weekly average of the 28
    /// days before. A set counts 1 for a group holding one of its main muscles, else ½ for
    /// a helper. Warm-ups don't count.
    public func muscleSets(today: String) throws -> [MuscleSets] {
        let thisWeek = calendar.adding(days: -6, to: today)
        let from = calendar.adding(days: -28, to: thisWeek)
        let rows = try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.exercise_id AS ex, s.local_date AS day, COUNT(*) AS n
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE l.is_warmup = 0 AND s.local_date >= ? AND s.local_date <= ?
                GROUP BY e.exercise_id, s.local_date
                """, arguments: [from, today])
        }
        let muscles = try exerciseMuscles()
        var now = [String: Double](), before = [String: Double]()
        for r in rows {
            let ex: String = r["ex"], day: String = r["day"], n = Double(r["n"] as Int)
            guard let m = muscles(ex) else { continue }
            for g in Self.groups {
                let weight = !g.muscles.isDisjoint(with: m.primary) ? 1.0 : !g.muscles.isDisjoint(with: m.secondary) ? 0.5 : 0
                guard weight > 0 else { continue }
                if day >= thisWeek { now[g.name, default: 0] += n * weight } else { before[g.name, default: 0] += n * weight }
            }
        }
        // Average over the weeks there's history for (up to 4), so a new user isn't divided by 4.
        let first = try db.writer.read { try String.fetchOne($0, sql: "SELECT MIN(local_date) FROM session") } ?? thisWeek
        let days = (calendar.date(thisWeek).flatMap { t in calendar.date(max(first, from)).map { t.timeIntervalSince($0) / 86_400 } }) ?? 28
        let weeks = min(4, max(1, (days / 7).rounded(.down)))
        return Self.groups.map { MuscleSets(name: $0.name, thisWeek: now[$0.name] ?? 0, average: (before[$0.name] ?? 0) / weeks) }
    }

    public struct GroupDetail: Sendable, Equatable {
        public struct Muscle: Sendable, Equatable, Identifiable {
            public var id: String
            public var name: String
            public var thisWeek: Double
            public var average: Double
        }
        /// A lift that counted this week: its work sets and which of the group's muscles it hit.
        public struct Counted: Sendable, Equatable, Identifiable {
            public var id: String { exerciseId }
            public var exerciseId: String
            public var name: String
            public var sets: Int
            public var main: [String]
            public var helpers: [String]
        }
        public var group: MuscleSets
        /// Most trained this week first; muscles with no sets in five weeks at the end.
        public var muscles: [Muscle]
        public var counted: [Counted]
    }

    /// One group's muscles, counted the same way as the group (1 per set for a main muscle,
    /// ½ for a helper), and the lifts that made up this week's sets.
    public func groupDetail(_ name: String, today: String) throws -> GroupDetail? {
        guard let group = Self.groups.first(where: { $0.name == name }),
              let total = try muscleSets(today: today).first(where: { $0.name == name }) else { return nil }
        let thisWeek = calendar.adding(days: -6, to: today)
        let from = calendar.adding(days: -28, to: thisWeek)
        let rows = try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.exercise_id AS ex, s.local_date AS day, COUNT(*) AS n
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE l.is_warmup = 0 AND s.local_date >= ? AND s.local_date <= ?
                GROUP BY e.exercise_id, s.local_date
                """, arguments: [from, today])
        }
        let muscles = try exerciseMuscles()
        let names = try exerciseNames()
        var now = [String: Double](), before = [String: Double](), counted = [String: Int]()
        for r in rows {
            let ex: String = r["ex"], day: String = r["day"], n = Double(r["n"] as Int)
            guard let m = muscles(ex) else { continue }
            var hit = false
            for muscle in group.muscles {
                let weight = m.primary.contains(muscle) ? 1.0 : m.secondary.contains(muscle) ? 0.5 : 0
                guard weight > 0 else { continue }
                hit = true
                if day >= thisWeek { now[muscle, default: 0] += n * weight } else { before[muscle, default: 0] += n * weight }
            }
            if hit, day >= thisWeek { counted[ex, default: 0] += Int(n) }
        }
        let first = try db.writer.read { try String.fetchOne($0, sql: "SELECT MIN(local_date) FROM session") } ?? thisWeek
        let days = (calendar.date(thisWeek).flatMap { t in calendar.date(max(first, from)).map { t.timeIntervalSince($0) / 86_400 } }) ?? 28
        let weeks = min(4, max(1, (days / 7).rounded(.down)))
        let label = { (id: String) in self.catalog.vocab.muscle_groups.first { $0.id == id }?.label ?? id.replacingOccurrences(of: "_", with: " ").capitalized }
        let list = group.muscles.map { GroupDetail.Muscle(id: $0, name: label($0), thisWeek: now[$0] ?? 0, average: (before[$0] ?? 0) / weeks) }
            .sorted { ($0.thisWeek, $0.average, $1.name) > ($1.thisWeek, $1.average, $0.name) }
        let lifts = counted.compactMap { ex, sets -> GroupDetail.Counted? in
            guard let m = muscles(ex) else { return nil }
            return .init(exerciseId: ex, name: names(ex), sets: sets,
                         main: group.muscles.filter { m.primary.contains($0) }.map(label),
                         helpers: group.muscles.filter { !m.primary.contains($0) && m.secondary.contains($0) }.map(label))
        }
        .sorted { ($0.sets, $1.name) > ($1.sets, $0.name) }
        return GroupDetail(group: total, muscles: list, counted: lifts)
    }

    // MARK: Names

    func exerciseNames() throws -> (String) -> String {
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0.name) }) }
        return { id in catalog.exercise(id)?.name ?? custom[id] ?? id }
    }

    func exerciseMuscles() throws -> (String) -> (primary: Set<String>, secondary: Set<String>)? {
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        return { id in
            if let e = catalog.exercise(id) { return (Set(e.primary_muscles), Set(e.secondary_muscles)) }
            if let c = custom[id] { return (Set(c.primaryMuscles), Set(c.secondaryMuscles)) }
            return nil
        }
    }
}
