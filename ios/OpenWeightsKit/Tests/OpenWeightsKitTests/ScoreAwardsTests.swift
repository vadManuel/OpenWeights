import Foundation
import Testing
@testable import OpenWeightsKit

private let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)

/// A workout on a day: (exercise, kg, reps) sets, at noon UTC unless an hour is given.
private func w(_ day: String, _ sets: [(String, Double, Int)], hour: Int = 12, cardio: [TrainingLog.Cardio] = [],
               gym: String? = nil, plan: String? = nil) -> TrainingLog.Session {
    let date = cal.date(day)!.addingTimeInterval(Double(hour) * 3600)
    return .init(id: "\(day)-\(hour)", day: day, startedAt: date, gymId: gym, planId: plan,
                 sets: sets.map { .init(exerciseId: $0.0, loadKg: $0.1, reps: $0.2, timeS: nil, rpe: 9, counts: true) }, cardio: cardio)
}

/// Weekly workouts from a Monday, n weeks.
private func weekly(from: String, _ n: Int, _ sets: (Int) -> [(String, Double, Int)]) -> [TrainingLog.Session] {
    (0..<n).map { w(cal.adding(days: 7 * $0, to: from), sets($0)) }
}

struct ScoreTests {
    @Test func dayNumbersMatchTheCalendar() {
        var day = "1999-12-25"
        for _ in 0..<12_000 {
            let n = CivilDay.number(day)
            #expect(CivilDay.string(n) == day)
            #expect(CivilDay.string(CivilDay.weekStart(n)) == cal.weekStart(day))
            #expect(CivilDay.number(cal.adding(days: 1, to: day)) == n + 1)
            day = cal.adding(days: 3, to: day)
        }
    }

    @Test func startsAtAThousandAndTracksStrength() throws {
        // Bench up 10% over the weeks: the score ends 10% up.
        let log = TrainingLog(sessions: weekly(from: "2026-01-05", 6) { i in [("barbell_bench_press", 100 + 2 * Double(i), 5)] })
        let score = try #require(Score.compute(log, today: "2026-02-10", calendar: cal))
        #expect(score.first?.value == 1000)
        #expect(abs(score.current - 1100) < 1)
        #expect(score.rank == .white)
    }

    @Test func aNewLiftJoinsWithoutAJumpAndWeightsByHowOftenItsDone() throws {
        // Bench every week; a heavy leg press joins in week 3 and never changes.
        let log = TrainingLog(sessions: weekly(from: "2026-01-05", 5) { i in
            [("barbell_bench_press", 100 + 5 * Double(i), 5)] + (i >= 2 ? [("leg_press", 300, 8)] : [])
        })
        let score = try #require(Score.compute(log, today: "2026-02-05", calendar: cal))
        let values = score.points.filter(\.workout).map(\.value)
        // Weeks 1–2: bench alone (+5%). From week 3, half the basket is a flat leg press.
        #expect(abs(values[1] - 1050) < 1)
        #expect(values[2] > values[1] && values[2] < values[1] * 1.05)
        #expect(score.byArea(since: nil).first?.name == "Push")
    }

    @Test func timeOffHoldsThreeWeeksThenSlipsSlowlyThenHolds() throws {
        let log = TrainingLog(sessions: weekly(from: "2026-01-05", 3) { _ in [("lat_pulldown", 80, 8)] })
        let lastWorkout = "2026-01-19"
        let score = try #require(Score.compute(log, today: "2026-09-01", calendar: cal))
        #expect(score.value(on: cal.adding(days: 21, to: lastWorkout)) == 1000)
        // About 1% a week from week 3 until it leaves the last 12 weeks, then it holds.
        let held = 1000 * pow(0.99, 8.0)
        #expect(abs(score.value(on: cal.adding(days: 84, to: lastWorkout))! - held) < 2)
        #expect(abs(score.current - held) < 2)
    }

    @Test func aLiftYouStopDoingStopsDraggingIt() throws {
        // Bench and squat for 8 weeks, then bench alone (flat) for 30 weeks.
        let sessions = weekly(from: "2026-01-05", 38) { i in
            [("barbell_bench_press", 100, 5)] + (i < 8 ? [("barbell_back_squat", 140, 5)] : [])
        }
        let score = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-09-28", calendar: cal))
        // The squat slips a little while it's still among recent workouts, then drops out.
        #expect(score.current > 970)
        let later = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-06-01", calendar: cal))
        #expect(abs(score.current - later.current) < 1)
    }

    @Test func aTypoFadesInsteadOfSettingTheBar() throws {
        // A 10x typo, then normal weeks: it fades like time off (about 1% a week) back to where
        // the lift really is, never below.
        var sessions = weekly(from: "2026-01-05", 3) { _ in [("lat_pulldown", 60, 8)] }
        sessions.append(w("2026-01-26", [("lat_pulldown", 600, 8)]))
        sessions += weekly(from: "2026-02-02", 30) { _ in [("lat_pulldown", 60, 8)] }
        let score = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-08-25", calendar: cal))
        #expect(abs(score.current - 1000) < 1)
    }

    @Test func oneOddWorkoutCantSwingIt() throws {
        // A typo (10x the load) moves the lift at most 20%, and a bad day doesn't drop it.
        var sessions = weekly(from: "2026-01-05", 3) { _ in [("lat_pulldown", 60, 8)] }
        sessions.append(w("2026-01-26", [("lat_pulldown", 600, 8)]))
        let score = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-01-27", calendar: cal))
        #expect(abs(score.current - 1200) < 1)
        let dip = TrainingLog(sessions: weekly(from: "2026-01-05", 3) { i in [("lat_pulldown", i == 2 ? 40 : 60, 8)] })
        #expect(try #require(Score.compute(dip, today: "2026-01-20", calendar: cal)).current == 1000)
    }

    @Test func cardioNeverMovesStrengthAndLastWorkoutNamesWhatMovedIt() throws {
        let run = { (m: Double) in [TrainingLog.Cardio(modality: "run", durationS: 1200, distanceM: m)] }
        #expect(Score.compute(TrainingLog(sessions: [w("2026-03-02", [], cardio: run(3000))]), today: "2026-03-05", calendar: cal) == nil)
        let log = TrainingLog(sessions: [w("2026-03-02", [("lat_pulldown", 60, 8)], cardio: run(3000)),
                                         w("2026-03-04", [("lat_pulldown", 66, 8)], cardio: run(1500))])
        let score = try #require(Score.compute(log, today: "2026-03-05", calendar: cal))
        #expect(abs(score.current - 1100) < 1)
        #expect(score.lastWorkout?.movers == ["Lat Pulldown"])
    }

    @Test func whatMovedItCreditsEachLiftItsOwnChange() throws {
        // Bench up 10%, row flat: half the basket moved, so the score is up about 4.9% and all of
        // it is credited to Push.
        let sessions = [w("2026-01-05", [("barbell_bench_press", 100, 5), ("barbell_bent_over_row", 100, 5)]),
                        w("2026-01-12", [("barbell_bench_press", 110, 5), ("barbell_bent_over_row", 100, 5)])]
        let score = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-01-13", calendar: cal))
        let moved = Dictionary(uniqueKeysWithValues: score.byArea(since: nil).map { ($0.name, $0.points) })
        #expect(abs(score.current - 1000 * exp(log(1.1) / 2)) < 0.5)
        #expect(abs((moved["Push"] ?? 0) - (score.current - 1000)) < 0.5)
        #expect(moved["Pull"] == nil)
    }

    @Test func leftOutWorkoutsDontCount() throws {
        var sessions = weekly(from: "2026-01-05", 2) { _ in [("lat_pulldown", 60, 8)] }
        var odd = w("2026-01-19", [("lat_pulldown", 90, 8)])
        odd.sets[0].counts = false
        sessions.append(odd)
        #expect(try #require(Score.compute(TrainingLog(sessions: sessions), today: "2026-01-20", calendar: cal)).current == 1000)
    }
}

struct CardioVolumeTests {
    func cardio(_ day: String, _ modality: String, minutes: Double) -> TrainingLog.Session {
        w(day, [], cardio: [TrainingLog.Cardio(modality: modality, durationS: Int(minutes * 60), distanceM: nil)])
    }

    @Test func minutesAWeekOverTheLastFourWeeks() throws {
        let log = TrainingLog(sessions: [cardio("2026-03-02", "run", minutes: 30), cardio("2026-03-10", "elliptical", minutes: 40),
                                         cardio("2026-03-20", "bike", minutes: 50), cardio("2026-01-05", "row", minutes: 100)])
        let v = try #require(CardioVolume.compute(log, today: "2026-03-29"))
        #expect(v.current == 30)                     // 120 minutes in 28 days
        #expect(v.perWeek(on: "2026-01-10") == 25)  // the row, alone
        #expect(v.first == "2026-01-05")
        #expect(v.byKind(since: "2026-03-01").map(\.name) == ["Ride", "Elliptical", "Run"])
    }

    @Test func weeksRunToTodayWithEmptyWeeksIncluded() throws {
        let v = try #require(CardioVolume.compute(TrainingLog(sessions: [cardio("2026-03-03", "run", minutes: 20)]), today: "2026-03-25"))
        let weeks = v.weeks()
        #expect(weeks.map(\.start) == ["2026-03-02", "2026-03-09", "2026-03-16", "2026-03-23"])
        #expect(weeks.map(\.minutes) == [20, 0, 0, 0])
        #expect(weeks.last?.average == 5)
    }

    @Test func aTimerLeftRunningDoesntCountAndNoCardioIsNil() {
        #expect(CardioVolume.compute(TrainingLog(sessions: [cardio("2026-03-03", "bike", minutes: 72 * 60)]), today: "2026-03-05") == nil)
        #expect(CardioVolume.compute(TrainingLog(sessions: [w("2026-03-03", [("lat_pulldown", 60, 8)])]), today: "2026-03-05") == nil)
    }
}

struct AwardTests {
    func awards(_ sessions: [TrainingLog.Session], today: String, units: Units = .imperial, weights: [(day: String, kg: Double)] = [],
                sex: String? = nil) -> [String: Award] {
        let log = TrainingLog(sessions: sessions, bodyWeights: weights)
        let list = AwardBook.compute(log, score: Score.compute(log, today: today, calendar: cal), units: units, targetPerWeek: 2,
                                     today: today, calendar: cal, sex: sex)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    @Test func streaksAreDatedTheDayTheyWereReachedAndProgressIsTheCurrentRun() {
        var s = weekly(from: "2026-01-05", 9) { _ in [("lat_pulldown", 60, 8)] }
        s += weekly(from: "2026-04-06", 2) { _ in [("lat_pulldown", 60, 8)] }
        let a = awards(s, today: "2026-04-14")["streak"]!
        #expect(a.earned == ["2026-01-26", "2026-02-23"])  // 4 and 8 weeks
        #expect(a.next?.threshold == 12)
        #expect(a.progress == 2)
        #expect(a.note == "best 9")
    }

    @Test func comebackNeedsFourWeeksBack() {
        var s = weekly(from: "2026-01-05", 2) { _ in [("lat_pulldown", 60, 8)] }
        s += weekly(from: "2026-03-02", 3) { _ in [("lat_pulldown", 50, 8)] }
        #expect(awards(s, today: "2026-03-20")["comeback"]!.isEarned == false)
        s.append(w("2026-03-23", [("lat_pulldown", 55, 8)]))
        let a = awards(s, today: "2026-03-24")
        #expect(a["comeback"]!.earned == ["2026-03-23"])
        #expect(a["comeback"]!.times == 1)
    }

    @Test func plateClubsUseTheUsersPlates() {
        let s = [w("2026-02-02", [("barbell_back_squat", 102.1, 5)])] // 225 lb
        let lb = awards(s, today: "2026-02-03")["plates"]!
        #expect(lb.earned.count == 2)
        #expect(lb.tiers[1].mark == "225 lb")
        let kg = awards(s, today: "2026-02-03", units: .metric)["plates"]!
        #expect(kg.earned.count == 2) // 100 kg = bar + 2 × 20 kg a side
        #expect(kg.tiers[1].mark == "100 kg")
    }

    @Test func bestsAndMuscleMemory() {
        let s = [w("2026-01-05", [("lat_pulldown", 60, 8)]), w("2026-01-12", [("lat_pulldown", 65, 8)]),
                 // Six weeks away, then back to 65.
                 w("2026-02-23", [("lat_pulldown", 55, 8)]), w("2026-03-02", [("lat_pulldown", 65, 8)])]
        let a = awards(s, today: "2026-03-03")
        #expect(a["bests"]!.progress == 1) // the first workout isn't a "best"
        #expect(a["memory"]!.earned == ["2026-03-02"])
    }

    @Test func timeOfDayDistanceAndSecrets() {
        let run = [TrainingLog.Cardio(modality: "run", durationS: 1800, distanceM: 5100)]
        let s = [w("2026-01-01", [("lat_pulldown", 60, 8)], hour: 6), w("2026-01-01", [], hour: 22, cardio: run),
                 w("2026-02-13", Array(repeating: ("push_up", 0, 10), count: 10))]
        let a = awards(s, today: "2026-03-01")
        #expect(a["early"]!.earned == ["2026-01-01"])
        #expect(a["night"]!.earned == ["2026-01-01"])
        #expect(a["longrun"]!.earned.count == 1)
        #expect(a["newyear"]!.isEarned && a["double"]!.isEarned && a["hundred"]!.isEarned && a["friday13"]!.isEarned)
        #expect(a["leap"]!.art == .secret)
        #expect(a["perfect"]!.earned.isEmpty) // 2 workouts, but one day: the target is days
    }

    @Test func bodyWeightAwardStaysHiddenWithoutAWeight() {
        let s = [w("2026-02-02", [("barbell_back_squat", 90, 5)])]
        #expect(awards(s, today: "2026-02-03")["bodyweight"]!.hidden)
        let a = awards(s, today: "2026-02-03", weights: [("2026-01-01", 80)])["bodyweight"]!
        #expect(!a.hidden && a.isEarned)
    }

    @Test func caloriesBurnedAddsUpEveryWorkoutAndHidesWithoutAny() {
        var a = w("2026-02-02", [("barbell_back_squat", 90, 5)]); a.kcal = 1_500
        var b = w("2026-02-04", [("barbell_back_squat", 90, 5)]); b.kcal = 700
        var c = w("2026-02-06", [("barbell_back_squat", 90, 5)]); c.kcal = 3_000
        let none = w("2026-02-08", [("barbell_back_squat", 90, 5)])
        let award = awards([a, b, c, none], today: "2026-02-09")["kcal"]!
        #expect(award.earned == ["2026-02-04", "2026-02-06"]) // 2,200 a pizza; 5,200 a birthday cake
        #expect(award.tiers.map(\.title) == ["Burned a large pizza", "Burned a birthday cake", "Burned a whole turkey",
                                             "Burned a wedding cake", "Burned a bathtub of ice cream"])
        #expect(award.progressText == "5,200 kcal" && !award.hidden)
        #expect(AwardBook.workout(for: "kcal", on: "2026-02-06", [c, none], calendar: cal) == c.id)
        #expect(awards([none], today: "2026-02-09")["kcal"]!.hidden)
    }

    @Test func loadsFromTheDatabase() throws {
        let db = try AppDatabase.inMemory()
        let session = HistoryImport.Session(external_id: "t:1", started_at: "2026-03-02T12:00:00Z",
                                            exercises: [.init(exercise_id: "lat_pulldown", sets: [.init(reps: 8, load_kg: 60, rpe: 9)])])
        try db.writer.write { try HistoryImport(source: "test", sessions: [session]).apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
        let log = try TrainingLog.load(db)
        #expect(log.sessions.count == 1)
        #expect(log.exercise("lat_pulldown")?.pattern == "vertical_pull")
    }

    @Test func theAssistantSeesTheScoreAndAwards() throws {
        let db = try AppDatabase.inMemory()
        let sessions = (0..<4).map { i in
            HistoryImport.Session(external_id: "t:\(i)", started_at: "2026-03-0\(2 + i)T12:00:00Z",
                                  exercises: [.init(exercise_id: "lat_pulldown", sets: [.init(reps: 8, load_kg: 60 + 3 * Double(i), rpe: 9)])])
        }
        try db.writer.write { try HistoryImport(source: "test", sessions: sessions).apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
        let snap = try SnapshotBuilder(appVersion: "test").build(db, now: cal.date("2026-03-06")!.addingTimeInterval(20 * 3600), timeZone: TimeZone(identifier: "UTC")!)
        let score = try #require(snap.long_term?.score)
        #expect(score.now == 1150)
        #expect(score.rank == "White plate")
        let awards = try #require(snap.long_term?.awards)
        #expect(awards.recent.contains { $0.award == "First workout" })
        #expect(awards.earned > 0 && awards.total > awards.earned)
    }
}

struct ScoreComebackTests {
    private let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)
    private func day(_ d: String, _ sets: [(String, Double, Int)]) -> TrainingLog.Session {
        .init(id: d, day: d, startedAt: cal.date(d)!, gymId: nil, planId: nil,
              sets: sets.map { .init(exerciseId: $0.0, loadKg: $0.1, reps: $0.2, timeS: nil, rpe: 9, counts: true) }, cardio: [])
    }

    @Test func aFlatLiftComingBackAfterABreakEarnsNothing() throws {
        // Weekly rows and bench for 20 weeks with push-ups once at the start; a 4-month break;
        // then rows, bench and the same push-ups, all flat. The score can't end up higher.
        var sessions = (0..<20).map { i in
            day(cal.adding(days: 7 * i, to: "2025-01-06"), [("one_arm_dumbbell_row", 30, 8), ("dumbbell_bench_press", 25, 8)]
                + (i == 0 ? [("push_up", 0, 10)] : []))
        }
        sessions.append(day("2025-10-20", [("one_arm_dumbbell_row", 30, 8), ("dumbbell_bench_press", 25, 8), ("push_up", 0, 10)]))
        let score = try #require(Score.compute(TrainingLog(sessions: sessions), today: "2025-10-21", calendar: cal))
        #expect(score.current <= 1000.5)
        #expect(score.byArea(since: nil).allSatisfy { $0.points <= 0.5 })
    }
}

// MARK: The plate tree

private func pts(_ list: [(String, Double)]) -> [Score.Point] { list.map { Score.Point(day: $0.0, value: $0.1, workout: true) } }

@Test func aPlateGoesOnWhenItsNumberIsReached() {
    let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)
    let plates = Score.plates(points: pts([("2026-01-05", 1000), ("2026-02-02", 1120), ("2026-03-02", 1260)]), today: "2026-03-10", calendar: cal)
    #expect(plates.first { $0.rank == .white }?.reached == "2026-02-02")
    #expect(plates.first { $0.rank == .green }?.reached == "2026-03-02")
    #expect(plates.first { $0.rank == .yellow }?.isOn == false)
}

@Test func aShortDipKeepsThePlateAndTwelveWeeksUnderTakesItOff() {
    let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)
    let history = pts([("2026-01-05", 1000), ("2026-02-02", 1260), ("2026-03-02", 1230)])
    // 5 weeks under Green: still on, slipping, no warning yet.
    var green = Score.plates(points: history, today: "2026-04-06", calendar: cal).first { $0.rank == .green }!
    #expect(green.isOn && green.underSince == "2026-03-02")
    #expect(!green.warning(today: "2026-04-06", calendar: cal))
    // 9 weeks under: the warning, and the day it comes off.
    green = Score.plates(points: history, today: "2026-05-04", calendar: cal).first { $0.rank == .green }!
    #expect(green.isOn && green.warning(today: "2026-05-04", calendar: cal))
    #expect(green.comesOff(cal) == "2026-05-25")
    // 12 weeks under: off. White stays.
    let later = Score.plates(points: history, today: "2026-05-25", calendar: cal)
    #expect(later.first { $0.rank == .green }?.isOn == false)
    #expect(later.first { $0.rank == .green }?.lostOn == "2026-05-25")
    #expect(later.first { $0.rank == .white }?.isOn == true)
}

@Test func backOverItBeforeTwelveWeeksKeepsItAndEarnedAgainItsRestamped() {
    let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)
    let kept = Score.plates(points: pts([("2026-01-05", 1260), ("2026-02-02", 1200), ("2026-04-06", 1255)]), today: "2026-06-01", calendar: cal)
    #expect(kept.first { $0.rank == .green }?.reached == "2026-01-05")
    #expect(kept.first { $0.rank == .green }?.underSince == nil)
    let again = Score.plates(points: pts([("2026-01-05", 1260), ("2026-02-02", 1200), ("2026-06-01", 1200), ("2026-07-06", 1270)]), today: "2026-07-10", calendar: cal)
    let g = again.first { $0.rank == .green }!
    #expect(g.isOn && g.reached == "2026-07-06" && g.lostOn == "2026-06-01")
}

extension AwardTests {
    /// A session of timed sets: (exercise, seconds).
    func timed(_ day: String, _ sets: [(String, Int)], hour: Int = 12) -> TrainingLog.Session {
        let date = cal.date(day)!.addingTimeInterval(Double(hour) * 3600)
        return .init(id: "\(day)-\(hour)", day: day, startedAt: date, gymId: nil, planId: nil,
                     sets: sets.map { .init(exerciseId: $0.0, loadKg: nil, reps: nil, timeS: $0.1, rpe: nil, counts: true) }, cardio: [])
    }

    @Test func holdsArePlanksAndHangsNotStretchesOrDrills() {
        let stretch = awards([timed("2026-02-02", [("childs_pose", 130), ("jumping_jacks", 120)])], today: "2026-02-03")
        #expect(!stretch["hold"]!.isEarned)
        let held = awards([timed("2026-02-02", [("childs_pose", 130), ("plank", 65), ("dead_hang", 40)])], today: "2026-02-03")
        #expect(held["hold"]!.earned.count == 2) // 0:30 and 1:00, from the plank
        #expect(held["hold"]!.earnedIn.allSatisfy { $0 == "2026-02-02-12" })
        #expect(held["hold"]!.name == "Longest hold")
        #expect(held["explorer"]!.progress == 2) // the plank and the hang; the stretch doesn't count
    }

    @Test func aFullHouseNeedsTrainingNotStretches() {
        let lifts = [("barbell_back_squat", 100.0, 5)]
        let stretches = timed("2026-02-03", [("behind_head_chest_stretch", 30), ("childs_pose", 30), ("triceps_stretch", 30),
                                              ("seated_front_deltoid", 30), ("overhead_stretch", 30)], hour: 13)
        #expect(!awards([w("2026-02-03", lifts), stretches], today: "2026-02-08")["fullhouse"]!.isEarned)
        let all = w("2026-02-04", [("barbell_bench_press", 60, 5), ("lat_pulldown", 50, 8), ("dumbbell_shoulder_press", 20, 8),
                                   ("barbell_curl", 30, 8), ("barbell_back_squat", 100, 5)])
        let full = awards([all, timed("2026-02-05", [("plank", 45)])], today: "2026-02-08")["fullhouse"]!
        #expect(full.earned == ["2026-02-05"])
    }

    @Test func smallHoursAreNightNotEarly() {
        let a = awards([w("2026-02-02", [("lat_pulldown", 60, 8)], hour: 1), w("2026-02-03", [("lat_pulldown", 60, 8)], hour: 5)],
                       today: "2026-02-04")
        #expect(a["night"]!.earned == ["2026-02-02"])
        #expect(a["early"]!.earned == ["2026-02-03"])
    }

    @Test func perfectWeeksCountDaysAndAComebackNeedsThreeFullWeeksOff() {
        let lift = [("lat_pulldown", 60.0, 8)]
        let a = awards([w("2026-02-02", lift, hour: 9), w("2026-02-02", lift, hour: 18), w("2026-02-04", lift)], today: "2026-02-08")
        #expect(a["perfect"]!.earned == ["2026-02-04"]) // Monday twice and Wednesday: two days
        // Last workout Mon Mar 2, back Mon Mar 23: 20 days off, not three weeks.
        let back = (0..<4).map { w(CivilDay.string(CivilDay.number("2026-03-23") + 7 * $0), lift) }
        #expect(!awards([w("2026-03-02", lift)] + back, today: "2026-04-30")["comeback"]!.isEarned)
        let later = (0..<4).map { w(CivilDay.string(CivilDay.number("2026-03-24") + 7 * $0), lift) }
        #expect(awards([w("2026-03-02", lift)] + later, today: "2026-04-30")["comeback"]!.isEarned)
    }

    @Test func theTenthWorkoutEarnsTenWorkoutsAndRankTiersNameTheirPlate() {
        let lift = [("barbell_back_squat", 100.0, 5)]
        var s = (1...9).map { w(String(format: "2026-02-%02d", $0), lift) }
        s += [w("2026-02-10", lift, hour: 7), w("2026-02-10", lift, hour: 19)]
        let a = awards(s, today: "2026-02-11")
        #expect(a["workouts"]!.earnedIn.first == "2026-02-10-7")
        #expect(a["rank"]!.tiers.last?.finish == "Chrome plate")
        #expect(a["streak"]!.tiers[0].finish == "Bronze")
    }

    @Test func aWatchLeftRunningInTheCarIsNotARun() {
        let car = [TrainingLog.Cardio(modality: "run", durationS: 2400, distanceM: 30_000)] // 80 s/km
        let a = awards([w("2026-02-02", [], cardio: car)], today: "2026-02-03")
        #expect(!a["longrun"]!.isEarned && !a["foot"]!.isEarned)
        let parkrun = [TrainingLog.Cardio(modality: "run", durationS: 1500, distanceM: 4_960)]
        #expect(awards([w("2026-02-02", [], cardio: parkrun)], today: "2026-02-03")["longrun"]!.earned.count == 1)
    }

    @Test func lightSetsMeanTheLiftWasntLeftAndAddedWeightIsMoved() {
        var s = [w("2026-01-05", [("barbell_bench_press", 100, 5)])]
        s += (1...6).map { w(CivilDay.string(CivilDay.number("2026-01-05") + 7 * $0), [("barbell_bench_press", 60, 15)]) }
        s.append(w("2026-02-23", [("barbell_bench_press", 100, 5)]))
        #expect(!awards(s, today: "2026-03-01")["memory"]!.isEarned)
        let pulls = awards([w("2026-02-02", Array(repeating: ("weighted_pull_up", 20, 8), count: 4))], today: "2026-02-03")
        #expect(pulls["moved"]!.progress == 640)
    }

    @Test func hipThrustsAndShrugsDontLiftYourBodyWeight() {
        let thrusts = [w("2026-02-02", [("barbell_hip_thrust", 90, 8), ("barbell_shrug", 90, 10)])]
        #expect(!awards(thrusts, today: "2026-02-03", weights: [("2026-01-01", 80)])["bodyweight"]!.isEarned)
        let squat = [w("2026-02-02", [("barbell_back_squat", 80, 5)])]
        #expect(awards(squat, today: "2026-02-03", weights: [("2026-01-01", 80)])["bodyweight"]!.isEarned)
    }

    @Test func switchingUnitsNeverChangesWhatsEarned() {
        // 100 kg squat (two 20 kg plates a side), 45 kg dumbbell, 150 km on foot.
        let walk = [TrainingLog.Cardio(modality: "walk", durationS: 0, distanceM: 150_000)]
        let s = [w("2026-02-02", [("barbell_back_squat", 100, 5), ("dumbbell_bench_press", 45, 8)], cardio: walk)]
        let kg = awards(s, today: "2026-02-03", units: .metric), lb = awards(s, today: "2026-02-03", units: .imperial)
        for id in ["plates", "dumbbell", "foot", "moved", "longrun"] { #expect(kg[id]!.earned == lb[id]!.earned, "\(id)") }
        #expect(kg["plates"]!.earned.count == 2 && kg["plates"]!.tiers[1].mark == "100 kg" && lb["plates"]!.tiers[1].mark == "225 lb")
        #expect(kg["dumbbell"]!.earned.count == 3)
        #expect(kg["foot"]!.tiers.map(\.mark) == ["16 km", "42.2 km", "161 km", "402 km", "805 km", "1,609 km"])
    }

    /// Female puts the weight awards on the women's ladder, as plain numbers; male and unset keep
    /// the original. Score-based awards don't change: the score measures you against your start.
    @Test func femaleWeightAwardsAreOnTheirOwnLadder() {
        // 185 lb deadlift, 45 lb dumbbells.
        let s = [w("2026-02-02", [("barbell_deadlift", 83.9, 5), ("dumbbell_bench_press", 20.4, 8)])]
        let her = awards(s, today: "2026-02-03", sex: "female")
        #expect(her["plates"]!.tiers.map(\.mark) == ["95 lb", "135 lb", "185 lb", "225 lb"])
        #expect(her["plates"]!.tiers.map(\.title) == ["Quarters club", "One plate club", "Plate and a quarter club", "Two plate club"])
        #expect(her["plates"]!.earned.count == 3)
        #expect(her["dumbbell"]!.tiers.map(\.mark) == ["30", "45", "60"])
        #expect(her["dumbbell"]!.earned.count == 2)
        #expect(her["moved"]!.tiers.map(\.mark) == ["2,400 lb", "15k lb", "150k lb", "600k lb", "6M lb"])
        // No label calls it a different ladder.
        for id in ["plates", "dumbbell", "moved"] {
            #expect(!(her[id]!.rule + her[id]!.name + her[id]!.tiers.map(\.title).joined()).lowercased().contains("women"))
        }
        for sex in [nil, "male"] as [String?] {
            let him = awards(s, today: "2026-02-03", sex: sex)
            #expect(him["plates"]!.tiers.map(\.mark) == ["135 lb", "225 lb", "315 lb", "405 lb"])
            #expect(him["plates"]!.earned.count == 1 && him["dumbbell"]!.earned.isEmpty)
            #expect(him["rank"]!.earned == her["rank"]!.earned)
        }
        // Kilo gyms reach the same tiers on round loads: 42.5, 60, 82.5, 100 kg; 14, 20, 27.5 kg.
        let kg = awards(s, today: "2026-02-03", units: .metric, sex: "female")
        #expect(kg["plates"]!.tiers.map(\.mark) == ["42.5 kg", "60 kg", "82.5 kg", "100 kg"])
        #expect(kg["plates"]!.earned == her["plates"]!.earned && kg["dumbbell"]!.earned == her["dumbbell"]!.earned)
        let round = [w("2026-02-02", [("barbell_deadlift", 42.5, 5), ("dumbbell_bench_press", 14, 8)])]
        #expect(awards(round, today: "2026-02-03", units: .metric, sex: "female")["plates"]!.earned.count == 1)
        #expect(awards(round, today: "2026-02-03", units: .metric, sex: "female")["dumbbell"]!.earned.count == 1)
    }
}
