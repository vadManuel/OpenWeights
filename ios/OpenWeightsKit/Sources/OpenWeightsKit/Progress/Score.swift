import Foundation

/// Strength: one number for how much stronger you've become. Everyone starts at 1,000; 1,100
/// means 10% stronger than at the start. Cardio isn't in it: that's minutes a week
/// (CardioVolume), since the pace of easy runs says little about fitness.
///
/// It's a chained index, like a stock index: each lift has a level, and from one workout to
/// the next the score moves by the weighted average change of those levels, weighted by how
/// often each one shows up in the last 20 workouts of the last 12 weeks. A lift joins the day
/// it's first done without moving anything, so starting a new exercise never makes a jump, and
/// one not done for 12 weeks stops counting, so something you stopped doing can't drag it.
///
/// A lift's level is its trend (the best estimated 1-rep max of its last 3 workouts, restarting
/// after a 3-week break). After time off it holds for 3 weeks, then slips at most 1% a week
/// (never below 70% of where it was) until training catches it up. One workout moves a lift
/// at most 20%, and raises its bar no further, so a typo or a different machine can't swing it.
public struct Score: Sendable, Equatable {
    public struct Point: Sendable, Equatable, Identifiable {
        public var id: String { day }
        public var day: String
        public var value: Double
        /// A workout happened that day (otherwise a weekly point during time off).
        public var workout: Bool
    }

    /// Ranks are competition plate colours, from the bar up. Kept once reached.
    public enum Rank: String, CaseIterable, Sendable, Identifiable {
        case bar, white, green, yellow, blue, red, chrome
        public var id: String { rawValue }
        public var threshold: Double {
            switch self {
            case .bar: 1000; case .white: 1100; case .green: 1250; case .yellow: 1400
            case .blue: 1600; case .red: 1800; case .chrome: 2000
            }
        }
        public var name: String { self == .bar ? "Bar" : rawValue.capitalized + " plate" }
        public var short: String { rawValue.capitalized }
        public var next: Rank? { Self.allCases.firstIndex(of: self).flatMap { $0 + 1 < Self.allCases.count ? Self.allCases[$0 + 1] : nil } }
        public static func at(_ value: Double) -> Rank { allCases.last { value >= $0.threshold - 0.5 } ?? .bar }
    }

    /// Where the points came from, grouped.
    public enum Area: String, CaseIterable, Sendable, Identifiable {
        case pull = "Pull", legs = "Legs", push = "Push", core = "Core", cardio = "Conditioning", prehab = "Prehab"
        public var id: String { rawValue }
    }

    public struct Change: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public var name: String
        public var points: Double
    }

    public var points: [Point]
    /// Points each lift added on each day, summing to the day's change.
    var moves: [String: [(item: String, points: Double)]]
    var names: [String: String]
    var areas: [String: Area]

    public static let start = 1000.0

    public var current: Double { points.last?.value ?? Self.start }
    public var first: Point? { points.first }
    public var best: Point? { points.max { $0.value < $1.value } }
    /// The highest rank ever reached (the Rank award's record). Where you stand now is `held`.
    public var rank: Rank { Rank.at(best?.value ?? Self.start) }

    /// The plate tree: each rank's plate, on (since when, slipping since when) or off.
    public var plates: [Plate] = []
    /// The highest plate on the tree now.
    public var held: Rank { plates.last { $0.isOn }?.rank ?? .bar }

    /// A rank's plate on the tree. It goes on when the score reaches its number and comes off
    /// after `holdDays` in a row under it (a bad week never costs a plate; a season does).
    /// Earned again, it's stamped with the new day.
    public struct Plate: Sendable, Equatable, Identifiable {
        public var rank: Rank
        /// The day it last went on the tree; nil while it's off.
        public var reached: String?
        /// On, but under its number since this day.
        public var underSince: String?
        /// The day it last came off, if it ever did.
        public var lostOn: String?
        public var id: String { rank.rawValue }
        public var isOn: Bool { reached != nil }

        /// The day it comes off if the score stays under (nil when it isn't slipping).
        public func comesOff(_ calendar: LocalCalendar) -> String? {
            underSince.map { calendar.adding(days: Score.holdDays, to: $0) }
        }
        /// Slipping long enough to say when it comes off.
        public func warning(today: String, calendar: LocalCalendar) -> Bool {
            underSince.map { calendar.days(from: $0, to: today) >= Score.warnDays } ?? false
        }
    }

    /// 12 weeks in a row under a plate's number takes it off; the warning shows from 8.
    public static let holdDays = 84
    public static let warnDays = 56

    /// Replays the score's history day by day: plates go on as numbers are reached and come
    /// off after `holdDays` under. Checked once more on `today` with the last value.
    static func plates(points: [Point], today: String, calendar: LocalCalendar) -> [Plate] {
        var plates = Rank.allCases.filter { $0 != .bar }.map { Plate(rank: $0) }
        func step(_ day: String, _ v: Double) {
            for i in plates.indices {
                let r = plates[i].rank
                if v >= r.threshold - 0.5 {
                    if plates[i].reached == nil { plates[i].reached = day }
                    plates[i].underSince = nil
                } else if plates[i].reached != nil {
                    let since = plates[i].underSince ?? day
                    plates[i].underSince = since
                    if calendar.days(from: since, to: day) >= holdDays {
                        plates[i].reached = nil; plates[i].underSince = nil; plates[i].lostOn = day
                    }
                }
            }
        }
        for p in points { step(p.day, p.value) }
        if let last = points.last, today > last.day { step(today, last.value) }
        return plates
    }
    /// The day each rank was first reached.
    public var milestones: [(rank: Rank, day: String)] {
        Rank.allCases.compactMap { r in points.first { $0.value >= r.threshold - 0.5 }.map { (r, $0.day) } }
    }

    /// The change from the last workout, and what moved it most.
    public var lastWorkout: (change: Double, movers: [String])? {
        guard let i = points.lastIndex(where: \.workout), i > 0 else { return nil }
        let change = points[i].value - points[i - 1].value
        let movers = (moves[points[i].day] ?? []).filter { change >= 0 ? $0.points > 0.5 : $0.points < -0.5 }
            .sorted { abs($0.points) > abs($1.points) }.prefix(2).compactMap { names[$0.item] }
        return (change, movers)
    }

    /// Points per area since a day (exclusive), largest first.
    public func byArea(since day: String?) -> [Change] {
        var sum: [Area: Double] = [:]
        for (d, list) in moves where day.map({ d > $0 }) ?? true {
            for m in list { sum[areas[m.item] ?? .prehab, default: 0] += m.points }
        }
        return sum.filter { abs($0.value) >= 0.5 }.map { Change(name: $0.key.rawValue, points: $0.value) }
            .sorted { $0.points > $1.points }
    }

    /// The value on a day (the latest point on or before it).
    public func value(on day: String) -> Double? { points.last { $0.day <= day }?.value }

    public static func area(pattern: String) -> Area {
        switch pattern {
        case "horizontal_push", "vertical_push", "fly", "elbow_extension", "shoulder_isolation": .push
        case "horizontal_pull", "vertical_pull", "elbow_flexion", "shrug", "grip": .pull
        case "squat", "hinge", "lunge", "calf_raise", "knee_flexion", "knee_extension", "hip_adduction", "hip_abduction",
             "glute_isolation", "olympic", "jump": .legs
        case "core_flexion", "core_rotation", "core_stability": .core
        case "conditioning", "carry", "cardio": .cardio
        default: .prehab
        }
    }

    // MARK: Working it out

    static let graceDays = 21
    static let slipPerWeek = 0.99
    static let floor = 0.7
    static let maxStep = log(1.2)
    static let window = 20
    /// A lift not done for this long is on hold: something you stopped doing stops moving the score.
    static let recentDays = 84

    /// The score's history up to `today`. Nil until there's something to measure.
    public static func compute(_ log: TrainingLog, today: String, calendar: LocalCalendar) -> Score? {
        // Each workout's best for each item.
        var byDay: [String: [String: Double]] = [:]
        var sessionItems: [(day: String, items: Set<String>)] = []
        var names: [String: String] = [:], areas: [String: Area] = [:]
        // Stretch sessions aren't workouts: no point on the line.
        for s in log.sessions where s.day <= today && !s.stretch {
            var items: [String: Double] = [:]
            for set in s.sets where set.counts {
                guard let v = measure(set, info: log.exercise(set.exerciseId)) else { continue }
                items[set.exerciseId] = max(items[set.exerciseId] ?? 0, v)
                if names[set.exerciseId] == nil, let info = log.exercise(set.exerciseId) {
                    names[set.exerciseId] = info.name; areas[set.exerciseId] = area(pattern: info.pattern)
                }
            }
            guard !items.isEmpty else { continue }
            byDay[s.day, default: [:]].merge(items) { max($0, $1) }
            sessionItems.append((s.day, Set(items.keys)))
        }
        // Day numbers from here on: date strings are slow to compare by calendar.
        let dayNumbers = byDay.keys.map(CivilDay.number).sorted()
        let byNumber = Dictionary(uniqueKeysWithValues: byDay.map { (CivilDay.number($0.key), $0.value) })
        let sessionNumbers = sessionItems.map { (day: CivilDay.number($0.day), items: $0.items) }
        let todayN = CivilDay.number(today)
        guard !dayNumbers.isEmpty else { return nil }

        // Ticks: every workout day, plus a weekly tick through time off (and today during time off).
        var ticks: [Int] = []
        for (i, d) in dayNumbers.enumerated() {
            ticks.append(d)
            let end = i + 1 < dayNumbers.count ? dayNumbers[i + 1] : todayN
            var t = d + 7
            while t < end { ticks.append(t); t += 7 }
        }
        if let last = ticks.last, last < todayN, todayN - dayNumbers.last! > graceDays { ticks.append(todayN) }

        struct Item { var recent: [(day: Int, v: Double)] = []; var anchor = 0.0; var anchorDay = 0; var level = 0.0; var lastDay = 0 }
        var items: [String: Item] = [:]
        var score = start
        var points: [Point] = []
        var moves: [String: [(String, Double)]] = [:]
        var sessionCursor = 0
        var previousTick = ticks.first ?? 0

        for tick in ticks {
            defer { previousTick = tick }
            let trained = byNumber[tick] ?? [:]
            while sessionCursor < sessionNumbers.count, sessionNumbers[sessionCursor].day <= tick { sessionCursor += 1 }
            var weight: [String: Double] = [:]
            for s in sessionNumbers[max(0, sessionCursor - window)..<sessionCursor] { for i in s.items { weight[i, default: 0] += 1 } }

            // (item, weight, log change) for every item that had a level before today.
            var deltas: [(id: String, w: Double, d: Double)] = []
            for (id, var item) in items {
                // Not in the last 20 workouts, or not done for 12 weeks: it's on hold and doesn't
                // move the score. Its slip clock stops too, so a comeback doesn't win back points
                // the score never took away. A held lift still counts in the weights, so when it
                // comes back its recovery is weighed like its slip was (a 12-week break left only
                // that day's lifts weighed, and a flat bodyweight squat added +45).
                let stale = trained[id] == nil && tick - item.lastDay >= recentDays
                if weight[id] == nil || stale {
                    item.anchorDay += tick - previousTick
                    if let w = weight[id] { deltas.append((id, w, 0)) }
                    items[id] = item
                    continue
                }
                let slipWeeks = Double(max(0, tick - item.anchorDay - graceDays)) / 7
                let slipped = item.anchor * max(floor, pow(slipPerWeek, slipWeeks))
                var level = slipped
                if var v = trained[id] {
                    item.lastDay = tick
                    // One workout raises the bar at most as far as it can move the score, so a
                    // typo fades instead of setting a lift never done.
                    v = min(v, item.level * exp(maxStep))
                    if let last = item.recent.last, tick - last.day > graceDays { item.recent = [] }
                    item.recent.append((tick, v)); item.recent = Array(item.recent.suffix(3))
                    let trend = item.recent.map(\.v).max() ?? v
                    if trend >= slipped { item.anchor = trend; item.anchorDay = tick; level = trend }
                }
                if let w = weight[id], w > 0 {
                    deltas.append((id, w, min(maxStep, max(-maxStep, Foundation.log(level / item.level)))))
                }
                item.level = level
                items[id] = item
            }
            for (id, v) in trained where items[id] == nil {
                items[id] = Item(recent: [(tick, v)], anchor: v, anchorDay: tick, level: v, lastDay: tick)
            }
            let day = CivilDay.string(tick)
            let denom = deltas.reduce(0) { $0 + $1.w }
            let total = deltas.reduce(0) { $0 + $1.w * $1.d }
            if denom > 0, total != 0 {
                let before = score
                score *= exp(total / denom)
                // Each lift's own share of the move. (Splitting the day's change in proportion to
                // total blew up when lifts going up and down nearly cancelled out: a lift done
                // twice, flat, showed +38.)
                moves[day] = deltas.filter { $0.d != 0 }.map { ($0.id, before * (exp($0.w * $0.d / denom) - 1)) }
            }
            points.append(Point(day: day, value: score, workout: !trained.isEmpty))
        }
        var out = Score(points: points, moves: moves.mapValues { $0.map { (item: $0.0, points: $0.1) } }, names: names, areas: areas)
        out.plates = plates(points: points, today: today, calendar: calendar)
        return out
    }

    /// One set's strength: estimated 1-rep max for loaded lifts; for bodyweight moves with no
    /// added load, the same formula on body weight 1 (so 10 → 13 push-ups is +7.5%).
    static func measure(_ set: TrainingLog.WorkSet, info: TrainingLog.ExerciseInfo?) -> Double? {
        guard let reps = set.reps, reps > 0 else { return nil }
        let m = info?.measure ?? .loadReps
        if m == .loadReps, let load = set.loadKg, load > 0 { return TrainingMath.e1rm(load: load, reps: reps, rpe: set.rpe) }
        if m == .bodyweight, (set.loadKg ?? 0) == 0 { return 1 + Double(min(reps, 30)) / 30 }
        return nil
    }

    public static func == (a: Score, b: Score) -> Bool { a.points == b.points }
}
