import Foundation

/// Personal bests set in a workout: not awards (no tiers, no artwork), just "you've never done
/// this before". Worked out from the whole history like awards, so past workouts get theirs too.
public struct Best: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A lift: heaviest set, best estimated 1-rep max, most reps at a weight (or heavier),
        /// longest hold.
        case heaviest, e1rm, reps, hold
        /// Cardio, per kind: longest distance; longest time where there's no distance; fastest
        /// pace over 5 km and 10 km (runs).
        case distance, duration, pace5k, pace10k
        /// The whole workout.
        case volume, strengthHigh
        /// The first time doing an exercise (shown in the workout only).
        case firstTime
    }

    public var id: String { "\(kind.rawValue):\(subject)" }
    public var kind: Kind
    /// Exercise id, cardio modality, or "" for the whole workout.
    public var subject: String
    /// Exercise or cardio name ("Barbell Back Squat", "Run"); "" for the whole workout.
    public var name: String
    /// kg (heaviest, e1rm, volume), reps, seconds (hold, duration), metres (distance),
    /// seconds per km (paces), points (strengthHigh).
    public var value: Double
    /// The best before this workout, in the same units.
    public var previous: Double?
    /// heaviest and e1rm: the set's reps. reps: the load in kg (0 for bodyweight).
    public var reps: Int?
    public var loadKg: Double?

    public init(kind: Kind, subject: String, name: String, value: Double, previous: Double? = nil, reps: Int? = nil, loadKg: Double? = nil) {
        self.kind = kind; self.subject = subject; self.name = name; self.value = value
        self.previous = previous; self.reps = reps; self.loadKg = loadKg
    }

    /// Shown on History and at the end of a workout (a first time is shown in the workout only).
    public var headline: Bool { kind != .firstTime }
}

public enum BestsBook {
    /// A lift needs this many earlier workouts with it before it can set a best, and a kind of
    /// cardio (or the workout's weight moved) one more, so the first weeks aren't all bests.
    static let liftHistory = 2
    static let cardioHistory = 3
    /// First times count once the user has this many workouts.
    static let firstTimeAfter = 5
    /// Faster than this isn't a run (a ride saved as a run, a GPS glitch): seconds per km.
    static let fastestRun = 170.0
    /// A ride averaging faster than this is a glitch: metres per second (60 km/h).
    static let fastestRide = 60.0 / 3.6

    /// Bests by session id, in the order they're shown.
    public static func compute(_ log: TrainingLog, score: Score? = nil) -> [String: [Best]] {
        var out: [String: [Best]] = [:]
        let sessions = log.sessions.sorted { $0.startedAt < $1.startedAt }

        struct Lift { var n = 0; var heaviest = 0.0; var e1rm = 0.0; var hold = 0.0; var repsAt: [(kg: Double, reps: Int)] = [] }
        var lifts: [String: Lift] = [:]
        var cardioN: [String: Int] = [:]
        var longest: [String: Double] = [:], longestTime: [String: Double] = [:]
        var pace: [Best.Kind: (n: Int, best: Double)] = [:]
        var volumeN = 0, volumeBest = 0.0
        var workouts = 0

        for s in sessions {
            var found: [Best] = []
            // Lifts: the best set of each kind in this workout.
            var byLift: [String: [TrainingLog.WorkSet]] = [:]
            for set in s.sets where set.counts { byLift[set.exerciseId, default: []].append(set) }
            var volume = 0.0
            for (id, sets) in byLift {
                let info = log.exercise(id)
                let name = info?.name ?? id
                var l = lifts[id] ?? Lift()
                let loaded = sets.filter { ($0.loadKg ?? 0) > 0 && ($0.reps ?? 0) > 0 }
                let top = loaded.max { ($0.loadKg!, $0.reps!) < ($1.loadKg!, $1.reps!) }
                let e1rm = loaded.compactMap { s in TrainingMath.e1rm(load: s.loadKg!, reps: s.reps!, rpe: s.rpe).map { (s, $0) } }.max { $0.1 < $1.1 }
                let hold = sets.compactMap { $0.timeS }.max().map(Double.init)
                volume += loaded.reduce(0) { $0 + $1.loadKg! * Double($1.reps!) }

                if l.n == 0, workouts >= firstTimeAfter {
                    found.append(Best(kind: .firstTime, subject: id, name: name, value: 0))
                }
                if l.n >= liftHistory {
                    // One line per lift: the first of these that happened.
                    if let t = top, t.loadKg! > l.heaviest + 0.01, l.heaviest > 0 {
                        found.append(Best(kind: .heaviest, subject: id, name: name, value: t.loadKg!, previous: l.heaviest, reps: t.reps))
                    } else if let e = e1rm, e.1 > l.e1rm + 0.01, l.e1rm > 0 {
                        found.append(Best(kind: .e1rm, subject: id, name: name, value: e.1, previous: l.e1rm, reps: e.0.reps, loadKg: e.0.loadKg))
                    } else if let r = repsBest(sets, before: l.repsAt) {
                        found.append(Best(kind: .reps, subject: id, name: name, value: Double(r.reps), previous: Double(r.was), loadKg: r.kg))
                    } else if let h = hold, h > l.hold, l.hold > 0 {
                        found.append(Best(kind: .hold, subject: id, name: name, value: h, previous: l.hold))
                    }
                }
                l.n += 1
                if let t = top { l.heaviest = max(l.heaviest, t.loadKg!) }
                if let e = e1rm { l.e1rm = max(l.e1rm, e.1) }
                if let h = hold { l.hold = max(l.hold, h) }
                for set in sets { if let r = set.reps, r > 0 { l.repsAt.append(((set.loadKg ?? 0), r)) } }
                lifts[id] = l
            }
            if volume > 0 {
                if volumeN >= cardioHistory, volume > volumeBest + 0.5, volumeBest > 0 {
                    found.append(Best(kind: .volume, subject: "", name: "", value: volume, previous: volumeBest))
                }
                volumeN += 1
                volumeBest = max(volumeBest, volume)
            }

            // Cardio, per kind.
            for c in s.cardio where c.durationS > 0 && c.durationS <= CardioVolume.longest && c.modality != "other" {
                let m = c.modality, name = CardioVolume.name(m)
                let t = Double(c.durationS)
                if let d = c.distanceM, d > 0 {
                    if m == "run", t / (d / 1000) < fastestRun { continue }
                    if m == "bike", d / t > fastestRide { continue }
                }
                let n = cardioN[m, default: 0]
                if let d = c.distanceM, d > 0 {
                    if n >= cardioHistory, let was = longest[m], d > was + 1 {
                        found.append(Best(kind: .distance, subject: m, name: name, value: d, previous: was))
                    }
                    longest[m] = max(longest[m] ?? 0, d)
                    if m == "run" {
                        for (kind, km) in [(Best.Kind.pace10k, 10.0), (.pace5k, 5.0)] where d >= km * 1000 {
                            let p = t / (d / 1000)
                            let had = pace[kind]
                            if let had, had.n >= cardioHistory, p < had.best - 0.5 {
                                found.append(Best(kind: kind, subject: m, name: name, value: p, previous: had.best))
                            }
                            pace[kind] = ((had?.n ?? 0) + 1, min(had?.best ?? .infinity, p))
                        }
                    }
                } else {
                    if n >= cardioHistory, let was = longestTime[m], t > was + 30 {
                        found.append(Best(kind: .duration, subject: m, name: name, value: t, previous: was))
                    }
                    longestTime[m] = max(longestTime[m] ?? 0, t)
                }
                cardioN[m] = n + 1
            }
            workouts += 1
            if !found.isEmpty { out[s.id] = found }
        }

        // A new strength high, on the last lifting workout of that day, once the score is a month old.
        if let score, let first = score.points.first {
            var high = Score.start
            let byDay = Dictionary(grouping: sessions.filter { !$0.sets.isEmpty }) { $0.day }
            for p in score.points where p.workout {
                defer { high = max(high, p.value) }
                guard p.value > high + 0.5, CivilDay.number(p.day) - CivilDay.number(first.day) >= 28,
                      let s = byDay[p.day]?.max(by: { $0.startedAt < $1.startedAt }) else { continue }
                out[s.id, default: []].append(Best(kind: .strengthHigh, subject: "", name: "", value: p.value, previous: high))
            }
        }
        // Order: the workout's own first, then lifts, then cardio, then first times.
        let order: [Best.Kind] = [.strengthHigh, .volume, .heaviest, .e1rm, .reps, .hold, .distance, .duration, .pace5k, .pace10k, .firstTime]
        return out.mapValues { $0.sorted { order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)! } }
    }

    /// More reps than ever at this weight or heavier (bodyweight moves: more reps than ever).
    static func repsBest(_ sets: [TrainingLog.WorkSet], before: [(kg: Double, reps: Int)]) -> (kg: Double, reps: Int, was: Int)? {
        var best: (kg: Double, reps: Int, was: Int)?
        for s in sets {
            guard let r = s.reps, r > 0 else { continue }
            let kg = s.loadKg ?? 0
            // The most reps done before at this weight or more; nothing before at this weight: not a rep best.
            let was = before.filter { $0.kg >= kg - 0.25 }.map(\.reps).max()
            guard let was, r > was else { continue }
            if best == nil || r - was > best!.reps - best!.was { best = (kg, r, was) }
        }
        return best
    }
}
