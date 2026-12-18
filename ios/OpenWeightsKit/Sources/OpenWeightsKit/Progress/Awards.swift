import Foundation

/// Awards: families of milestones, each with its own artwork, tiered by metal. All of them are
/// worked out from the history on the phone, so past workouts earn them too (dated the day
/// they were earned). Nothing is stored except which ones the user has already been shown.
public struct Award: Sendable, Identifiable, Equatable {
    public enum Group: String, CaseIterable, Sendable, Identifiable {
        case showingUp = "Showing up", stronger = "Getting stronger", moving = "Moving", exploring = "Exploring", secret = "Secret"
        public var id: String { rawValue }
    }

    /// The artwork. Each family has its own shape so the case isn't a wall of one badge.
    public enum Art: Sendable, Equatable {
        case medal, plaque, ticket, pennant, stamp, rosette, belt, seal, plateClub, dumbbell, coin, odometer, bib, cup, stopwatch
        /// A nutrition-facts label: calories burned.
        case label
        case patch(Icon)
        case secret
    }

    public enum Icon: String, Sendable { case grid, compass, mountain, clipboard, scale, car, bus, train, jet, ship, stretch }

    /// The tiers' finish. The shape says what, the metal says how far.
    public enum Metal: String, CaseIterable, Sendable { case bronze, silver, gold, platinum, obsidian }

    public struct Tier: Sendable, Equatable {
        public var threshold: Double
        /// Big text on the artwork ("12", "225", "5K").
        public var mark: String
        /// "12 weeks in a row".
        public var title: String
        public var metal: Metal
        /// For coins: what the weight equals.
        public var icon: Icon? = nil
        /// For belts: the rank.
        public var rank: Score.Rank? = nil

        /// The finish in words: the metal, or for a rank its plate ("Blue plate"), since six
        /// plates don't map onto five metals.
        public var finish: String { rank?.name ?? metal.rawValue.capitalized }
    }

    public var id: String
    public var name: String
    public var group: Group
    public var art: Art
    public var tiers: [Tier]
    /// What earns it, in a line.
    public var rule: String
    /// The day each earned tier was reached (count = tiers earned).
    public var earned: [String]
    /// The workout that earned each tier (nil when none fits, e.g. a rank reached on a day off).
    public var earnedIn: [String?] = []
    /// Where the user is now, in the tiers' units (for the next tier's progress).
    public var progress: Double
    /// How `progress` reads ("3 weeks", "61 mi").
    public var progressText: String
    /// Extra for the detail sheet ("best 14").
    public var note: String? = nil
    /// Repeats for one-tier awards that can happen again (comebacks).
    public var times: Int = 0
    /// Not shown at all (a secret's name before it's found is shown as "Secret").
    public var hidden = false

    public var isEarned: Bool { !earned.isEmpty }
    public var top: Tier? { earned.isEmpty ? nil : tiers[earned.count - 1] }
    public var next: Tier? { earned.count < tiers.count ? tiers[earned.count] : nil }
    /// 0–1 towards the next tier.
    public var fraction: Double {
        guard let n = next else { return 1 }
        return max(0, min(1, progress / n.threshold))
    }
    /// The tier shown on the artwork: the best earned, else the first.
    public var shown: Tier { top ?? tiers[0] }
    public var lastEarned: String? { earned.last }
    /// One key per earned tier, for "already shown".
    public var keys: [String] { earned.indices.map { "\(id):\($0)" } }
}

public enum AwardBook {
    /// `sex` is the profile's: "female" sets the weight awards (plate clubs, heavy hands, weight
    /// moved) on a ladder scaled to women's strength; anything else, or unset, the original one.
    /// The strength score and rank need nothing: they measure each person against their own start.
    public static func compute(_ log: TrainingLog, score: Score?, units: Units, targetPerWeek: Int, today: String,
                               calendar: LocalCalendar, sex: String? = nil) -> [Award] {
        let b = Builder(log: log, units: units, calendar: calendar, today: today, female: sex == "female")
        let awards = b.all(score: score, target: max(1, targetPerWeek))
        // Stretch sessions too: the Stretching and Calories awards were earned in them.
        let byDay = Dictionary(grouping: log.sessions.filter { $0.day <= today }, by: \.day)
        let ordered = b.sessions.sorted { $0.startedAt < $1.startedAt }
        return awards.map { a in
            var a = a
            if a.id == "workouts" {
                // The 10th workout earned "10 workouts", not whichever came last that day.
                a.earnedIn = a.earned.indices.map { i in
                    let k = Int(a.tiers[i].threshold) - 1
                    return ordered.indices.contains(k) ? ordered[k].id : nil
                }
            } else {
                a.earnedIn = a.earned.map { day in workout(for: a.id, on: day, byDay[day] ?? [], calendar: calendar, log: log) }
            }
            return a
        }
    }

    /// The day's workout that earned an award: the last one that fits it (the run for distance on
    /// foot, a lifting workout for a plate club), else the day's last workout.
    static func workout(for id: String, on day: String, _ sessions: [TrainingLog.Session], calendar: LocalCalendar,
                        log: TrainingLog? = nil) -> String? {
        let hour = { (s: TrainingLog.Session) in Calendar.current.dateComponents(in: calendar.timeZone, from: s.startedAt).hour ?? 12 }
        let sorted = sessions.sorted { $0.startedAt < $1.startedAt }
        if id == "first" { return sorted.first?.id }
        let fits: (TrainingLog.Session) -> Bool = switch id {
        case "foot": { $0.cardio.contains { ["run", "walk", "hike"].contains($0.modality) } }
        case "longrun": { $0.cardio.contains { $0.modality == "run" } }
        case "climb": { $0.cardio.contains { $0.modality.contains("climb") || $0.modality.contains("boulder") } }
        case "kcal": { ($0.kcal ?? 0) > 0 }
        case "stretch": { $0.stretch }
        case "rank": { $0.sets.contains { $0.counts && ($0.reps ?? 0) > 0 } }
        case "bests", "plates", "dumbbell", "memory", "bodyweight", "moved", "explorer", "fullhouse": { !$0.sets.isEmpty }
        case "hold": { $0.sets.contains { Builder.isHold($0, log?.exercise($0.exerciseId)) } }
        case "early": { Builder.isEarly(hour($0)) }
        case "night": { Builder.isNight(hour($0)) }
        case "planned", "programs": { $0.planId != nil }
        case "passport": { $0.gymId != nil }
        default: { _ in true }
        }
        return (sorted.last(where: fits) ?? sorted.last)?.id
    }

    /// Total awards (every tier counts).
    public static func total(_ awards: [Award]) -> Int { awards.filter { !$0.hidden }.reduce(0) { $0 + $1.tiers.count } }
    public static func earnedCount(_ awards: [Award]) -> Int { awards.reduce(0) { $0 + $1.earned.count } }

    struct Builder {
        let log: TrainingLog
        let units: Units
        let calendar: LocalCalendar
        let today: String
        /// Weight awards on the women's ladder. Shown as plain numbers, with no label saying so.
        var female = false
        /// Workouts: stretch sessions aren't workout days (they have their own award).
        var sessions: [TrainingLog.Session] { log.sessions.filter { $0.day <= today && !$0.stretch } }
        var stretches: [TrainingLog.Session] { log.sessions.filter { $0.day <= today && $0.stretch } }
        var lb: Bool { units.load == .lb }
        var mi: Bool { units.distance == .mi }

        static func metal(_ i: Int) -> Award.Metal { Award.Metal.allCases[min(i, 4)] }

        /// Before 7 am, but not the small hours: a 1 am workout is a late night, not an early start.
        static func isEarly(_ hour: Int) -> Bool { (4..<7).contains(hour) }
        static func isNight(_ hour: Int) -> Bool { hour >= 21 || hour < 4 }

        /// A hold, in one go: a plank, a hang, a wall sit, a set done as a hold. Not a stretch or
        /// foam rolling, a timed conditioning drill (jumping jacks) or a carry.
        static func isHold(_ set: TrainingLog.WorkSet, _ info: TrainingLog.ExerciseInfo?) -> Bool {
            guard set.timeS != nil, set.reps == nil else { return false }
            if set.exerciseId == "one_handed_hang" { return true }
            guard let info else { return true }
            return info.measure != .loadDistance && !["mobility", "conditioning", "carry"].contains(info.pattern)
        }

        /// A distance that happened: not a watch left running in a car (the same guards as bests
        /// and the cardio line). Imports with no time can't be checked and count as logged.
        static func plausible(_ c: TrainingLog.Cardio) -> Bool {
            if c.durationS > CardioVolume.longest { return false }
            if c.durationS > 0, let d = c.distanceM, d > 0, ["run", "walk", "hike"].contains(c.modality),
               Double(c.durationS) / (d / 1000) < BestsBook.fastestRun { return false }
            return true
        }

        /// Barbell lifts that don't lift the whole bar through a full lift: partials, shrugs,
        /// calf raises, curls, hip thrusts. They don't count as lifting your body weight.
        func isFullBarbellLift(_ id: String, _ info: TrainingLog.ExerciseInfo?) -> Bool {
            guard let info else { return true }
            let patterns: Set = ["shrug", "calf_raise", "elbow_flexion", "elbow_extension", "grip"]
            if patterns.contains(info.pattern) || info.pattern.hasPrefix("core") { return false }
            return !(id.hasPrefix("rack_pull") || ["board_press", "pin_presses", "barbell_hip_thrust", "barbell_glute_bridge"].contains(id))
        }

        /// Stretching and foam rolling: real movement, but not training a muscle group.
        func isMobility(_ id: String) -> Bool { log.exercise(id)?.pattern == "mobility" }

        /// First day a running value reached each threshold.
        func ladder(_ timeline: [(String, Double)], _ thresholds: [Double]) -> [String] {
            var out: [String] = []
            for t in thresholds {
                guard let hit = timeline.first(where: { $0.1 >= t - 1e-6 }) else { break }
                out.append(hit.0)
            }
            return out
        }

        func cumulative(_ per: [(String, Double)]) -> [(String, Double)] {
            var total = 0.0
            return per.map { total += $0.1; return ($0.0, total) }
        }

        func bestSoFar(_ per: [(String, Double)]) -> [(String, Double)] {
            var best = 0.0
            return per.map { best = max(best, $0.1); return ($0.0, best) }
        }

        func make(_ id: String, _ name: String, _ group: Award.Group, _ art: Award.Art, rule: String,
                  tiers: [(Double, String, String)], timeline: [(String, Double)], progress: Double? = nil,
                  text: (Double) -> String, note: String? = nil, icons: [Award.Icon]? = nil) -> Award {
            let t = tiers.enumerated().map { i, x in
                Award.Tier(threshold: x.0, mark: x.1, title: x.2, metal: Self.metal(i), icon: icons?[i])
            }
            let p = progress ?? timeline.last?.1 ?? 0
            return Award(id: id, name: name, group: group, art: art, tiers: t, rule: rule,
                         earned: ladder(timeline, tiers.map(\.0)), progress: p, progressText: text(p), note: note)
        }

        func n(_ v: Double) -> String { Int(v.rounded()).formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US"))) }

        func all(score: Score?, target: Int) -> [Award] {
            var out: [Award] = []
            let s = sessions
            let byWeek = Dictionary(grouping: s) { CivilDay.string(CivilDay.weekStart(CivilDay.number($0.day))) }

            // Weeks in a row.
            var streakLine: [(String, Double)] = []
            var weeks = Set<Int>()
            var best = 0
            for x in s {
                let w = CivilDay.weekStart(CivilDay.number(x.day))
                weeks.insert(w)
                var k = w, run = 0
                while weeks.contains(k) { run += 1; k -= 7 }
                best = max(best, run)
                streakLine.append((x.day, Double(best)))
            }
            let thisWeek = CivilDay.weekStart(CivilDay.number(today))
            var k = weeks.contains(thisWeek) ? thisWeek : thisWeek - 7
            var current = 0
            while weeks.contains(k) { current += 1; k -= 7 }
            out.append(make("streak", "Weeks in a row", .showingUp, .medal, rule: "Weeks in a row with at least one workout.",
                            tiers: [4, 8, 12, 26, 52].map { (Double($0), "\($0)", "\($0) weeks in a row") },
                            timeline: streakLine, progress: Double(current), text: { "\(Int($0)) \(Int($0) == 1 ? "week" : "weeks")" },
                            note: best > 0 ? "best \(best)" : nil))

            // Workouts.
            out.append(make("workouts", "Workouts", .showingUp, .plaque, rule: "Workouts logged.",
                            tiers: [10, 25, 50, 100, 250, 500, 1000].map { (Double($0), n(Double($0)), "\(n(Double($0))) workouts") },
                            timeline: cumulative(s.map { ($0.day, 1) }), text: { n($0) }))

            // Perfect weeks: the weekly target hit.
            var perfect: [(String, Double)] = []
            for (_, list) in byWeek {
                // Days trained, like the target ("days a week"): two workouts on Monday are one day.
                let days = Set(list.map(\.day)).sorted()
                if days.count >= target { perfect.append((days[target - 1], 1)) }
            }
            out.append(make("perfect", "Perfect weeks", .showingUp, .pennant, rule: "Weeks you trained on \(target) or more days, your weekly target.",
                            tiers: [1, 5, 10, 25, 52].map { (Double($0), "×\($0)", $0 == 1 ? "A perfect week" : "\($0) perfect weeks") },
                            timeline: cumulative(perfect.sorted { $0.0 < $1.0 }), text: { n($0) }))

            // Early bird, night owl.
            var tz = Calendar(identifier: .gregorian); tz.timeZone = calendar.timeZone
            let hour = { (d: Date) in tz.component(.hour, from: d) }
            out.append(make("early", "Early bird", .showingUp, .stamp, rule: "Workouts started between 4 and 7 am.",
                            tiers: [1, 10, 25].map { (Double($0), "\($0)", $0 == 1 ? "Before 7 am" : "\($0) before 7 am") },
                            timeline: cumulative(s.filter { Self.isEarly(hour($0.startedAt)) }.map { ($0.day, 1) }), text: { n($0) }))
            out.append(make("night", "Night owl", .showingUp, .stamp, rule: "Workouts started after 9 pm, or in the small hours.",
                            tiers: [1, 10, 25].map { (Double($0), "\($0)", $0 == 1 ? "After 9 pm" : "\($0) after 9 pm") },
                            timeline: cumulative(s.filter { Self.isNight(hour($0.startedAt)) }.map { ($0.day, 1) }), text: { n($0) }))

            // Comeback: 4 weeks in a row of training after 3+ weeks off.
            var comebacks: [String] = []
            var prev: String?
            for x in s {
                // Three weeks off: 21 days with no workout between the two.
                if let p = prev, CivilDay.number(x.day) - CivilDay.number(p) >= 22 {
                    let w0 = CivilDay.weekStart(CivilDay.number(x.day))
                    let w3 = CivilDay.string(w0 + 21)
                    if (0..<4).allSatisfy({ weeks.contains(w0 + 7 * $0) }),
                       let day = byWeek[w3]?.map(\.day).min(), day <= today {
                        comebacks.append(day)
                    }
                }
                prev = x.day
            }
            var cb = make("comeback", "Comeback", .showingUp, .rosette, rule: "Four weeks in a row of training after three or more weeks off.",
                          tiers: [(1, "Back", "Comeback")], timeline: comebacks.map { ($0, 1) }, text: { n($0) })
            cb.times = comebacks.count
            cb.progressText = comebacks.count == 1 ? "Once" : "\(comebacks.count) times"
            out.append(cb)

            // Firsts.
            if let first = s.first {
                out.append(Award(id: "first", name: "First workout", group: .showingUp, art: .ticket,
                                 tiers: [.init(threshold: 1, mark: "First workout", title: "First workout", metal: .gold)],
                                 rule: "Your first workout logged.", earned: [first.day], progress: 1, progressText: "Done"))
            }
            let planned = s.filter { $0.planId != nil }
            out.append(make("planned", "From the plan", .showingUp, .patch(.clipboard), rule: "Workouts done from your assistant's plan.",
                            tiers: [1, 10, 25, 50, 100].map { (Double($0), "\($0)", $0 == 1 ? "First planned workout" : "\($0) planned workouts") },
                            timeline: cumulative(planned.map { ($0.day, 1) }), text: { n($0) }))

            // Rank.
            let ranks = Score.Rank.allCases.dropFirst()
            var rank = Award(id: "rank", name: "Rank", group: .stronger, art: .belt,
                             tiers: ranks.enumerated().map { i, r in .init(threshold: r.threshold, mark: n(r.threshold), title: r.name, metal: Self.metal(i), rank: r) },
                             rule: "Your strength score reaching each plate. Kept once reached.", earned: [], progress: score?.current ?? Score.start,
                             progressText: n(score?.current ?? Score.start))
            if let score { rank.earned = ladder(score.points.map { ($0.day, $0.value + 0.5) }, ranks.map(\.threshold)) }
            out.append(rank)

            // Lifts, in order: bests, plate clubs, heavy dumbbells, muscle memory, body weight.
            var allBest: [String: Double] = [:]
            var bests: [(String, Double)] = []
            var barbellTop: [(String, Double)] = [], dumbbellTop: [(String, Double)] = []
            var lastSeen: [String: String] = [:], targetAfterBreak: [String: (best: Double, back: String)] = [:]
            var memory: [(String, Double)] = []
            var bodyHits: [(String, Double)] = []
            var moved: [(String, Double)] = []
            var exercises: [(String, Double)] = []
            var seenEx = Set<String>()
            var holds: [(String, Double)] = []
            for x in s {
                var day: [String: Double] = [:]
                var volume = 0.0
                var touched = Set<String>()
                for set in x.sets {
                    let info = log.exercise(set.exerciseId)
                    // Any set of a lift means it wasn't left, even a light set of 15.
                    touched.insert(set.exerciseId)
                    // Stretches and foam rolling aren't new exercises to explore.
                    if !isMobility(set.exerciseId), seenEx.insert(set.exerciseId).inserted { exercises.append((x.day, 1)) }
                    if Self.isHold(set, info), let t = set.timeS { holds.append((x.day, Double(t))) }
                    guard let load = set.loadKg, load > 0, let reps = set.reps, reps > 0 else { continue }
                    // Every loaded set, added weight on pull-ups and dips too (as the Most weight moved best).
                    volume += load * Double(reps)
                    let eq = info?.equipment ?? []
                    // A workout left out of trends (a typo, another machine) doesn't earn the heavy ones.
                    if set.counts, eq.contains("barbell"), !eq.contains("smith_machine") {
                        barbellTop.append((x.day, load))
                        if isFullBarbellLift(set.exerciseId, info), let bw = bodyWeight(on: x.day), load >= bw - 0.05 { bodyHits.append((x.day, 1)) }
                    }
                    if set.counts, eq.contains("dumbbells"), !eq.contains("barbell") { dumbbellTop.append((x.day, load)) }
                    if set.counts, let e = Score.measure(set, info: info), info?.measure ?? .loadReps == .loadReps {
                        day[set.exerciseId] = max(day[set.exerciseId] ?? 0, e)
                    }
                }
                if volume > 0 { moved.append((x.day, volume)) }
                for ex in touched {
                    // Back after more than four weeks away: its best is the target for the next 8 weeks.
                    if let last = lastSeen[ex], CivilDay.number(x.day) - CivilDay.number(last) > 28, let b = allBest[ex] {
                        targetAfterBreak[ex] = (b, x.day)
                    }
                }
                for (ex, e) in day {
                    if let t = targetAfterBreak[ex] {
                        if CivilDay.number(x.day) - CivilDay.number(t.back) > 56 { targetAfterBreak[ex] = nil }
                        else if e >= t.best - 0.01 { memory.append((x.day, 1)); targetAfterBreak[ex] = nil }
                    }
                    if let b = allBest[ex], e > b + 0.01 { bests.append((x.day, 1)) }
                    allBest[ex] = max(allBest[ex] ?? 0, e)
                }
                for ex in touched { lastSeen[ex] = x.day }
            }
            out.append(make("bests", "New bests", .stronger, .seal, rule: "Times a lift beat its best estimated 1-rep max.",
                            tiers: [1, 10, 25, 50, 100, 250].map { (Double($0), "\($0)", $0 == 1 ? "A new best" : "\($0) new bests") },
                            timeline: cumulative(bests), text: { n($0) }))
            // Each tier is one weight whatever the units, so switching units never adds or takes away
            // a tier: set in pounds, labelled in the round kilos a kg gym loads, which count too
            // (2.5% leeway: 100 kg, two 20 kg plates a side, is the Two plate club's 225 lb).
            let leeway = 0.975
            // Women's ladder (owner, Dec 16): about 60–70% of the original, kept on loads a bar takes:
            // a 25 lb plate a side, one plate, a plate and a quarter, two plates. Kilos are the
            // nearest round load the leeway reaches (42.5 kg is 95 lb).
            let clubs: [(lb: Double, kg: String, title: String)] = female
                ? [(95, "42.5", "Quarters club"), (135, "60", "One plate club"), (185, "82.5", "Plate and a quarter club"), (225, "100", "Two plate club")]
                : [(135, "60", "One plate club"), (225, "100", "Two plate club"), (315, "140", "Three plate club"), (405, "180", "Four plate club")]
            let clubLabel = { (c: (lb: Double, kg: String, title: String)) in lb ? "\(Int(c.lb)) lb" : "\(c.kg) kg" }
            let clubRule = "A barbell set of \(clubs.map { lb ? "\(Int($0.lb))" : $0.kg }.joined(separator: ", ")) \(units.load.rawValue)"
            out.append(make("plates", "Plate clubs", .stronger, .plateClub,
                            rule: female ? clubRule + "." : clubRule + ": one to four big plates a side.",
                            tiers: clubs.map { c in (c.lb * Units.kgPerLb * leeway, clubLabel(c), c.title) },
                            timeline: bestSoFar(barbellTop), text: { $0 > 0 ? "best " + loadText($0) : "No barbell lifts yet" }))
            let hands: [(lb: Double, kg: String)] = female ? [(30, "14"), (45, "20"), (60, "27.5")] : [(50, "22.5"), (70, "32.5"), (100, "45")]
            out.append(make("dumbbell", "Heavy hands", .stronger, .dumbbell, rule: "A set with a dumbbell this heavy.",
                            tiers: hands.map { h in (h.lb * Units.kgPerLb * leeway, lb ? "\(Int(h.lb))" : h.kg,
                                                     "\(lb ? "\(Int(h.lb)) lb" : "\(h.kg) kg") dumbbells") },
                            timeline: bestSoFar(dumbbellTop), text: { $0 > 0 ? "best " + loadText($0) : "Not yet" }))
            var mm = make("memory", "Muscle memory", .stronger, .rosette, rule: "Back to a lift's best after more than four weeks away from it.",
                          tiers: [(1, "Regained", "Muscle memory")], timeline: memory, text: { n($0) })
            mm.times = memory.count
            mm.progressText = memory.count == 1 ? "Once" : "\(memory.count) times"
            out.append(mm)
            var bw = make("bodyweight", "Your weight", .stronger, .patch(.scale), rule: "A full barbell lift at or above your body weight.",
                          tiers: [(1, "Body", "Lifted your body weight")], timeline: bodyHits, text: { n($0) })
            bw.hidden = log.bodyWeights.isEmpty && bodyHits.isEmpty
            out.append(bw)

            // Moving.
            // Women's ladder: 60% (still true to size: a small car, a shuttle bus, a short train, an
            // empty jumbo jet, a small cargo ship).
            let scale = female ? 0.6 : 1
            let objects: [(Double, String, Award.Icon)] = [(4_000 * scale, "a car", .car), (25_000 * scale, "a bus", .bus), (250_000 * scale, "a train", .train),
                                                          (1_000_000 * scale, "a jumbo jet", .jet), (10_000_000 * scale, "a cargo ship", .ship)]
            out.append(make("moved", "Weight moved", .moving, .coin, rule: "Load × reps, every work set added up.",
                            tiers: objects.map { ($0.0 * Units.kgPerLb, lb ? "\(short($0.0)) lb" : "\(short($0.0 * Units.kgPerLb)) kg", "Moved \($0.1)") },
                            timeline: cumulative(moved), text: { lb ? "\(short($0 / Units.kgPerLb)) lb" : "\(short($0)) kg" }, icons: objects.map(\.2)))
            let foot = s.flatMap { x in x.cardio.filter { ["run", "walk", "hike"].contains($0.modality) && Self.plausible($0) }.map { (x.day, $0.distanceM ?? 0) } }
            // One distance per tier whatever the units (set in miles; the marathon is a marathon).
            let footTiers: [Double] = [10 * 1609.344, 42_195, 100 * 1609.344, 250 * 1609.344, 500 * 1609.344, 1000 * 1609.344]
            out.append(make("foot", "On foot", .moving, .odometer, rule: "Running, walking and hiking, added up.",
                            tiers: footTiers.map { m in
                                let places = m == 42_195 ? 1 : 0
                                return (m - 1, distText(m, places: places), "\(distText(m, places: places)) on foot")
                            },
                            timeline: cumulative(foot), text: { distText($0) }))
            let runs = s.flatMap { x in x.cardio.filter { $0.modality == "run" && Self.plausible($0) }.map { (x.day, $0.distanceM ?? 0) } }
            let races: [(Double, String)] = [(5000, "5K"), (10000, "10K"), (21097.5, "Half"), (42195, "Marathon")]
            out.append(make("longrun", "Longest run", .moving, .bib, rule: "One run, in one go.",
                            // 1% short still counts: GPS rarely measures a 5K at exactly 5,000 m.
                            tiers: races.map { ($0.0 * 0.99, $0.1, $0.1 == "Half" ? "A half marathon" : $0.1 == "Marathon" ? "A marathon" : "A \($0.1) run") },
                            timeline: bestSoFar(runs), text: { $0 > 0 ? "best " + distText($0) : "No runs yet" }))
            let climbs = s.filter { $0.cardio.contains { $0.modality.contains("climb") || $0.modality.contains("boulder") } }
            out.append(make("climb", "Climbing", .moving, .patch(.mountain), rule: "Climbing sessions.",
                            tiers: [1, 10, 25, 50].map { (Double($0), "×\($0)", $0 == 1 ? "On the wall" : "\($0) climbs") },
                            timeline: cumulative(climbs.map { ($0.day, 1) }), text: { n($0) }))
            // Calories: every workout's (measured, else estimated), added up. Foods to scale.
            // Stretching counts too (owner, Dec 18).
            let kcal = log.sessions.filter { $0.day <= today }.compactMap { x in x.kcal.map { (x.day, $0) } }
            let foods: [(Double, String)] = [(2_000, "a large pizza"), (5_000, "a birthday cake"), (10_000, "a whole turkey"),
                                             (50_000, "a wedding cake"), (200_000, "a bathtub of ice cream")]
            var burned = make("kcal", "Calories burned", .moving, .label,
                              rule: "Active calories from every workout, added up. Apple Watch's number when it measured one, else the app's estimate.",
                              tiers: foods.map { ($0.0, n($0.0), "Burned \($0.1)") },
                              timeline: cumulative(kcal), text: { "\(n($0)) kcal" })
            burned.hidden = kcal.isEmpty
            out.append(burned)

            // Stretching: sessions of only stretches (owner, Dec 18).
            out.append(make("stretch", "Stretching", .moving, .patch(.stretch), rule: "Stretch sessions.",
                            tiers: [10, 25, 50, 100].map { (Double($0), "\($0)", "\($0) stretch sessions") },
                            timeline: cumulative(stretches.map { ($0.day, 1) }), text: { n($0) }))

            // Exploring.
            var houses: [(String, Double)] = []
            for (_, list) in byWeek {
                var hit = Set<String>()
                for x in list.sorted(by: { $0.startedAt < $1.startedAt }) {
                    for set in x.sets where !isMobility(set.exerciseId) {
                        let prim = Set(log.exercise(set.exerciseId)?.primaryMuscles ?? [])
                        for g in ProgressStats.groups where !g.muscles.isDisjoint(with: prim) { hit.insert(g.name) }
                    }
                    if hit.count == ProgressStats.groups.count { houses.append((x.day, 1)); break }
                }
            }
            out.append(make("fullhouse", "Full house", .exploring, .patch(.grid), rule: "Every muscle group in one week.",
                            tiers: [1, 10, 25, 52].map { (Double($0), $0 == 1 ? "All 6" : "×\($0)", $0 == 1 ? "A full house" : "\($0) full houses") },
                            timeline: cumulative(houses.sorted { $0.0 < $1.0 }), text: { n($0) }))
            out.append(make("explorer", "Explorer", .exploring, .patch(.compass), rule: "Different exercises trained (stretches aside).",
                            tiers: [10, 25, 50, 100].map { (Double($0), "\($0)", "\($0) exercises") },
                            timeline: cumulative(exercises), text: { n($0) }))
            out.append(make("programs", "Program done", .exploring, .cup, rule: "Programs finished, every week.",
                            tiers: [1, 3, 10].map { (Double($0), $0 == 1 ? "Done" : "×\($0)", $0 == 1 ? "A program finished" : "\($0) programs") },
                            timeline: cumulative(log.programsDone.map { ($0, 1) }), text: { n($0) }))
            out.append(make("hold", "Longest hold", .exploring, .stopwatch, rule: "One hold, in one go: a plank, a hang, a wall sit.",
                            tiers: [30, 60, 120].map { (Double($0), clock($0), "A \(clock($0)) hold") },
                            timeline: bestSoFar(holds), text: { $0 > 0 ? "best " + clock(Int($0)) : "No holds yet" }))
            var gyms = Set<String>(), gymLine: [(String, Double)] = []
            for x in s { if let g = x.gymId, gyms.insert(g).inserted { gymLine.append((x.day, Double(gyms.count))) } }
            out.append(make("passport", "Passport", .exploring, .stamp, rule: "Gyms you've trained at.",
                            tiers: [2, 3, 5].map { (Double($0), "\($0)", "\($0) gyms") },
                            timeline: gymLine, text: { "\(Int($0)) \(Int($0) == 1 ? "gym" : "gyms")" }))

            // Secrets: hidden until found.
            let sameDay = Dictionary(grouping: s, by: \.day).filter { $0.value.count > 1 }.keys.sorted()
            let hundred = s.filter { $0.sets.compactMap(\.reps).reduce(0, +) == 100 }.map(\.day)
            var wday = Calendar(identifier: .gregorian); wday.timeZone = calendar.timeZone
            let secrets: [(String, String, String, String, [String])] = [
                ("newyear", "New Year's Day", "Jan 1", "A workout on January 1.", s.map(\.day).filter { $0.hasSuffix("-01-01") }),
                ("leap", "Leap day", "Feb 29", "A workout on February 29.", s.map(\.day).filter { $0.hasSuffix("-02-29") }),
                ("double", "Double day", "2", "Two workouts in one day.", sameDay),
                ("hundred", "Round hundred", "100", "Exactly 100 reps in one workout.", hundred),
                ("friday13", "Friday the 13th", "13", "A workout on a Friday the 13th.",
                 s.map(\.day).filter { d in d.hasSuffix("-13") && calendar.date(d).map { wday.component(.weekday, from: $0) == 6 } == true }),
            ]
            for (id, name, mark, rule, days) in secrets {
                let first = days.sorted().first
                out.append(Award(id: id, name: name, group: .secret, art: first == nil ? .secret : .stamp,
                                 tiers: [.init(threshold: 1, mark: mark, title: name, metal: .gold)], rule: rule,
                                 earned: first.map { [$0] } ?? [], progress: first == nil ? 0 : 1, progressText: first == nil ? "Keep training" : "Found"))
            }
            return out
        }

        func bodyWeight(on day: String) -> Double? {
            log.bodyWeights.last { $0.day <= day }?.kg ?? log.bodyWeights.first?.kg
        }
        func num(_ v: Double) -> String { TrainingMath.number(TrainingMath.roundedLoad(v)) }
        func loadText(_ kg: Double) -> String { "\(num(units.load(fromKg: kg))) \(units.load.rawValue)" }
        func distText(_ m: Double, places: Int = 1) -> String {
            let v = units.distance(fromMeters: m)
            return "\(places == 0 ? n(v) : TrainingMath.number(v, places: places)) \(units.distance.rawValue)"
        }
        func short(_ v: Double) -> String {
            v >= 1_000_000 ? "\(TrainingMath.number(v / 1_000_000))M" : v >= 10_000 ? "\(Int((v / 1000).rounded()))k" : n(v)
        }
        func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    }
}
