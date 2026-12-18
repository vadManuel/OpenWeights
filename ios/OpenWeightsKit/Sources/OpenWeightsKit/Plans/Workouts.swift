import Foundation
import GRDB

/// A workout being logged. Built from a planned session (or empty), edited by the UI,
/// then saved by `Workouts.finish`. Loads and distances here are in the user's units.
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
        /// Passed over in guided mode: not logged, and not offered again.
        public var skipped: Bool?
        /// Holds a round already done as the exercise this one replaced in a superset, so
        /// rounds still line up. Always skipped; never shown, logged or counted.
        public var standIn: Bool?
        /// Done as a timed hold instead of reps (exercises the catalog marks `hold`). The
        /// other mode's value is kept, so switching back restores it.
        public var hold: Bool?

        public init(kind: String? = nil, targetReps: Reps? = nil, targetTimeS: Int? = nil, targetDistanceM: Double? = nil,
                    targetRpe: Double? = nil, suggestedLoad: Double? = nil) {
            self.kind = kind; self.targetReps = targetReps; self.targetTimeS = targetTimeS
            self.targetDistanceM = targetDistanceM; self.targetRpe = targetRpe; self.suggestedLoad = suggestedLoad
            load = suggestedLoad; reps = targetReps?.low; timeS = targetTimeS; distanceM = targetDistanceM
        }

        /// Switches between reps and a hold. Never converts one into the other: the set takes
        /// that mode's target (the plan's, else `fallback`), and keeps the old value for later.
        public mutating func setHold(_ on: Bool, fallbackSeconds: Int = 30, fallbackReps: Int = 10) {
            hold = on ? true : nil
            if on, timeS == nil { timeS = targetTimeS ?? fallbackSeconds }
            if !on, reps == nil { reps = targetReps?.low ?? fallbackReps }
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
        /// "superset" or "circuit" for grouped items; nil for straight sets.
        public var groupKind: String?
        /// Grouped items: rest between exercises within a round (0 = go straight to the next).
        public var restBetweenS: Int?
        /// Grouped items: rest after a full round.
        public var roundRestS: Int?
        public var sets: [PlannedSet]
        /// No history for an RPE target: work up to the target effort and the app learns from it.
        public var calibrate: Bool
        /// The most recent time this exercise was logged, e.g. "Dec 7 · 275x5@8, 275x5@8".
        public var lastTime: String?
        /// What the load is made of at this gym (for the plate breakdown).
        public var implement: LoadResolver.Implement?
        /// One side at a time (the plan's per_side, or the catalog's unilateral flag): timed
        /// sets cue "switch sides" halfway.
        public var perSide: Bool? = nil
        /// "warmup" or "cooldown": part of an optional round. Nil for the main workout.
        public var phase: String? = nil
        /// The plan's alternates for this exercise, offered first when swapping.
        public var alternates: [String]? = nil
        /// Sets can switch between reps and a timed hold (catalog `hold`).
        public var canHold: Bool? = nil
        /// The most recent hold sets of this exercise, "Dec 7 · 10x45s, 10x45s" (holdable exercises).
        public var lastHold: String? = nil
        /// Which bar: "barbell", "ez_bar", "trap_bar" or "smith_machine" (drawn differently).
        public var barKind: String? = nil
        /// Bodyweight with assistance: loads are the help, stored negative (−40 = 40 lb of help).
        public var assisted: Bool? = nil
        /// The weight isn't set from effort: the plan gave fixed weights (rehab, tests) or double
        /// progression (reps decide), so "how many more could you have done?" isn't asked.
        public var fixedLoad: Bool? = nil
        /// A stretch (catalog pattern mobility): one-side holds run left, a switch, then right;
        /// a session of only stretches is a stretch session.
        public var stretch: Bool? = nil

        /// Holds of a one-side stretch: each side for the set's time, with a switch between.
        public var twoSides: Bool { stretch == true && perSide == true }

        /// "How many more could you have done?" after every working exercise done in reps
        /// (owner, Dec 18: skipping some looked broken): weighted, bodyweight and assisted, fixed
        /// weights too. Where the app sets the weight from it, the answer moves the next weight;
        /// elsewhere it's kept for the history and the assistant. Not for holds, timed or
        /// distance moves, warm-ups or cool-downs.
        public var asksEffort: Bool {
            guard phase == nil, stretch != true, sets.contains(where: { $0.done && $0.hold != true }) else { return false }
            return measure == .loadReps || measure == .bodyweight
        }

        /// How one set is measured: a hold set of a rep exercise is measured in seconds.
        public func measure(of set: PlannedSet) -> Measure { set.hold == true ? measure.asHold : measure }

        /// Changes set `j`. A new load, reps, time or distance also goes down to the sets below
        /// it that aren't logged or skipped yet, are in the same mode (reps or hold), and still
        /// had this set's old value, so lighter back-off sets keep theirs. Sets above it never change.
        public mutating func update(set j: Int, to new: PlannedSet) {
            guard sets.indices.contains(j) else { return }
            let old = sets[j]
            sets[j] = new
            // Ticking a set fills its blanks from the plan: that's not an edit to pass on.
            guard old.done == new.done, old.hold == new.hold else { return }
            for k in sets.indices where k > j {
                let s = sets[k]
                guard !s.done, s.skipped != true, s.standIn != true, s.hold == new.hold else { continue }
                if new.load != old.load {
                    if s.load == old.load { sets[k].load = new.load }
                    // A set planned at another weight (a back-off, a heavier top set) moves by the
                    // same amount, and never past zero: help stays help, added weight stays added.
                    else if let o = old.load, let n = new.load, let l = s.load {
                        sets[k].load = l >= 0 ? max(0, l + n - o) : min(0, l + n - o)
                    }
                }
                if new.reps != old.reps, s.reps == old.reps { sets[k].reps = new.reps }
                if new.timeS != old.timeS, s.timeS == old.timeS { sets[k].timeS = new.timeS }
                if new.distanceM != old.distanceM, s.distanceM == old.distanceM { sets[k].distanceM = new.distanceM }
            }
        }

        /// "Last" for the mode this set is in.
        public func last(for set: PlannedSet) -> String? { set.hold == true ? lastHold : lastTime }
    }

    /// A cardio block: planned from a session's segments, or added during the workout.
    public struct CardioItem: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var modality: String
        public var indoor: Bool?
        /// The planned segments in words: "5 min Z1 · 4 × (1 min Z4 / 90 s Z2)".
        public var plan: String?
        // What actually happened (distance in the unit `CardioUnits.unit` gives):
        public var done = false
        public var minutes: Double?
        public var distance: Double?
        public var avgHr: Double?
        /// Treadmill incline, %: pre-filled from the plan, logged for treadmill walks, runs, hikes.
        public var incline: Double?
        /// The plan's segments had different inclines: `incline` is their time-weighted average.
        public var inclineVaries: Bool?
        /// The machine's level or damper (see `resistanceName`): pre-filled from the plan.
        public var resistance: Double?
        /// Climbing: the grades climbed, with tries and sends. Optional.
        public var climbs: [Climb]?
        public var rpe: Double?
        /// Passed over in guided mode.
        public var skipped: Bool?
        /// The plan's segments, for guided intervals.
        public var segments: [Segment]?
        /// Grows on its own after sessions that went well: asks "how did it feel?" when logged.
        public var autoProgress: Bool?
        /// "warmup" or "cooldown" (optional round), and the block's place in the session.
        public var phase: String?
        public var block: Int?

        public init(modality: String, indoor: Bool? = nil, plan: String? = nil, minutes: Double? = nil) {
            self.modality = modality; self.indoor = indoor; self.plan = plan; self.minutes = minutes
        }
    }

    public var planId: String?
    public var name: String
    public var gymId: String?
    public var startedAt: Date
    public var intent: String?
    public var items: [Item]
    /// Only stretches and no cardio: a stretch session (not a workout day, no effort question,
    /// no score), saved to Apple Health as Flexibility.
    public var isStretch: Bool { cardio.isEmpty && !items.isEmpty && items.allSatisfy { $0.stretch == true } }
    private var cardioItems: [CardioItem]? // optional on disk: drafts saved before cardio existed still load
    /// When the current rest period ends, if one is running.
    public var restEndsAt: Date?
    /// Where guided mode is, if it has been started (see Guided.swift).
    public var guide: GuideState?

    public init(planId: String?, name: String, gymId: String?, startedAt: Date, intent: String?, items: [Item], cardio: [CardioItem] = []) {
        self.planId = planId; self.name = name; self.gymId = gymId; self.startedAt = startedAt; self.intent = intent
        self.items = items; cardioItems = cardio
    }

    public var cardio: [CardioItem] {
        get { cardioItems ?? [] }
        set { cardioItems = newValue }
    }

    /// Item indices as shown: consecutive items of one superset/circuit together, others alone.
    public var displayGroups: [[Int]] {
        var out: [[Int]] = []
        for (i, item) in items.enumerated() {
            if item.groupKind != nil, let last = out.last?.last, items[last].group == item.group, items[last].groupKind != nil {
                out[out.count - 1].append(i)
            } else {
                out.append([i])
            }
        }
        return out
    }

    /// How long to rest after set `set` of item `item` is done. Within a superset or
    /// circuit, it's the short transition until the round is complete, then the round rest.
    /// The rest an exercise's menu shows and sets (#36): between its sets, or for a superset or
    /// circuit, between rounds.
    public func restSetting(item i: Int) -> Int? {
        guard items.indices.contains(i) else { return nil }
        return isGrouped(i) ? (items[i].roundRestS ?? items[i].restS) : items[i].restS
    }

    /// Sets that rest for the rest of the workout; a superset's moves all take the round rest.
    /// Guided mode uses it from the next rest on.
    public mutating func setRest(_ seconds: Int, item i: Int) {
        guard items.indices.contains(i) else { return }
        let s = max(0, seconds)
        guard isGrouped(i), let run = displayGroups.first(where: { $0.contains(i) }) else { items[i].restS = s; return }
        for k in run { items[k].roundRestS = s }
    }

    func isGrouped(_ i: Int) -> Bool {
        items[i].groupKind != nil && (displayGroups.first { $0.contains(i) }?.count ?? 1) > 1
    }

    public func restAfter(item i: Int, set j: Int) -> Int? {
        let item = items[i]
        guard item.groupKind != nil, let run = displayGroups.first(where: { $0.contains(i) }), run.count > 1 else {
            return item.restS
        }
        // Skipped moves (and stand-ins for a swap) don't hold the round open.
        let roundDone = run.allSatisfy { k in items[k].sets.count <= j || items[k].sets[j].done || items[k].sets[j].skipped == true }
        if roundDone { return item.roundRestS ?? item.restS }
        return (item.restBetweenS ?? 0) > 0 ? item.restBetweenS : nil
    }

    /// A superset/circuit or single exercise (item indices), or a cardio block.
    public enum Unit: Equatable, Sendable { case group([Int]), cardio(Int) }

    /// Everything in the order it's done: warm-up round, workout, cool-down round, each in
    /// the plan's block order (cardio included). Exercises added during the workout join
    /// the end of the workout, before the cool-down.
    public var units: [Unit] {
        func rank(_ phase: String?) -> Int { phase == "warmup" ? 0 : phase == "cooldown" ? 2 : 1 }
        var keyed: [(Int, Int, Int, Unit)] = []
        for (n, g) in displayGroups.enumerated() { keyed.append((rank(items[g[0]].phase), items[g[0]].group, n, .group(g))) }
        for (k, c) in cardio.enumerated() { keyed.append((rank(c.phase), c.block ?? Int.max, 10_000 + k, .cardio(k))) }
        return keyed.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3)
    }

    /// Only "warmup" and "cooldown" are optional rounds; "main" or nothing is the workout.
    static func optionalPhase(_ p: String?) -> String? { p == "warmup" || p == "cooldown" ? p : nil }

    /// Sets and cardio blocks in the workout itself, not the optional rounds.
    public var mainPlannedCount: Int {
        items.filter { $0.phase == nil }.reduce(0) { $0 + $1.sets.filter { $0.standIn != true }.count } + cardio.filter { $0.phase == nil }.count
    }
    public var mainDoneCount: Int {
        items.filter { $0.phase == nil }.reduce(0) { $0 + $1.sets.filter(\.done).count } + cardio.filter { $0.phase == nil && $0.done }.count
    }

    public var plannedSetCount: Int { items.reduce(0) { $0 + $1.sets.count } }
    public var doneSetCount: Int { items.reduce(0) { $0 + $1.sets.filter(\.done).count } }
    /// Sets and cardio blocks, for plan completion.
    public var plannedCount: Int { plannedSetCount + cardio.count }
    public var doneCount: Int { doneSetCount + cardio.filter(\.done).count }
    /// Weight moved, in the user's units: load × reps over the logged sets with a load (the
    /// same sum as the "Most weight moved" best; help on an assisted set doesn't count).
    public var weightMoved: Double {
        items.reduce(0) { sum, it in
            sum + it.sets.reduce(0) { s, set in
                guard set.done, let l = set.load, l > 0, let r = set.reps, r > 0 else { return s }
                return s + l * Double(r)
            }
        }
    }
}

/// How cardio distance is entered and shown: km/mi for most, meters for rowing and ski
/// erg, m/yd for swimming, nothing for jump rope or climbing.
public enum CardioUnits {
    public static func unit(_ modality: String, _ units: Units) -> (label: String, meters: Double)? {
        switch modality {
        case "row", "ski_erg": return ("m", 1)
        case "swim": return units.swim_distance == .m ? ("m", 1) : ("yd", 0.9144)
        case "jump_rope", "climb": return nil
        default: return units.distance == .km ? ("km", 1000) : ("mi", 1609.344)
        }
    }
}

/// Planned cardio segments in words.
public enum CardioPlanText {
    public static func describe(_ segments: [Segment], unit: String?) -> String {
        segments.map { s in
            if s.kind == "repeat" {
                return "\(s.times ?? 1) × (\((s.segments ?? []).map { one($0, unit) }.joined(separator: " / ")))"
            }
            return one(s, unit)
        }.joined(separator: " · ")
    }

    /// Total planned seconds, if every segment is time-based.
    public static func seconds(_ segments: [Segment]) -> Int? {
        var total = 0
        for s in segments {
            if s.kind == "repeat" {
                guard let inner = seconds(s.segments ?? []) else { return nil }
                total += inner * (s.times ?? 1)
            } else {
                guard let d = s.duration_s else { return nil }
                total += d
            }
        }
        return total
    }

    static func one(_ s: Segment, _ unit: String?) -> String {
        var amount = ""
        if let d = s.duration_s {
            amount = d % 60 == 0 ? "\(d / 60) min" : d < 60 ? "\(d) s" : "\(d / 60):\(String(format: "%02d", d % 60))"
        } else if let dist = s.distance {
            amount = "\(TrainingMath.number(dist, places: 2)) \(unit ?? "")".trimmingCharacters(in: .whitespaces)
        }
        let incline = s.incline_pct.map { "\(TrainingMath.number($0))% incline" }
        guard let t = s.target else { return [amount, incline].compactMap { $0 }.joined(separator: " · ") }
        let target: String? =
            t.zone.map { "Z\($0)" }
            ?? t.zone_range.flatMap { $0.count == 2 ? "Z\($0[0])–\($0[1])" : nil }
            ?? t.pace
            ?? t.power_w.map { "\(TrainingMath.number($0, places: 0)) W" }
            ?? t.rpe.map { "RPE \(TrainingMath.number($0))" }
        return [[amount, target].compactMap { $0 }.joined(separator: " "), incline].compactMap { $0 }.joined(separator: " · ")
    }

    /// The incline a block's segments call for, and whether it changes between them: the
    /// time-weighted average to the nearest 0.5 % (a plain average if any segment is by distance).
    public static func incline(_ segments: [Segment]) -> (Double, varies: Bool)? {
        var parts: [(pct: Double, weight: Double)] = []
        func add(_ s: Segment, times: Int) {
            guard let pct = s.incline_pct else { return }
            parts.append((pct, Double((s.duration_s ?? 1) * times)))
        }
        for s in segments {
            if s.kind == "repeat" { for inner in s.segments ?? [] { add(inner, times: s.times ?? 1) } } else { add(s, times: 1) }
        }
        guard !parts.isEmpty else { return nil }
        let byTime = segments.allSatisfy { $0.kind == "repeat" ? ($0.segments ?? []).allSatisfy { $0.duration_s != nil } : $0.duration_s != nil }
        let weights = parts.map { byTime ? $0.weight : 1 }
        let avg = zip(parts, weights).reduce(0) { $0 + $1.0.pct * $1.1 } / weights.reduce(0, +)
        return ((avg * 2).rounded() / 2, Set(parts.map(\.pct)).count > 1)
    }
}

extension WorkoutDraft.CardioItem {
    /// Walks, runs and hikes can be on a treadmill; only then is there an incline.
    public static let treadmillModalities: Set<String> = ["walk", "run", "hike"]
    public var onTreadmill: Bool { Self.treadmillModalities.contains(modality) && indoor == true }
    /// What gets saved: the incline on a treadmill, 0–40 %; nothing otherwise.
    public var loggedIncline: Double? { onTreadmill ? incline.map { min(40, max(0, $0)) } : nil }

    /// What the machine calls its resistance: "Level" on an elliptical, an indoor bike or a
    /// stair climber, "Damper" on a rower or ski erg; nil where there is none.
    public static func resistanceName(_ modality: String, indoor: Bool?) -> String? {
        switch modality {
        case "elliptical", "stair": "Level"
        case "bike": indoor == true ? "Level" : nil
        case "row", "ski_erg": "Damper"
        default: nil
        }
    }
    public var resistanceName: String? { Self.resistanceName(modality, indoor: indoor) }
    /// What gets saved: the resistance where the machine has one: a level 0–100, a damper 1–10.
    public var loggedResistance: Double? {
        guard let name = resistanceName, let r = resistance else { return nil }
        return name == "Damper" ? min(10, max(1, r)) : min(100, max(0, r))
    }
    /// What gets saved: routes on a climb, only those with a try.
    public var loggedClimbs: [Climb]? {
        guard modality == "climb", let list = climbs?.filter({ $0.tries > 0 }), !list.isEmpty else { return nil }
        return list
    }
}

public struct Workouts: Sendable {
    public let db: AppDatabase
    public let catalog: Catalog
    public let timeZone: TimeZone

    public init(db: AppDatabase, catalog: Catalog = .shared, timeZone: TimeZone = .current) {
        self.db = db; self.catalog = catalog; self.timeZone = timeZone
    }

    public func units() throws -> Units { try db.setting(.units, as: Units.self) ?? .metric }

    /// The best estimated 1RM (kg) logged for the exercise, from working sets: ever, or
    /// before a time. The logged effort counts, as everywhere a "Best" is shown.
    public func bestE1rmKg(_ exerciseId: String, before: Date? = nil) throws -> Double? {
        try db.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.load_kg AS load, l.reps AS reps, l.rpe AS rpe
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND s.started_at < ? AND l.is_warmup = 0 AND \(TrendExclusion.counts)
                  AND l.load_kg IS NOT NULL AND l.load_kg > 0 AND l.reps IS NOT NULL AND l.reps > 0
                """, arguments: [exerciseId, before ?? .distantFuture])
            return rows.compactMap { r -> Double? in
                let load: Double = r["load"], reps: Int = r["reps"]
                return TrainingMath.e1rm(load: load, reps: reps, rpe: r["rpe"])
            }.max()
        }
    }

    /// A lift that beat its all-time best in a workout.
    public struct NewBest: Sendable, Equatable {
        public var exerciseId: String
        public var name: String
        /// The set that did it, in the user's units.
        public var load: Double
        public var reps: Int
        /// How far past the old best, as a fraction (0.04 = 4%).
        public var gain: Double

        public init(exerciseId: String, name: String, load: Double, reps: Int, gain: Double) {
            self.exerciseId = exerciseId; self.name = name; self.load = load; self.reps = reps; self.gain = gain
        }
    }

    /// The lifts in a saved workout whose best set beat every earlier workout's best estimated
    /// 1RM (the same rule as the "Best" mark during rest). A lift never done before has no
    /// record to beat. Warm-ups and assisted sets don't count. Biggest gain first.
    public func newBests(in draft: WorkoutDraft) throws -> [NewBest] {
        let units = try units()
        var out: [String: NewBest] = [:]
        for item in draft.items where item.phase != "warmup" && item.assisted != true {
            var top: (e1rm: Double, load: Double, reps: Int)?
            for s in item.sets where s.done && item.measure(of: s) == .loadReps {
                guard let load = s.load, load > 0, let reps = s.reps,
                      let e = TrainingMath.e1rm(load: units.kg(fromLoad: load), reps: reps, rpe: s.rpe) else { continue }
                if e > (top?.e1rm ?? 0) { top = (e, load, reps) }
            }
            guard let top, let before = try bestE1rmKg(item.exerciseId, before: draft.startedAt), before > 0,
                  top.e1rm > before + 0.01 else { continue }
            let gain = top.e1rm / before - 1
            if let had = out[item.exerciseId], had.gain >= gain { continue }
            out[item.exerciseId] = NewBest(exerciseId: item.exerciseId, name: item.name, load: top.load, reps: top.reps, gain: gain)
        }
        return out.values.sorted { $0.gain > $1.gain }
    }

    /// Best recent estimated 1RM (kg) from the last three sessions with the exercise.
    public func currentE1rmKg(_ exerciseId: String) throws -> Double? {
        try db.writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT s.local_date AS day, l.load_kg AS load, l.reps AS reps, l.rpe AS rpe
                FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND l.is_warmup = 0 AND l.load_kg IS NOT NULL AND l.reps IS NOT NULL
                  AND \(TrendExclusion.counts)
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

    /// The most recent session's working sets for an exercise, e.g. "Dec 7 · 275x5@8, 275x5@8".
    /// `holds`: only hold sets (true) or only rep sets (false), from the latest session that had them.
    /// After a program session: each "auto" cardio block moves on (CardioProgress.next) from
    /// whether it was finished and how it felt. Skipped blocks change nothing.
    static func recordCardioProgress(_ draft: WorkoutDraft, in record: inout PlanRecord, _ db: Database) throws {
        guard let entry = draft.planId?.split(separator: ":", maxSplits: 1).last,
              let i = entry.split(separator: "-").last.flatMap({ Int($0) }),
              case .object(var root) = record.payload, case .object(var program)? = root["program"],
              let plan = record.programPlan, plan.rotation.indices.contains(i - 1) else { return }
        let template = plan.rotation[i - 1]
        var progress = plan.cardio_progress ?? [:]
        for c in draft.cardio where c.autoProgress == true && c.skipped != true {
            guard let block = c.block else { continue }
            let planned = c.segments.flatMap { CardioPlanText.seconds($0) }
            let finished = c.done && (planned.map { Double($0) * 0.9 <= (c.minutes ?? 0) * 60 } ?? true)
            let key = CardioProgress.key(template: template, block: block)
            progress[key] = (progress[key] ?? CardioProgress()).next(completed: finished, feel: CardioFeel(rpe: c.rpe))
        }
        guard progress != (plan.cardio_progress ?? [:]) else { return }
        program["cardio_progress"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder.stable.encode(progress))
        root["program"] = .object(program)
        record.payload = .object(root)
        try record.update(db)
    }

    /// Double progression's weight for an exercise: the heaviest weight of its last session
    /// (since `since`, a program's start), one step heavier on `implement` once at least `sets`
    /// working sets at that weight reached `top` reps. Nil when it hasn't been logged since.
    public func doubleProgressionLoad(_ exerciseId: String, top: Int, sets planned: Int, since: String?,
                                      units: Units, implement: LoadResolver.Implement?) throws -> Double? {
        try db.writer.read { db in
            guard let id = try String.fetchOne(db, sql: """
                SELECT e.id FROM session_exercise e JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND (? IS NULL OR s.local_date >= ?)
                  AND EXISTS (SELECT 1 FROM set_log l WHERE l.session_exercise_id = e.id AND l.is_warmup = 0
                              AND l.load_kg > 0 AND l.reps IS NOT NULL)
                ORDER BY s.started_at DESC LIMIT 1
                """, arguments: [exerciseId, since, since]) else { return nil }
            let logged = try SetLog.filter(Column("session_exercise_id") == id && Column("is_warmup") == false).fetchAll(db)
                .filter { ($0.loadKg ?? 0) > 0 && $0.reps != nil }
            guard let heaviest = logged.compactMap(\.loadKg).max() else { return nil }
            let atWeight = logged.filter { ($0.loadKg ?? 0) >= heaviest - 0.01 }
            let weight = TrainingMath.roundedLoad(units.load(fromKg: heaviest))
            let earned = top > 0 && atWeight.count >= max(1, planned) && atWeight.allSatisfy { ($0.reps ?? 0) >= top }
            return earned ? LoadResolver.nextLoad(after: weight, up: true, implement: implement) : weight
        }
    }

    public func lastTime(_ exerciseId: String, measure: Measure, units: Units, holds: Bool? = nil) throws -> String? {
        try db.writer.read { db in
            let isHold = { (s: SetLog) in !measure.isTimed && s.reps == nil && s.timeS != nil }
            var found: (day: String, sets: [SetLog])?
            for row in try Row.fetchAll(db, sql: """
                SELECT e.id AS id, s.local_date AS day FROM session_exercise e JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? ORDER BY s.started_at DESC LIMIT 20
                """, arguments: [exerciseId]) {
                let all = try SetLog.filter(Column("session_exercise_id") == (row["id"] as String) && Column("is_warmup") == false)
                    .order(Column("position")).fetchAll(db)
                let sets = holds.map { h in all.filter { isHold($0) == h } } ?? all
                if !sets.isEmpty { found = (row["day"], sets); break }
                if holds == nil { break }
            }
            guard let (day, sets) = found else { return nil }
            let text = sets.map {
                TrainingMath.setString(measure: measure, load: $0.loadKg.map { units.load(fromKg: $0) }, reps: $0.reps,
                                       timeS: $0.timeS, distanceM: $0.distanceM, rpe: $0.rpe)
            }.joined(separator: ", ")
            return "\(Self.shortDate(day, timeZone: timeZone)) · \(text)"
        }
    }

    static func shortDate(_ day: String, timeZone: TimeZone) -> String {
        let cal = LocalCalendar(timeZone: timeZone)
        guard let d = cal.date(day) else { return day }
        let f = DateFormatter()
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }

    /// Default rest between sets when the plan doesn't say: longer for heavy compound lifts.
    public static func defaultRestS(measure: Measure, mechanic: String?) -> Int {
        switch measure {
        case .loadReps: return mechanic == "isolation" ? 90 : 150
        case .bodyweight, .loadDistance: return 120
        case .reps, .time: return 60
        case .loadTime: return 90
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
        if let c = custom[id] { return (ExerciseName.plain(c.name), c.measure, nil) }
        if let e = catalog.exercise(id) { return (e.name, e.measure, e) }
        return (id, .loadReps, nil)
    }

    /// Builds the workout for one planned session at a gym (the plan's, or another the user switched to).
    public func draft(plan: PlanRecord?, session: SessionPlan, gym: Gym?, now: Date = .now) throws -> WorkoutDraft {
        let units = try units()
        let resolver = try resolver(units, gym: gym)
        let owned = catalog.owned(gym?.items ?? [])
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        var items: [WorkoutDraft.Item] = []
        var cardio: [WorkoutDraft.CardioItem] = []

        for (g, block) in session.blocks.enumerated() {
            if block.type == "cardio", let modality = block.modality {
                let segments = block.segments ?? []
                var item = WorkoutDraft.CardioItem(modality: modality, indoor: block.indoor,
                                    plan: segments.isEmpty ? nil : CardioPlanText.describe(segments, unit: CardioUnits.unit(modality, units)?.label),
                                    minutes: CardioPlanText.seconds(segments).map { Double($0) / 60 })
                item.segments = segments.isEmpty ? nil : segments
                item.resistance = block.resistance
                if let (incline, varies) = CardioPlanText.incline(segments) {
                    item.incline = incline
                    item.inclineVaries = varies ? true : nil
                }
                item.phase = WorkoutDraft.optionalPhase(block.phase)
                item.block = g
                item.autoProgress = block.progression == "auto" && item.phase == nil ? true : nil
                cardio.append(item)
                continue
            }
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
                // A circuit of N rounds is each exercise's sets, N times.
                let rounds = block.type == "circuit" && (block.format ?? "rounds") == "rounds" ? max(1, block.rounds ?? 1) : 1
                // Assisted by the exercise itself (the machine, a band) or because the plan says so.
                let assisted = i.measure == .bodyweight && (Self.isAssisted(chosen) || p.sets.contains { $0.intensity.assisted == true })
                // Assistance: start from the help used last time (or an estimate); the set screen adjusts it.
                let lastHelp = assisted ? try startingHelp(chosen, gym: gym, units: units, reps: p.sets.first?.reps?.low,
                                                           rpe: p.sets.first?.intensity.rpe, implement: implement, resolver: resolver) : nil
                // Double progression: last time's weight, one step up once every set reached the
                // top of the range. Nothing logged yet (in this program): the plan's start decides.
                let double = p.progression == "double" && i.measure == .loadReps
                    ? try doubleProgressionLoad(chosen, top: p.sets.compactMap(\.reps?.high).max() ?? 0,
                                                sets: p.sets.reduce(0) { $0 + $1.count },
                                                since: plan?.programPlan?.start_date, units: units, implement: implement)
                    : nil
                for group in Array(repeating: p.sets, count: rounds).flatMap({ $0 }) {
                    let target = resolver.target(group.intensity, reps: group.reps, measure: i.measure, e1rmKg: e1rm, topSet: topSet)
                    let load = double ?? (assisted ? (group.intensity.load.map { -abs($0) } ?? lastHelp)
                        : target.map { t in implement.map { resolver.round(t, with: $0) } ?? TrainingMath.roundedLoad(t) })
                    if group.kind == "top", topSet == nil { topSet = load }
                    for _ in 0..<group.count {
                        var set = WorkoutDraft.PlannedSet(kind: group.kind, targetReps: group.reps, targetTimeS: group.time_s,
                                                          targetDistanceM: group.distance_m, targetRpe: group.intensity.rpe, suggestedLoad: load)
                        // Seconds planned for a rep exercise: a hold.
                        if !i.measure.isTimed, group.time_s != nil, group.reps == nil { set.hold = true }
                        sets.append(set)
                    }
                }
                let needsHistory = i.measure == .loadReps && e1rm == nil && p.sets.contains { $0.intensity.rpe != nil && $0.intensity.load == nil }
                let phase = WorkoutDraft.optionalPhase(block.phase)
                // Warm-up and cool-down moves flow one into the next unless the plan says otherwise.
                // Stretches flow one into the next, like warm-up and cool-down moves.
                let isStretch = custom[chosen] == nil && Stretching.isStretch(chosen, catalog: catalog)
                let restS = p.rest_s ?? (phase == nil && !isStretch ? Self.defaultRestS(measure: i.measure, mechanic: i.ex?.mechanic) : 0)
                let grouped = block.type == "superset" || block.type == "circuit"
                // A round's rest: circuits say so; supersets use the longest rest among their exercises.
                let roundRest = block.type == "circuit"
                    ? (block.rest_between_rounds_s ?? 60)
                    : (block.exercises ?? []).compactMap(\.rest_s).max() ?? restS
                items.append(.init(exerciseId: chosen, name: substitutedFor == nil ? ExerciseName.plain(p.name) : i.name, measure: i.measure,
                                   substitutedFor: substitutedFor, cue: p.cue, restS: restS, group: g,
                                   groupKind: grouped ? block.type : nil,
                                   restBetweenS: grouped ? (block.rest_between_s ?? 0) : nil,
                                   roundRestS: grouped ? roundRest : nil,
                                   sets: sets, calibrate: needsHistory,
                                   lastTime: try lastTime(chosen, measure: i.measure, units: units, holds: i.ex?.hold == true ? false : nil), implement: implement,
                                   perSide: (p.per_side ?? i.ex?.unilateral) == true ? true : nil, phase: phase,
                                   alternates: ([p.exercise_id] + (p.alternates ?? [])).filter { $0 != chosen }.nilIfEmpty,
                                   canHold: i.ex?.hold,
                                   lastHold: i.ex?.hold == true ? try lastTime(chosen, measure: i.measure, units: units, holds: true) : nil,
                                   barKind: i.ex.flatMap { resolver.barKind(for: $0, gym: gym) },
                                   assisted: assisted ? true : nil,
                                   fixedLoad: p.progression == "double" || (!assisted && !p.sets.isEmpty && p.sets.allSatisfy { $0.intensity.load != nil && $0.intensity.rpe == nil }) ? true : nil,
                                   stretch: isStretch ? true : nil))
            }
        }
        // Each session of a plan is tracked on its own ("plan:A"), like program sessions, so
        // logging one leaves the others in the plan.
        return WorkoutDraft(planId: plan.map { Self.sessionPlanId(plan: $0.id, ref: session.ref) }, name: session.name, gymId: gym?.id, startedAt: now, intent: session.intent,
                            items: items, cardio: cardio)
    }

    public func emptyDraft(gym: Gym?, now: Date = .now) -> WorkoutDraft {
        WorkoutDraft(planId: nil, name: "Workout", gymId: gym?.id, startedAt: now, intent: nil, items: [])
    }

    /// The id a workout carries for one session of a plan: "plan:A".
    public static func sessionPlanId(plan: String, ref: String) -> String { "\(plan):\(ref)" }

    /// The sessions of a plan already logged, by ref.
    public func loggedSessions(plan id: String) throws -> Set<String> {
        try db.writer.read { db in
            Set(try String.fetchAll(db, sql: "SELECT plan_id FROM session WHERE plan_id LIKE ?", arguments: ["\(id):%"])
                .map { String($0.dropFirst(id.count + 1)) })
        }
    }

    /// A load resolver for a gym, with its saved sled weights.
    public func resolver(_ units: Units, gym: Gym?) throws -> LoadResolver {
        var r = LoadResolver(units: units, catalog: catalog)
        let setups = try db.setups(gymId: gym?.id)
        r.sleds = setups.compactMapValues { $0.sledKg.map { units.load(fromKg: $0) } }
        r.machineChoice = setups.compactMapValues(\.machine)
        return r
    }

    /// Exercises done with help (a counterweight, a band): their loads are the help, stored
    /// negative, whatever the plan says.
    public static func isAssisted(_ exerciseId: String) -> Bool {
        ["assisted_pull_up_machine", "band_assisted_pull_up"].contains(exerciseId)
    }

    /// The assistance last used for an exercise at a gym (machines differ), or at any gym, as a
    /// negative load in the user's units.
    public func lastAssistance(_ exerciseId: String, gymId: String?, anyGym: Bool = false, units: Units) throws -> Double? {
        try db.writer.read { db in
            try Double.fetchOne(db, sql: """
                SELECT l.load_kg FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id
                JOIN session s ON s.id = e.session_id
                WHERE e.exercise_id = ? AND (? OR s.gym_id IS ?) AND l.load_kg < 0 ORDER BY s.started_at DESC, l.position DESC LIMIT 1
                """, arguments: [exerciseId, anyGym, gymId])
        }.map { units.load(fromKg: $0) }
    }

    /// Where an assisted exercise starts: the help last used at this gym, else at any gym. The
    /// machine with no history: body weight minus what the lat pulldown says can be pulled for
    /// these reps, on the machine's steps. Nil when there's nothing to go on (pick it in Adjust).
    public func startingHelp(_ exerciseId: String, gym: Gym?, units: Units, reps: Int?, rpe: Double?,
                             implement: LoadResolver.Implement?, resolver: LoadResolver) throws -> Double? {
        if let h = try lastAssistance(exerciseId, gymId: gym?.id, units: units) ?? lastAssistance(exerciseId, gymId: nil, anyGym: true, units: units) {
            return h
        }
        guard exerciseId == "assisted_pull_up_machine", let reps, reps > 0 else { return nil }
        let bodyKg = try db.writer.read { db in
            try Double.fetchOne(db, sql: "SELECT value FROM body_metric WHERE type = 'weight_kg' ORDER BY date DESC LIMIT 1")
        }
        let pulldowns = ["lat_pulldown", "close_grip_lat_pulldown", "full_range_of_motion_lat_pulldown", "v_bar_pulldown", "underhand_cable_pulldowns"]
        guard let bodyKg, let pull = try pulldowns.compactMap({ try currentE1rmKg($0) }).max() else { return nil }
        let canPull = TrainingMath.load(forE1rm: units.load(fromKg: pull), reps: reps, rpe: rpe ?? 8)
        let help = units.load(fromKg: bodyKg) - canPull
        guard help > 0 else { return nil }
        let rounded = implement.map { resolver.round(help, with: $0) } ?? TrainingMath.roundedLoad(help)
        return rounded > 0 ? -rounded : nil
    }

    public func item(for exerciseId: String, group: Int, gym: Gym?) throws -> WorkoutDraft.Item {
        let units = try units()
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        let i = info(exerciseId, custom: custom)
        let assisted = i.measure == .bodyweight && Self.isAssisted(exerciseId)
        let stretch = custom[exerciseId] == nil && Stretching.isStretch(exerciseId, catalog: catalog)
        let resolver = try resolver(units, gym: gym)
        let implement = i.ex.map { resolver.implement(for: $0, gym: gym) }
        let help = assisted ? try startingHelp(exerciseId, gym: gym, units: units, reps: 8, rpe: nil, implement: implement, resolver: resolver) : nil
        return .init(exerciseId: exerciseId, name: i.name, measure: i.measure,
                     restS: stretch ? 0 : Self.defaultRestS(measure: i.measure, mechanic: i.ex?.mechanic), group: group,
                     sets: [.init(targetReps: i.measure.isTimed ? nil : .exact(8), targetTimeS: i.measure.isTimed ? 30 : nil, suggestedLoad: help)],
                     calibrate: false, lastTime: try lastTime(exerciseId, measure: i.measure, units: units, holds: i.ex?.hold == true ? false : nil),
                     implement: implement,
                     perSide: i.ex?.unilateral == true ? true : nil,
                     canHold: i.ex?.hold,
                     lastHold: i.ex?.hold == true ? try lastTime(exerciseId, measure: i.measure, units: units, holds: true) : nil,
                     assisted: assisted ? true : nil, stretch: stretch ? true : nil)
    }

    /// Saves completed sets and cardio as a session and updates the plan it came from.
    @discardableResult
    public func finish(_ draft: WorkoutDraft, sessionRpe: Double?, notes: String? = nil, endedAt: Date = .now) throws -> String {
        let units = try units()
        let cal = LocalCalendar(timeZone: timeZone)
        return try db.writer.write { db in
            let session = WorkoutSession(startedAt: draft.startedAt, endedAt: endedAt, localDate: cal.day(draft.startedAt),
                                         name: draft.name, gymId: draft.gymId, planId: draft.planId, sessionRpe: sessionRpe, notes: notes,
                                         pausedS: draft.pausedSeconds(at: endedAt).map { Int($0.rounded()) })
            try session.insert(db)
            var position = 0
            for item in draft.items where item.sets.contains(where: \.done) {
                let e = SessionExercise(sessionId: session.id, position: position, exerciseId: item.exerciseId, substitutedFor: item.substitutedFor)
                try e.insert(db)
                position += 1
                for (j, s) in item.sets.filter(\.done).enumerated() {
                    // A hold logs seconds, a rep set logs reps: never both (the other mode's value is only kept for switching back).
                    let m = item.measure(of: s)
                    try SetLog(sessionExerciseId: e.id, position: j, isWarmup: item.phase == "warmup",
                               loadKg: s.load.map { units.kg(fromLoad: $0) }, reps: m.isTimed ? nil : s.reps,
                               timeS: m.isTimed || m == .loadDistance ? s.timeS : nil, distanceM: s.distanceM, rpe: s.rpe, completedAt: endedAt).insert(db)
                }
            }
            for (k, c) in draft.cardio.filter(\.done).enumerated() {
                let meters = CardioUnits.unit(c.modality, units).flatMap { u in c.distance.map { $0 * u.meters } }
                try CardioLog(sessionId: session.id, position: k, modality: c.modality, indoor: c.indoor,
                              durationS: Int(((c.minutes ?? 0) * 60).rounded()), distanceM: meters, avgHr: c.avgHr,
                              inclinePct: c.loggedIncline, rpe: c.rpe, intervals: c.plan,
                              resistance: c.loggedResistance, climbs: c.loggedClimbs).insert(db)
            }
            let recordId = draft.planId.map { String($0.split(separator: ":", maxSplits: 1).first ?? "") }
            if let recordId, var program = try PlanRecord.fetchOne(db, key: recordId), program.kind == "program" {
                try Self.recordCardioProgress(draft, in: &program, db)
            }
            if let recordId, var plan = try PlanRecord.fetchOne(db, key: recordId), plan.kind == "plan" {
                // Warm-up and cool-down rounds are optional: they don't count toward completion.
                let pct = draft.mainPlannedCount == 0 ? 100 : (Double(draft.mainDoneCount) / Double(draft.mainPlannedCount) * 100).rounded()
                // The plan is done once every session in it is logged; until then it stays
                // open with the rest. Older workouts logged against the whole plan count as one.
                let refs = Set((plan.workoutPlan?.sessions ?? []).map(\.ref))
                let logged = Set(try String.fetchAll(db, sql: "SELECT plan_id FROM session WHERE plan_id LIKE ?", arguments: ["\(recordId):%"])
                    .map { String($0.dropFirst(recordId.count + 1)) })
                if refs.isEmpty || refs.isSubset(of: logged) || draft.planId == recordId {
                    plan.status = pct >= 90 ? "completed" : "partial"
                }
                plan.completedSessionId = session.id
                plan.completionPct = pct
                plan.substitutions = draft.items.filter { $0.substitutedFor != nil }.count
                try plan.update(db)
            }
            return session.id
        }
    }
}
