import Foundation
import GRDB

/// Builds the training snapshot from the database. Fetching and computing are separate
/// so the computation can be tested with plain values.
public struct SnapshotBuilder: Sendable {
    public struct LoggedExercise: Sendable {
        public var record: SessionExercise
        public var sets: [SetLog]
    }

    public struct LoggedSession: Sendable {
        public var session: WorkoutSession
        public var exercises: [LoggedExercise]
        public var cardio: [CardioLog]
    }

    public struct Input: Sendable {
        public var units: Units = .metric
        public var profile = Profile()
        public var goals = Goals()
        public var schedule = SchedulePrefs()
        public var sharing = Sharing()
        public var gyms: [Gym] = []
        public var gymSettings: GymSettings?
        public var constraints: [ConstraintRecord] = []
        public var customExercises: [CustomExercise] = []
        public var sessions: [LoggedSession] = [] // any order
        public var plans: [PlanRecord] = []
        public var notes: [Note] = []
        public var bodyMetrics: [BodyMetric] = []
        /// Every body-fat value, however old: scans correct readings from years apart.
        public var bodyFat = BodyFat(rows: [])
        /// Estimated active calories of recent sessions, by id, when the body data allows.
        public var activeKcal: [String: Int] = [:]
        /// Sessions whose calories were measured.
        public var measuredKcal: Set<String> = []
        /// Workouts the user left out of a lift's trend, as "session/exercise": no estimate from them.
        public var leftOut: Set<String> = []
        /// The whole history, for the score and awards.
        public var log: TrainingLog?
        public init() {}
    }

    public var appVersion: String
    public var catalog: Catalog

    public init(appVersion: String, catalog: Catalog = .shared) {
        self.appVersion = appVersion
        self.catalog = catalog
    }

    // MARK: Fetch

    public static func fetchInput(_ db: Database, historyDays: Int = 760, now: Date = .now) throws -> Input {
        var input = Input()
        input.units = try AppDatabase.setting(db, .units, as: Units.self) ?? .metric
        input.profile = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
        input.goals = try AppDatabase.setting(db, .goals, as: Goals.self) ?? Goals()
        input.schedule = try AppDatabase.setting(db, .schedule, as: SchedulePrefs.self) ?? SchedulePrefs()
        input.sharing = try AppDatabase.setting(db, .sharing, as: Sharing.self) ?? Sharing()
        input.gymSettings = try AppDatabase.setting(db, .gymSettings, as: GymSettings.self)
        input.gyms = try Gym.filter(Column("archived_at") == nil).fetchAll(db)
        input.constraints = try ConstraintRecord.fetchAll(db)
        input.customExercises = try CustomExercise.fetchAll(db)
        input.leftOut = try TrendExclusion.keys(db)
        input.log = try TrainingLog.read(db)
        input.plans = try PlanRecord.order(Column("received_at").desc).limit(40).fetchAll(db)
        input.notes = try Note.order(Column("date").desc).limit(15).fetchAll(db)
        let since = now.addingTimeInterval(-Double(historyDays) * 86_400)
        input.bodyMetrics = try BodyMetric.filter(Column("date") >= ISO8601DateFormatter().string(from: since).prefix(10).description).fetchAll(db)
        input.bodyFat = BodyFat(rows: try BodyMetric.filter(Column("type") == "body_fat_pct").fetchAll(db))
        let twoWeeks = ISO8601DateFormatter().string(from: now.addingTimeInterval(-15 * 86_400)).prefix(10).description
        let recentIds = try String.fetchAll(db, sql: "SELECT id FROM session WHERE local_date >= ?", arguments: [twoWeeks])
        for (id, e) in try Calories.all(db, ids: recentIds) {
            input.activeKcal[id] = Int(e.total.rounded())
            if e.isMeasured { input.measuredKcal.insert(id) }
        }

        let sessions = try WorkoutSession.filter(Column("started_at") >= since).fetchAll(db)
        let ids = sessions.map(\.id)
        let exercises = try SessionExercise.filter(ids.contains(Column("session_id"))).fetchAll(db)
        let sets = try SetLog.filter(exercises.map(\.id).contains(Column("session_exercise_id"))).fetchAll(db)
        let cardio = try CardioLog.filter(ids.contains(Column("session_id"))).fetchAll(db)
        let setsByExercise = Dictionary(grouping: sets, by: \.sessionExerciseId)
        let exBySession = Dictionary(grouping: exercises, by: \.sessionId)
        let cardioBySession = Dictionary(grouping: cardio, by: \.sessionId)
        input.sessions = sessions.map { s in
            LoggedSession(
                session: s,
                exercises: (exBySession[s.id] ?? []).sorted { $0.position < $1.position }.map {
                    LoggedExercise(record: $0, sets: (setsByExercise[$0.id] ?? []).sorted { $0.position < $1.position })
                },
                cardio: (cardioBySession[s.id] ?? []).sorted { $0.position < $1.position }
            )
        }
        return input
    }

    public func build(_ db: AppDatabase, now: Date = .now, timeZone: TimeZone = .current) throws -> Snapshot {
        let input = try db.writer.read { try Self.fetchInput($0, now: now) }
        return build(input, now: now, timeZone: timeZone)
    }

    // MARK: Compute

    struct WorkSet {
        var date: String
        var at: Date
        var exerciseId: String
        var name: String
        var measure: Measure
        var primary: [String]
        var secondary: [String]
        var loadKg: Double?
        var reps: Int?
        var timeS: Int?
        var distanceM: Double?
        var rpe: Double?
        var sessionId: String
        /// Estimated 1RM in kg (bodyweight exercises include body weight, when known).
        var e1rmKg: Double?
    }

    public func build(_ input: Input, now: Date, timeZone: TimeZone) -> Snapshot {
        let cal = LocalCalendar(timeZone: timeZone)
        let today = cal.day(now)
        let units = input.units
        let custom = Dictionary(uniqueKeysWithValues: input.customExercises.map { ($0.id, $0) })
        let bodyWeightKg = input.bodyMetrics.filter { $0.type == "weight_kg" }.max { $0.date < $1.date }?.value
        let age = input.profile.birth_year.map { Calendar(identifier: .gregorian).component(.year, from: now) - $0 }

        func info(_ id: String) -> (name: String, measure: Measure, primary: [String], secondary: [String]) {
            if let c = custom[id] { return (c.name, c.measure, c.primaryMuscles, c.secondaryMuscles) }
            if let e = catalog.exercise(id) { return (e.name, e.measure, e.primary_muscles, e.secondary_muscles) }
            return (id, .loadReps, [], [])
        }
        let toUnits = { (kg: Double) in TrainingMath.roundedLoad(units.load(fromKg: kg)) }
        let daysAgo = { (day: String) -> Int in
            guard let d = cal.date(day), let t = cal.date(today) else { return .max }
            return Int((t.timeIntervalSince(d) / 86_400).rounded())
        }

        // Flatten working sets.
        let sessions = input.sessions.sorted { $0.session.startedAt > $1.session.startedAt }
        var work: [WorkSet] = []
        for s in sessions {
            for e in s.exercises {
                let i = info(e.record.exerciseId)
                for set in e.sets where !set.isWarmup {
                    var w = WorkSet(date: s.session.localDate, at: set.completedAt, exerciseId: e.record.exerciseId, name: i.name,
                                    measure: i.measure, primary: i.primary, secondary: i.secondary, loadKg: set.loadKg,
                                    reps: set.reps, timeS: set.timeS, distanceM: set.distanceM, rpe: set.rpe,
                                    sessionId: s.session.id)
                    if let reps = set.reps, !input.leftOut.contains(TrendExclusion.key(s.session.id, e.record.exerciseId)) {
                        if i.measure == .loadReps, let l = set.loadKg {
                            w.e1rmKg = TrainingMath.e1rm(load: l, reps: reps, rpe: set.rpe)
                        } else if i.measure == .bodyweight, let bw = bodyWeightKg {
                            w.e1rmKg = TrainingMath.e1rm(load: bw + (set.loadKg ?? 0), reps: reps, rpe: set.rpe)
                        }
                    }
                    work.append(w)
                }
            }
        }
        func setString(_ w: WorkSet) -> String {
            TrainingMath.setString(measure: w.measure, load: w.loadKg.map { units.load(fromKg: $0) }, reps: w.reps,
                                   timeS: w.timeS, distanceM: w.distanceM, rpe: w.rpe)
        }
        /// Reported e1RM in the user's units. For bodyweight exercises it's the added-load equivalent's total.
        func e1rmOut(_ kg: Double) -> Double { toUnits(kg) }

        // Heart-rate zones for imported cardio without RPE.
        let hrProfile: HeartRateProfile? = input.profile.heart_rate ?? age.map {
            HeartRateProfile(max_bpm: TrainingMath.estimatedMaxHr(age: $0), max_source: "estimated",
                             resting_bpm: Self.average(input.bodyMetrics, "resting_hr", lastDays: 30, today: today, cal: cal))
        }

        // MARK: recovery
        let recoveryOut: [Snapshot.MuscleRecovery] = catalog.vocab.muscle_groups.map { m in
            var residual = 0.0
            var sets7 = 0.0
            var last: String?
            let large: Set = ["quads", "hamstrings", "glutes", "lower_back", "lats", "chest", "upper_back"]
            let halfLife = large.contains(m.id) ? 36.0 : 24.0
            for w in work {
                let weight = w.primary.contains(m.id) ? 1.0 : w.secondary.contains(m.id) ? 0.5 : 0
                guard weight > 0 else { continue }
                let hours = now.timeIntervalSince(w.at) / 3600
                if hours < 7 * 24 { sets7 += weight }
                if hours < 7 * 24 { residual += weight * pow(0.5, hours / halfLife) }
                if last == nil || w.date > last! { last = w.date }
            }
            for s in sessions {
                for c in s.cardio {
                    let legs: Set = ["quads", "hamstrings", "glutes", "calves"]
                    let rowing: Set = ["upper_back", "lats", "quads", "glutes"]
                    let hit = ["run", "hike", "stair"].contains(c.modality) ? legs
                        : c.modality == "bike" ? ["quads", "glutes"]
                        : ["row", "ski_erg"].contains(c.modality) ? rowing : []
                    guard hit.contains(m.id) else { continue }
                    let hours = now.timeIntervalSince(s.session.endedAt ?? s.session.startedAt) / 3600
                    guard hours < 7 * 24 else { continue }
                    let intensity = (c.rpe ?? hrProfile.flatMap { p in c.avgHr.map { TrainingMath.rpe(avgHr: $0, zones: p.zones) } } ?? 5) / 10
                    residual += Double(c.durationS) / 60 / 15 * intensity * pow(0.5, hours / halfLife)
                    if last == nil || s.session.localDate > last! { last = s.session.localDate }
                }
            }
            return .init(muscle: m.id, recovery_pct: Int(max(0, min(100, 100 - residual * 8)).rounded()),
                         last_trained: last, hard_sets_7d: (sets7 * 2).rounded() / 2)
        }

        // MARK: training load (session RPE × minutes)
        var acute = 0.0, chronic = 0.0, acuteStrength = 0.0, estimatedLoad = 0.0
        for s in sessions {
            let d = daysAgo(s.session.localDate)
            guard d < 28 else { continue }
            let minutes = Self.minutes(s)
            var rpe = s.session.sessionRpe
            var estimated = false
            if rpe == nil {
                estimated = true
                if let p = hrProfile, let hr = s.cardio.compactMap(\.avgHr).first { rpe = TrainingMath.rpe(avgHr: hr, zones: p.zones) }
                else { rpe = s.exercises.isEmpty ? 5 : 7 }
            }
            let load = minutes * rpe!
            chronic += load
            if d < 7 {
                acute += load
                if !s.exercises.isEmpty { acuteStrength += load }
                if estimated { estimatedLoad += load }
            }
        }
        let chronicWeekly = chronic / 4
        let trainingLoad = Snapshot.TrainingLoad(
            acute_7d: acute.rounded(), chronic_28d: chronicWeekly.rounded(),
            ratio: chronicWeekly > 0 ? ((acute / chronicWeekly) * 100).rounded() / 100 : 0,
            strength_share_pct: acute > 0 ? Int((acuteStrength / acute * 100).rounded()) : 0,
            estimated_pct: acute > 0 ? Int((estimatedLoad / acute * 100).rounded()) : 0)

        // MARK: recent sessions (14 days, ≤ 12)
        let recent: [Snapshot.SessionSummary] = sessions.filter { daysAgo($0.session.localDate) < 14 }.prefix(12).map { s in
            .init(id: s.session.id, date: s.session.localDate, name: s.session.name,
                  duration_min: Int(Self.minutes(s).rounded()),
                  kind: Self.isStretch(s) ? "stretch" : s.exercises.isEmpty ? "cardio" : s.cardio.isEmpty ? "strength" : "mixed",
                  source: s.session.source, plan_id: s.session.planId, session_rpe: s.session.sessionRpe,
                  notes: s.session.notes.map { String($0.prefix(280)) },
                  active_kcal: input.activeKcal[s.session.id],
                  active_kcal_measured: input.measuredKcal.contains(s.session.id) ? true : nil,
                  cardio: s.cardio.isEmpty ? nil : s.cardio.map { cardioOut($0, units) },
                  exercises: s.exercises.map { e in
                      let i = info(e.record.exerciseId)
                      return .init(exercise_id: e.record.exerciseId, name: i.name, measure: i.measure,
                                   sets: work.filter { $0.sessionId == s.session.id && $0.exerciseId == e.record.exerciseId }
                                       .reversed().map(setString),
                                   substituted_for: e.record.substitutedFor)
                  })
        }

        // MARK: exercise stats (180 days, ≤ 60)
        let byExercise = Dictionary(grouping: work.filter { daysAgo($0.date) < 180 }, by: \.exerciseId)
        var stats: [Snapshot.ExerciseStat] = byExercise.compactMap { id, sets in
            let i = info(id)
            let byDay = Dictionary(grouping: sets, by: \.date)
            let days = byDay.keys.sorted(by: >)
            guard let lastDay = days.first else { return nil }
            func best(_ ss: [WorkSet]) -> WorkSet? {
                ss.max { ($0.e1rmKg ?? Double($0.reps ?? $0.timeS ?? 0)) < ($1.e1rmKg ?? Double($1.reps ?? $1.timeS ?? 0)) }
            }
            let dayBest = days.map { (day: $0, e1rm: byDay[$0]!.compactMap(\.e1rmKg).max()) }
            let current = dayBest.prefix(3).compactMap(\.e1rm).max()
            let weeksAgo = dayBest.filter { (49...70).contains(daysAgo($0.day)) }.compactMap(\.e1rm).max()
            let change = current.flatMap { c in weeksAgo.map { ((c - $0) / $0 * 1000).rounded() / 10 } }
            let lastFour = dayBest.prefix(4).compactMap(\.e1rm)
            let before = dayBest.dropFirst(4).compactMap(\.e1rm).max()
            let stalled = lastFour.count == 4 && before != nil && (lastFour.max() ?? 0) <= before!
            return .init(exercise_id: id, name: i.name, primary_muscles: i.primary, measure: i.measure,
                         last_performed: lastDay,
                         exposures_90d: days.filter { daysAgo($0) < 90 }.count,
                         e1rm: current.map(e1rmOut), e1rm_change_8w_pct: change,
                         last_top_set: best(byDay[lastDay]!).map(setString) ?? "",
                         best_set_180d: best(sets).map(setString) ?? "",
                         stalled: stalled)
        }
        stats.sort { ($0.last_performed, $0.exposures_90d) > ($1.last_performed, $1.exposures_90d) }
        stats = Array(stats.prefix(60))

        // MARK: weekly volume (12 weeks)
        let thisWeek = cal.weekStart(today)
        let weeks = (0..<12).map { cal.adding(days: -7 * $0, to: thisWeek) }
        let volume: [Snapshot.WeeklyVolume] = weeks.map { wk in
            let end = cal.adding(days: 7, to: wk)
            let inWeek = work.filter { $0.date >= wk && $0.date < end }
            var byMuscle: [String: Double] = [:]
            for w in inWeek {
                for m in w.primary { byMuscle[m, default: 0] += 1 }
                for m in w.secondary { byMuscle[m, default: 0] += 0.5 }
            }
            let sessionCount = Set(sessions.filter { $0.session.localDate >= wk && $0.session.localDate < end && !$0.exercises.isEmpty }.map(\.session.id)).count
            return .init(week_start: wk, sessions: sessionCount, hard_sets: Double(inWeek.count), sets_by_muscle: byMuscle)
        }

        // MARK: conditioning
        let cardioDays = sessions.flatMap { s in s.cardio.map { (day: s.session.localDate, c: $0) } }
        let conditioning: Snapshot.Conditioning? = cardioDays.isEmpty ? nil : {
            let weekly: [Snapshot.Conditioning.Week] = weeks.map { wk in
                let end = cal.adding(days: 7, to: wk)
                let inWeek = cardioDays.filter { $0.day >= wk && $0.day < end }
                var minutes: [String: Double] = [:], distance: [String: Double] = [:], zones = [Double](repeating: 0, count: 5)
                for (_, c) in inWeek {
                    minutes[c.modality, default: 0] += (Double(c.durationS) / 60).rounded()
                    if let m = c.distanceM { distance[c.modality, default: 0] += Self.cardioDistance(m, c.modality, units) }
                    for (i, z) in (c.zoneMinutes ?? []).prefix(5).enumerated() { zones[i] += z }
                }
                return .init(week_start: wk, minutes_by_modality: minutes,
                             distance_by_modality: distance.isEmpty ? nil : distance.mapValues { ($0 * 10).rounded() / 10 },
                             zone_minutes: zones.map { $0.rounded() })
            }
            let byModality: [Snapshot.Conditioning.ByModality] = Dictionary(grouping: cardioDays.filter { daysAgo($0.day) < 180 }, by: \.c.modality)
                .map { modality, list in
                    let recent = list.filter { daysAgo($0.day) < 28 }
                    let longest = recent.max { $0.c.durationS < $1.c.durationS }
                    let easy = list.filter { daysAgo($0.day) < 56 && ($0.c.zoneMinutes.map { z in (z.prefix(2).reduce(0, +)) >= z.reduce(0, +) * 0.7 } ?? false) }
                        .compactMap { x -> Double? in x.c.distanceM.map { Double(x.c.durationS) / Self.cardioDistance($0, modality, units, perPaceUnit: true) } }
                        .sorted()
                    return .init(modality: modality, sessions_28d: recent.count,
                                 minutes_28d: recent.reduce(0) { $0 + Double($1.c.durationS) / 60 }.rounded(),
                                 longest_28d: longest.map { .init(duration_s: $0.c.durationS, distance: $0.c.distanceM.map { (Self.cardioDistance($0, modality, units) * 10).rounded() / 10 }, date: $0.day) },
                                 typical_easy_pace: easy.isEmpty ? nil : TrainingMath.pace(seconds: easy[easy.count / 2], per: Self.paceUnit(modality, units)),
                                 bests_180d: nil)
                }
                .sorted { $0.minutes_28d > $1.minutes_28d }
            let vo2 = input.bodyMetrics.filter { $0.type == "vo2max" }.sorted { $0.date > $1.date }
            return .init(weekly: weekly, by_modality: byModality,
                         vo2max: vo2.first.map { latest in
                             let old = vo2.first { daysAgo($0.date) >= 90 }
                             return .init(latest: latest.value, date: latest.date, change_90d: old.map { ((latest.value - $0.value) * 10).rounded() / 10 })
                         })
        }()

        // MARK: long term
        let allDays = Set(sessions.map(\.session.localDate)).sorted()
        let keyLifts = Dictionary(grouping: work.filter { $0.e1rmKg != nil }, by: \.exerciseId)
            .sorted { $0.value.count > $1.value.count }.prefix(8).map(\.key)
        let months = (0..<24).compactMap { i -> String? in
            guard let d = cal.date(today), let m = cal.calendar.date(byAdding: .month, value: -i, to: d) else { return nil }
            return String(cal.day(m).prefix(7))
        }
        let monthly: [Snapshot.LongTerm.Month] = months.compactMap { m in
            let inMonth = sessions.filter { $0.session.localDate.hasPrefix(m) }
            guard !inMonth.isEmpty else { return nil }
            var top: [String: Double] = [:]
            for id in keyLifts {
                if let best = work.filter({ $0.exerciseId == id && $0.date.hasPrefix(m) }).compactMap(\.e1rmKg).max() { top[id] = e1rmOut(best) }
            }
            return .init(month: m, sessions: inMonth.count, top_e1rm: top)
        }
        let prs: [Snapshot.LongTerm.PR] = Dictionary(grouping: work.filter { $0.e1rmKg != nil }, by: \.exerciseId)
            .compactMap { id, sets in sets.max { $0.e1rmKg! < $1.e1rmKg! }.map { ($0, id) } }
            .sorted { $0.0.e1rmKg! > $1.0.e1rmKg! }
            .prefix(15)
            .map { w, id in .init(exercise_id: id, name: w.name, e1rm: e1rmOut(w.e1rmKg!), set: setString(w), date: w.date) }

        // MARK: gyms
        let liveGyms = input.gyms.filter { $0.temporaryUntil.map { $0 >= today } ?? true }
        let defaultGym = input.gymSettings?.default_gym_id ?? liveGyms.first?.id ?? ""
        let gymsOut = Snapshot.GymsOut(
            default_gym_id: defaultGym,
            by_day: input.gymSettings?.by_day.filter { day in liveGyms.contains { $0.id == day.value } }.nilIfEmpty,
            gyms: liveGyms.map { .init(id: $0.id, name: $0.name, items: $0.items, weights: $0.weights, notes: $0.notes,
                                       temporary_from: $0.temporaryFrom, temporary_until: $0.temporaryUntil, updated_by: $0.updatedBy,
                                       updated_at: cal.timestamp($0.updatedAt)) })

        // MARK: program and plan outcomes
        let program: Snapshot.ProgramOut? = input.plans.first { $0.kind == "program" && $0.status == "active" }.flatMap { p in
            guard case .object(let o) = p.payload["program"] ?? .null,
                  case .string(let name) = o["name"] ?? .null,
                  case .string(let start) = o["start_date"] ?? .null,
                  case .string(let split) = o["split"] ?? .null else { return nil }
            let weeksList: [JSONValue] = { if case .array(let a) = o["weeks"] ?? .null { return a }; return [] }()
            let week = p.programPlan?.week(of: today, calendar: cal) ?? max(1, (daysAgo(start) / 7) + 1)
            var phase: String?
            if week <= weeksList.count, case .string(let ph) = weeksList[week - 1]["phase"] ?? .null { phase = ph }
            var intent: String?
            if case .string(let i) = o["intent"] ?? .null { intent = i }
            // How far each automatically growing cardio block has come (#cardio-growth).
            let growth: [Snapshot.CardioGrowth] = (p.programPlan.map { plan in
                (plan.cardio_progress ?? [:]).sorted { $0.key < $1.key }.compactMap { key, progress -> Snapshot.CardioGrowth? in
                    let parts = key.split(separator: ":")
                    guard parts.count == 2, let k = Int(parts[1]),
                          let t = plan.templates.first(where: { $0.ref == String(parts[0]) }), t.blocks.indices.contains(k) else { return nil }
                    let b = t.blocks[k].scalingCardio(by: progress.factor)
                    return .init(template: t.ref, session: t.name, modality: b.modality ?? "cardio",
                                 factor: (progress.factor * 100).rounded() / 100,
                                 minutes_now: b.segments.flatMap { CardioPlanText.seconds($0) }.map { Int((Double($0) / 60).rounded()) },
                                 max_minutes: b.max_minutes,
                                 distance_now: b.segments.flatMap { Block.distance($0) }.map { ($0 * 10).rounded() / 10 },
                                 max_distance: b.max_distance)
                }
            }) ?? []
            return .init(id: p.id, name: name, created_by: "assistant", started: start, week: week,
                         total_weeks: weeksList.isEmpty ? nil : weeksList.count, phase: phase, split: split, intent: intent,
                         cardio_growth: growth.isEmpty ? nil : growth)
        }
        let outcomes: [Snapshot.PlanOutcome] = input.plans.filter { $0.kind == "plan" }.prefix(10).map { p in
            var name = "Plan"
            if case .array(let ss) = p.payload["plan"]?["sessions"] ?? .null, case .string(let n) = ss.first?["name"] ?? .null { name = n }
            let status = ["inbox", "scheduled"].contains(p.status) ? "delivered" : p.status
            return .init(plan_id: p.id, created_at: cal.timestamp(p.receivedAt), name: name, status: status,
                         session_id: p.completedSessionId, completion_pct: p.completionPct, substitutions: p.substitutions,
                         feedback: p.feedback)
        }

        // MARK: score and awards
        let standing = input.log.map { Self.standing($0, units: units, target: input.schedule.target_sessions_per_week, today: today, cal: cal, sex: input.profile.sex) }

        // MARK: body
        var body: Snapshot.BodyOut? = input.sharing.body ? Self.body(input.bodyMetrics, units: units, today: today, cal: cal) : nil
        if input.sharing.body, let fat = Self.bodyFat(input.bodyFat, today: today) {
            if body == nil { body = Snapshot.BodyOut() }
            body?.body_fat = fat
        }

        let goals = input.goals
        return Snapshot(
            snapshot_id: ULID.make(now),
            as_of: cal.timestamp(now),
            timezone: timeZone.identifier,
            app_version: appVersion,
            units: units,
            sharing: ["body": input.sharing.body, "notes": input.sharing.notes],
            profile: .init(age_years: age, sex: input.profile.sex, height_cm: input.profile.height_cm,
                           experience: input.profile.experience, training_age_years: input.profile.training_age_years,
                           cardio_experience: input.profile.cardio_experience,
                           heart_rate: hrProfile.map { .init(max_bpm: $0.max_bpm, max_source: $0.max_source, resting_bpm: $0.resting_bpm,
                                                             zone_model: $0.zoneModel, zones: $0.zones) }),
            goals: .init(primary: goals.primary, secondary: goals.secondary.nilIfEmpty, focus_muscles: goals.focus_muscles.nilIfEmpty,
                         target_lifts: goals.target_lifts.map { .init(exercise_id: $0.exercise_id, name: info($0.exercise_id).name,
                                                                       target_e1rm: toUnits($0.target_e1rm_kg), by: $0.by) }.nilIfEmpty,
                         target_events: goals.target_events.map { .init(modality: $0.modality, description: $0.description,
                                                                         distance: $0.distance_m.map { (Self.cardioDistance($0, $0 > 0 ? "run" : "run", units) * 100).rounded() / 100 },
                                                                         target_time_s: $0.target_time_s, date: $0.date) }.nilIfEmpty,
                         notes: goals.notes),
            constraints: input.constraints.filter { $0.until.map { $0 >= today } ?? true }.prefix(20).map {
                .init(id: $0.id, kind: $0.kind, description: $0.description, muscles: $0.muscles.nilIfEmpty, exercise_ids: $0.exerciseIds.nilIfEmpty,
                      severity: $0.severity, since: $0.since, until: $0.until)
            },
            gyms: gymsOut,
            schedule: .init(target_sessions_per_week: input.schedule.target_sessions_per_week,
                            preferred_days: input.schedule.preferred_days.nilIfEmpty,
                            session_minutes: input.schedule.session_minutes,
                            last_session_date: allDays.last,
                            // Workouts only: stretch sessions aren't workout days.
                            sessions_last_7d: sessions.filter { daysAgo($0.session.localDate) < 7 && !Self.isStretch($0) }.count,
                            sessions_last_28d: sessions.filter { daysAgo($0.session.localDate) < 28 && !Self.isStretch($0) }.count,
                            stretch_sessions_last_28d: sessions.filter { daysAgo($0.session.localDate) < 28 && Self.isStretch($0) }.count),
            body: body,
            recovery: recoveryOut,
            training_load: trainingLoad,
            recent_sessions: recent,
            exercise_stats: stats,
            volume_history: volume,
            conditioning: conditioning,
            long_term: .init(first_session_date: allDays.first, total_sessions: sessions.count, monthly: monthly, all_time_prs: Array(prs),
                             score: standing?.score, awards: standing?.awards),
            program: program,
            plan_outcomes: outcomes,
            notes: input.sharing.notes ? input.notes.map { .init(id: $0.id, date: $0.date, text: String($0.text.prefix(280)), tags: $0.tags.nilIfEmpty) } : nil,
            custom_exercises: input.customExercises.prefix(100).map {
                .init(id: $0.id, name: $0.name, pattern: $0.pattern, measure: $0.measure, primary_muscles: $0.primaryMuscles,
                      secondary_muscles: $0.secondaryMuscles.nilIfEmpty, equipment: $0.equipment,
                      equipment_alternatives: $0.equipmentAlternatives.nilIfEmpty, added_by: $0.addedBy)
            },
            recent_encouragement: Self.recentEncouragement(input.plans).nilIfEmpty,
            recent_encouragement_plans: Self.encouragementByPlan(input.plans).nilIfEmpty
        )
    }

    // MARK: helpers

    /// Lines of encouragement from the plans and programs received, newest first, up to 40.
    static func recentEncouragement(_ plans: [PlanRecord]) -> [String] {
        let lines = plans.sorted { $0.receivedAt > $1.receivedAt }.flatMap { p -> [String] in
            if let plan = p.workoutPlan { return plan.sessions.compactMap(\.encouragement) }
            if let program = p.programPlan { return program.weeks.flatMap { $0.encouragement ?? [] } }
            return []
        }
        return Array(lines.prefix(40))
    }

    /// Recent plans' lines (the same 40 as `recentEncouragement`), by plan id, newest first.
    static func encouragementByPlan(_ plans: [PlanRecord]) -> [Snapshot.EncouragementLines] {
        var left = 40
        var out: [Snapshot.EncouragementLines] = []
        for p in plans.sorted(by: { $0.receivedAt > $1.receivedAt }) where left > 0 {
            let lines = p.workoutPlan.map { $0.sessions.compactMap(\.encouragement) } ?? p.programPlan.map { $0.weeks.flatMap { $0.encouragement ?? [] } } ?? []
            guard !lines.isEmpty else { continue }
            out.append(.init(plan_id: p.id, lines: Array(lines.prefix(left))))
            left -= lines.count
        }
        return out
    }

    static func isStretch(_ s: LoggedSession) -> Bool {
        Stretching.isStretchSession(exerciseIds: s.exercises.map(\.record.exerciseId), hasCardio: !s.cardio.isEmpty)
    }

    static func minutes(_ s: LoggedSession) -> Double {
        if let active = s.session.activeSeconds { return max(1, active / 60) }
        let cardio = s.cardio.reduce(0) { $0 + Double($1.durationS) } / 60
        if cardio > 0 && s.exercises.isEmpty { return cardio }
        let sets = s.exercises.reduce(0) { $0 + $1.sets.count }
        return max(cardio, Double(sets) * 2.5) // rough fallback: ~2.5 min per set incl. rest
    }

    static func standing(_ log: TrainingLog, units: Units, target: Int, today: String, cal: LocalCalendar, sex: String? = nil)
        -> (score: Snapshot.LongTerm.ScoreOut?, awards: Snapshot.LongTerm.AwardsOut?) {
        let score = Score.compute(log, today: today, calendar: cal)
        let awards = AwardBook.compute(log, score: score, units: units, targetPerWeek: target, today: today, calendar: cal, sex: sex)
        let scoreOut = score.flatMap { s -> Snapshot.LongTerm.ScoreOut? in
            guard let best = s.best else { return nil }
            let before = s.value(on: cal.adding(days: -28, to: today)) ?? Score.start
            return .init(about: "Strength only. Starts at 1,000 at the user's first lift; 1,100 = 10% stronger. A chained index of estimated 1-rep maxes, weighted by what they train most in the last 12 weeks; cardio is tracked separately as minutes a week. Ranks are plate colours: a plate goes on when the score reaches its number and comes off after 12 weeks in a row under it; rank is the highest plate on now.",
                         now: Int(s.current.rounded()), best: Int(best.value.rounded()), best_date: best.day, rank: s.held.name,
                         change_28d: Int((s.current - before).rounded()),
                         last_workout_change: s.lastWorkout.map { Int($0.change.rounded()) })
        }
        let since = cal.adding(days: -60, to: today)
        var recent: [Snapshot.LongTerm.AwardsOut.Earned] = []
        for a in awards where !a.hidden {
            for (i, day) in a.earned.enumerated() where day >= since {
                recent.append(.init(award: a.name, tier: a.tiers[i].title, metal: a.tiers[i].metal.rawValue, date: day))
            }
        }
        let closest = awards.filter { !$0.hidden && $0.group != .secret && $0.next != nil && $0.progress > 0 && $0.times == 0 && $0.id != "rank" }
            .sorted { $0.fraction > $1.fraction }.prefix(3)
            .map { Snapshot.LongTerm.AwardsOut.Next(award: $0.name, next: $0.next!.title, progress: $0.progressText) }
        let awardsOut = Snapshot.LongTerm.AwardsOut(earned: AwardBook.earnedCount(awards), total: AwardBook.total(awards),
                                                     recent: Array(recent.sorted { $0.date > $1.date }.prefix(10)), closest: Array(closest))
        return (scoreOut, awardsOut)
    }

    static func paceUnit(_ modality: String, _ units: Units) -> String {
        switch modality {
        case "row", "ski_erg": return "500m"
        case "swim": return units.swim_distance == .m ? "100m" : "100yd"
        default: return units.distance == .km ? "km" : "mi"
        }
    }

    /// Distance in the unit the snapshot reports for this modality, or pace units when asked.
    static func cardioDistance(_ meters: Double, _ modality: String, _ units: Units, perPaceUnit: Bool = false) -> Double {
        switch modality {
        case "row", "ski_erg": return perPaceUnit ? meters / 500 : meters
        case "swim":
            let unit = units.swim_distance == .m ? meters : meters / 0.9144
            return perPaceUnit ? unit / 100 : unit
        default: return units.distance(fromMeters: meters)
        }
    }

    func cardioOut(_ c: CardioLog, _ units: Units) -> Snapshot.CardioBlockOut {
        let dist = c.distanceM.map { Self.cardioDistance($0, c.modality, units) }
        let pace = c.distanceM.flatMap { m -> String? in
            let per = Self.cardioDistance(m, c.modality, units, perPaceUnit: true)
            return per > 0 ? TrainingMath.pace(seconds: Double(c.durationS) / per, per: Self.paceUnit(c.modality, units)) : nil
        }
        return .init(modality: c.modality, indoor: c.indoor, duration_s: c.durationS, distance: dist.map { ($0 * 100).rounded() / 100 },
                     pace: pace, avg_hr: c.avgHr, max_hr: c.maxHr, zone_minutes: c.zoneMinutes, elevation_gain_m: c.elevationGainM,
                     avg_power_w: c.avgPowerW, incline_pct: c.inclinePct, rpe: c.rpe, intervals: c.intervals,
                     resistance: c.resistance, climbs: c.climbs)
    }

    static func average(_ metrics: [BodyMetric], _ type: String, lastDays: Int, today: String, cal: LocalCalendar) -> Double? {
        let from = cal.adding(days: -lastDays, to: today)
        let values = metrics.filter { $0.type == type && $0.date > from }.map(\.value)
        return values.isEmpty ? nil : (values.reduce(0, +) / Double(values.count)).rounded()
    }

    static func bodyFat(_ fat: BodyFat, today: String) -> Snapshot.BodyOut.BodyFatOut? {
        guard let w = fat.latest else { return nil }
        let one = { (v: Double) in (v * 10).rounded() / 10 }
        let scan = fat.latestScan.map { s in
            Snapshot.BodyOut.BodyFatOut.Scan(kind: s.kind.rawValue, value: s.value, date: s.date,
                                              days_ago: CivilDay.number(today) - CivilDay.number(s.date),
                                              offsets: Dictionary(s.offsets.map { ($0.key.rawValue, one($0.value)) }, uniquingKeysWith: { a, _ in a }))
        }
        return .init(estimate: one(w.estimate), plus_minus: one(w.margin), week: w.start,
                     readings: w.readings.map { .init(method: $0.method.rawValue, date: $0.date, measured: one($0.measured), corrected: $0.corrected.map(one)) },
                     scan: scan, apart: w.apart.map(one))
    }

    static func body(_ m: [BodyMetric], units: Units, today: String, cal: LocalCalendar) -> Snapshot.BodyOut? {
        // Same day, calipers beat a tape estimate.
        func latest(_ type: String) -> BodyMetric? {
            m.filter { $0.type == type }.max { ($0.date, $0.source == "caliper" ? 1 : 0) < ($1.date, $1.source == "caliper" ? 1 : 0) }
        }
        func oneDecimal(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        func averages(_ type: String) -> Snapshot.BodyOut.Averages? {
            guard let a7 = average(m, type, lastDays: 7, today: today, cal: cal),
                  let a30 = average(m, type, lastDays: 30, today: today, cal: cal) else { return nil }
            return Snapshot.BodyOut.Averages(avg_7d: a7, baseline_30d: a30)
        }
        var out = Snapshot.BodyOut()
        if let w = latest("weight_kg") {
            let cutoff = cal.adding(days: -30, to: today)
            let monthAgo: BodyMetric? = m.filter { $0.type == "weight_kg" && $0.date <= cutoff }.max { $0.date < $1.date }
            let now: Double = units.bodyWeight(fromKg: w.value)
            var change: Double?
            if let old = monthAgo { change = oneDecimal(now - units.bodyWeight(fromKg: old.value)) }
            out.weight = Snapshot.BodyOut.Weight(latest: oneDecimal(now), date: w.date, change_30d: change)
        }
        if let f = latest("body_fat_pct") { out.body_fat_pct = Snapshot.BodyOut.Latest(latest: f.value, date: f.date, source: f.source) }
        // Tape measurements, in cm (#12).
        if let v = latest("neck_cm") { out.neck_cm = Snapshot.BodyOut.Latest(latest: v.value, date: v.date) }
        if let v = latest("waist_cm") { out.waist_cm = Snapshot.BodyOut.Latest(latest: v.value, date: v.date) }
        if let v = latest("hips_cm") { out.hips_cm = Snapshot.BodyOut.Latest(latest: v.value, date: v.date) }
        out.resting_hr = averages("resting_hr")
        out.hrv_ms = averages("hrv_ms")
        if let s7 = average(m, "sleep_hours", lastDays: 7, today: today, cal: cal) {
            out.sleep_hours = Snapshot.BodyOut.Sleep(last_night: latest("sleep_hours")?.value, avg_7d: s7)
        }
        return out == Snapshot.BodyOut() ? nil : out
    }
}

extension Collection {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
