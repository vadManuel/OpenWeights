import Foundation
import Testing
@testable import OpenWeightsKit

struct GuidedTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func set(_ reps: Int = 5, load: Double? = 100, rpe: Double? = 8, time: Int? = nil) -> WorkoutDraft.PlannedSet {
        .init(targetReps: time == nil ? .exact(reps) : nil, targetTimeS: time, targetRpe: rpe, suggestedLoad: load)
    }

    func item(_ name: String, group: Int, sets: Int, rest: Int? = 120, kind: String? = nil, measure: Measure = .loadReps,
              between: Int? = nil, round: Int? = nil, time: Int? = nil, perSide: Bool? = nil) -> WorkoutDraft.Item {
        .init(exerciseId: name, name: name, measure: measure, restS: rest, group: group, groupKind: kind,
              restBetweenS: between, roundRestS: round, sets: (0..<sets).map { _ in set(time: time) },
              calibrate: false, perSide: perSide)
    }

    func draft(_ items: [WorkoutDraft.Item]) -> WorkoutDraft {
        WorkoutDraft(planId: nil, name: "Test", gymId: nil, startedAt: t0, intent: nil, items: items)
    }

    @Test func weightMovedCountsLoggedLoadedSetsOnly() {
        var w = draft([item("squat", group: 0, sets: 3), item("pullup", group: 1, sets: 2)])
        w.items[0].sets[0].done = true // 100 × 5
        w.items[0].sets[1].done = true
        w.items[0].sets[1].reps = 3 // 100 × 3
        w.items[1].sets[0].done = true
        w.items[1].sets[0].load = -40 // assisted: help doesn't count
        #expect(w.weightMoved == 800)
    }

    @Test func straightSetsRestCountdownAndRating() {
        var w = draft([item("squat", group: 0, sets: 2), item("row", group: 1, sets: 1)])
        #expect(w.startGuide(now: at(0)) == [.go(newExercise: true)])
        #expect(w.guide?.phase == .set && w.guideStep == .set(item: 0, set: 0))

        #expect(w.completeStep(now: at(30)) == [.rest(seconds: 120, roundDone: false)])
        #expect(w.items[0].sets[0].done && w.items[0].sets[0].rpe == nil) // effort is never assumed
        #expect(w.guide?.phase == .rest && w.guideStep == .set(item: 0, set: 1))
        #expect(w.guide?.rate == nil) // not the last set of the exercise

        #expect(w.tick(now: at(140)) == [.tenLeft])
        #expect(w.tick(now: at(147.2)) == [.pip(3)])
        #expect(w.tick(now: at(147.5)) == []) // once per second
        #expect(w.tick(now: at(148.1)) == [.pip(2)])
        #expect(w.tick(now: at(150)) == [.go(newExercise: false)])
        #expect(w.guide?.phase == .set)

        // The last squat set: on to rows, which waits for Continue (no clock between exercises).
        #expect(w.completeStep(now: at(200)) == [.rest(seconds: 0, roundDone: false)])
        #expect(w.guide?.phase == .rest && w.guide?.endsAt == nil && w.guideStep == .set(item: 1, set: 0))
        #expect(w.tick(now: at(900)) == []) // however long it takes
        #expect(w.guide?.phase == .rest)
        #expect(w.guide?.rate == [w.items[0].id]) // last squat set: ask about it
        w.rate(.oneOrTwo)
        #expect(w.items[0].sets[1].rpe == 8.5 && w.items[0].sets[0].rpe == nil)
        #expect(w.currentRating == .oneOrTwo)

        #expect(w.skipClock(now: at(230)) == [.go(newExercise: true)])
        #expect(w.guideStep == .set(item: 1, set: 0))
        #expect(w.completeStep(now: at(260)) == [.done])
        #expect(w.guide?.phase == .done && w.doneSetCount == 3)
    }

    @Test func supersetGoesStraightToA2AndRestsAfterTheRound() {
        var w = draft([item("a1", group: 0, sets: 2, rest: 60, kind: "superset", between: 0, round: 90),
                       item("a2", group: 0, sets: 2, rest: 60, kind: "superset", between: 0, round: 90)])
        #expect(w.guideSteps == [.set(item: 0, set: 0), .set(item: 1, set: 0), .set(item: 0, set: 1), .set(item: 1, set: 1)])
        _ = w.startGuide(now: at(0))
        #expect(w.completeStep(now: at(20)) == [.go(newExercise: true)])
        #expect(w.guideStep == .set(item: 1, set: 0))
        #expect(w.completeStep(now: at(40)) == [.rest(seconds: 90, roundDone: true)])
        #expect(w.guide?.rate == nil)
        _ = w.skipClock(now: at(50))
        _ = w.completeStep(now: at(60))
        #expect(w.completeStep(now: at(80)) == [.done]) // nothing after the last round
    }

    @Test func lastRoundAsksAboutTheWholeSuperset() {
        var w = draft([item("a1", group: 0, sets: 1, kind: "superset", between: 0, round: 90),
                       item("a2", group: 0, sets: 1, kind: "superset", between: 0, round: 90),
                       item("curl", group: 1, sets: 1)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        // The superset's last round, then curls: Continue, not the round's 90 s.
        #expect(w.completeStep(now: at(20)) == [.rest(seconds: 0, roundDone: false)])
        #expect(w.guide?.rate == [w.items[0].id, w.items[1].id])
        w.rate(.noneLeft)
        #expect(w.items[0].sets[0].rpe == 10 && w.items[1].sets[0].rpe == 10)
    }

    /// The plan's last lift is asked about too (owner, Dec 16): the workout waits on the
    /// "Plan done" screen until Finish, then shows Workout done.
    @Test func lastSetAsksBeforeFinish() {
        var w = draft([item("squat", group: 0, sets: 1), item("bench", group: 1, sets: 1)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        _ = w.skipClock(now: at(20))
        #expect(w.completeStep(now: at(30)) == [.done])
        #expect(w.guide?.phase == .done && w.guide?.isWrappingUp == true)
        #expect(w.guide?.rate == [w.items[1].id])
        #expect(w.guide?.since == at(30)) // the workout's time stops at the last set
        w.rate(.threePlus)
        #expect(w.items[1].sets[0].rpe == 7)
        w.finishWrapUp()
        #expect(w.guide?.phase == .done && w.guide?.isWrappingUp == false)
    }

    /// Every working exercise done in reps is asked (owner, Dec 18): fixed weights and plain
    /// bodyweight moves too. Holds and warm-ups aren't.
    @Test func everyRepExerciseIsAsked() {
        var press = item("press", group: 0, sets: 1, kind: "superset", between: 0, round: 90)
        var rehab = item("wrist_curl", group: 0, sets: 1, kind: "superset", between: 0, round: 90)
        rehab.fixedLoad = true
        var raise = item("leg_raise", group: 0, sets: 1, kind: "superset", measure: .bodyweight, between: 0, round: 90)
        raise.sets[0].suggestedLoad = nil
        raise.sets[0].load = nil
        press.name = "Press"
        var w = draft([press, rehab, raise])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        _ = w.completeStep(now: at(20))
        #expect(w.completeStep(now: at(30)) == [.done])
        #expect(w.guide?.rate == w.items.map(\.id))

        // A crunch on its own, the last exercise: asked on the Plan done screen.
        var only = draft([raise])
        _ = only.startGuide(now: at(0))
        _ = only.completeStep(now: at(10))
        #expect(only.guide?.rate == [only.items[0].id])

        // A warm-up isn't asked: straight to Workout done.
        var warm = raise
        warm.phase = "warmup"
        var w2 = draft([warm])
        _ = w2.startGuide(now: at(0))
        _ = w2.completeStep(now: at(10))
        #expect(w2.guide?.phase == .done && w2.guide?.isWrappingUp == false)
    }

    /// An exercise's rest can change mid-workout (#36): between its sets, or a superset's rounds.
    @Test func restCanChangeMidWorkout() {
        var w = draft([item("press", group: 0, sets: 3), item("row", group: 1, sets: 2, kind: "superset", between: 0, round: 90),
                       item("curl", group: 1, sets: 2, kind: "superset", between: 0, round: 90)])
        w.setRest(150, item: 0)
        #expect(w.restSetting(item: 0) == 150 && w.restAfter(item: 0, set: 0) == 150)
        w.setRest(60, item: 2)
        #expect(w.restSetting(item: 1) == 60 && w.restSetting(item: 2) == 60)
        w.items[1].sets[0].done = true
        w.items[2].sets[0].done = true
        #expect(w.restAfter(item: 2, set: 0) == 60)
    }

    @Test func timedSetGetsReadyHoldsAndCuesSwitchSides() {
        var w = draft([item("side_plank", group: 0, sets: 2, rest: 30, measure: .time, time: 40, perSide: true)])
        #expect(w.startGuide(now: at(0)) == [.getReady])
        #expect(w.guide?.phase == .ready)
        #expect(w.tick(now: at(10)) == [.go(newExercise: false)])
        #expect(w.guide?.phase == .hold && w.guide?.endsAt == at(50))
        #expect(w.tick(now: at(30)) == [.halfway(switchSides: true)])
        #expect(w.stopHold(now: at(35)) == [.rest(seconds: 30, roundDone: false)])
        #expect(w.items[0].sets[0].timeS == 25) // what was actually held
        #expect(w.guide?.rate == nil) // no effort question for timed sets
        // The rest leads into another get-ready, not straight into the hold.
        #expect(w.skipClock(now: at(40)) == [.getReady])
    }

    @Test func catchesUpSilentlyAfterBeingSuspended() {
        var w = draft([item("plank", group: 0, sets: 2, rest: 60, measure: .time, time: 40)])
        _ = w.startGuide(now: at(0)) // ready until 10, hold until 50, rest until 110, ready until 120, hold until 160
        #expect(w.tick(now: at(500)) == []) // long past: no stale cues
        #expect(w.items[0].sets[1].done && w.items[0].sets[1].timeS == 40)
        #expect(w.guide?.phase == .done)
    }

    @Test func movingToAnotherExerciseWaitsForContinueButCircuitsFlow() {
        // Straight sets, then a new exercise: no clock until Continue; then a hold gets its get-ready.
        var w = draft([item("squat", group: 0, sets: 1, rest: 60),
                       item("plank", group: 1, sets: 1, rest: 60, measure: .time, time: 40)])
        _ = w.startGuide(now: at(0))
        #expect(w.completeStep(now: at(10)) == [.rest(seconds: 0, roundDone: false)])
        #expect(w.tick(now: at(500)) == [] && w.guide?.phase == .rest)
        #expect(w.skipClock(now: at(510)) == [.getReady])
        #expect(w.guideStep == .set(item: 1, set: 0) && w.guide?.phase == .ready)

        // A circuit keeps its timers between its moves.
        var c = draft([item("swing", group: 0, sets: 2, kind: "circuit", between: 15, round: 60),
                       item("burpee", group: 0, sets: 2, kind: "circuit", between: 15, round: 60)])
        _ = c.startGuide(now: at(0))
        #expect(c.completeStep(now: at(30)) == [.rest(seconds: 15, roundDone: false)])
        #expect(c.tick(now: at(45)) == [.go(newExercise: true)])
    }

    @Test func pauseFreezesTheClock() {
        var w = draft([item("squat", group: 0, sets: 2, rest: 120)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(0)) // rest ends at 120
        w.pauseGuide(now: at(20))
        #expect(w.tick(now: at(500)) == [])
        #expect(w.guide?.phase == .rest)
        w.resumeGuide(now: at(500))
        #expect(w.guide?.endsAt == at(600)) // 100 s were left
        #expect(w.guide?.pausedSeconds == 480)
    }

    @Test func skipAndPrevious() {
        var w = draft([item("squat", group: 0, sets: 2), item("row", group: 1, sets: 1)])
        _ = w.startGuide(now: at(0))
        #expect(w.skipStep(now: at(5)) == [.go(newExercise: false)])
        #expect(w.items[0].sets[0].skipped == true && !w.items[0].sets[0].done)
        #expect(w.guideStep == .set(item: 0, set: 1))
        _ = w.previousStep(now: at(6))
        #expect(w.guideStep == .set(item: 0, set: 0) && w.guide?.phase == .set)
        // Redoing a skipped set logs it, then carries on where things were.
        _ = w.completeStep(now: at(7))
        #expect(w.items[0].sets[0].done)
        #expect(w.guideStep == .set(item: 0, set: 1))
    }

    @Test func extendClockNeverGoesNegative() {
        var w = draft([item("squat", group: 0, sets: 2, rest: 60)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(0))
        w.extendClock(by: 15, now: at(10))
        #expect(w.guide?.endsAt == at(75) && w.guide?.total == 75)
        w.extendClock(by: -300, now: at(10))
        #expect(w.guide?.endsAt == at(11))
    }

    @Test func steppersMoveToTheNextMakeableLoad() {
        let bar = LoadResolver.Implement.barbell(bar: 45, platePairs: [45, 45, 25, 10, 5, 2.5])
        #expect(LoadResolver.nextLoad(after: 280, up: true, implement: bar) == 285)
        #expect(LoadResolver.nextLoad(after: 280, up: false, implement: bar) == 275)
        #expect(LoadResolver.nextLoad(after: 45, up: false, implement: bar) == 45) // empty bar is the floor
        let dbs = LoadResolver.Implement.dumbbells([10, 15, 20, 25, 30, 35, 40, 45, 50])
        #expect(LoadResolver.nextLoad(after: 45, up: true, implement: dbs) == 50)
        #expect(LoadResolver.nextLoad(after: 50, up: true, implement: dbs) == 50)
        #expect(LoadResolver.nextLoad(after: 47, up: false, implement: dbs) == 45)
        #expect(LoadResolver.nextLoad(after: 100, up: true, implement: .stack(step: 10, max: 100)) == 100)
    }

    @Test func draftsSavedBeforeGuidedModeStillLoad() throws {
        var w = draft([item("squat", group: 0, sets: 1)])
        _ = w.startGuide(now: at(0))
        let data = try JSONEncoder().encode(w)
        #expect(try JSONDecoder().decode(WorkoutDraft.self, from: data) == w)
        // Strip the new keys, as an older build would have written it.
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["guide"] = nil
        var items = try #require(json["items"] as? [[String: Any]])
        items[0]["perSide"] = nil
        json["items"] = items
        let old = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(WorkoutDraft.self, from: old)
        #expect(decoded.guide == nil && decoded.items.count == 1)
    }
}

extension GuidedTests {
    @Test func resyncsAfterChangesInTheList() {
        var w = draft([item("squat", group: 0, sets: 2)])
        _ = w.startGuide(now: at(0))
        w.items[0].sets[0].done = true // ticked in the list
        #expect(w.resyncGuide(now: at(1)) == [.go(newExercise: true)])
        #expect(w.guideStep == .set(item: 0, set: 1))
        w.items[0].sets[1].done = true
        #expect(w.resyncGuide(now: at(2)) == [.done])
        w.items.append(item("row", group: 1, sets: 1)) // added after the end
        #expect(w.resyncGuide(now: at(3)) == [.go(newExercise: true)])
        #expect(w.guideStep == .set(item: 1, set: 0))
    }
}

extension GuidedTests {
    func rowIntervals() -> WorkoutDraft.CardioItem {
        var c = WorkoutDraft.CardioItem(modality: "row", indoor: true, plan: "intervals")
        c.segments = [
            Segment(kind: "warmup", duration_s: 60, target: CardioTarget(zone: 1)),
            Segment(kind: "repeat", times: 2, segments: [
                Segment(kind: "work", duration_s: 30, target: CardioTarget(zone: 4)),
                Segment(kind: "recover", duration_s: 60, target: CardioTarget(zone: 2)),
            ]),
            Segment(kind: "cooldown", duration_s: 60),
        ]
        return c
    }

    @Test func cardioIntervalsRunOffTheClock() {
        var w = WorkoutDraft(planId: nil, name: "Row", gymId: nil, startedAt: t0, intent: nil, items: [], cardio: [rowIntervals()])
        #expect(w.cardio[0].intervals?.map(\.seconds) == [60, 30, 60, 30, 60, 60])
        #expect(w.cardio[0].intervals?[1].label == "Push" && w.cardio[0].intervals?[1].targetText == "Zone 4")
        #expect(w.startGuide(now: at(0)) == [.getReady])
        #expect(w.tick(now: at(10)) == [.interval(index: 0, push: true)])
        #expect(w.guide?.phase == .interval && w.guide?.endsAt == at(70))
        #expect(w.tick(now: at(67.5)) == [.pip(3)])
        #expect(w.tick(now: at(70)) == [.interval(index: 1, push: true)])   // zone 1 → 4
        #expect(w.tick(now: at(100)) == [.interval(index: 2, push: false)]) // zone 4 → 2: ease off
        #expect(w.skipClock(now: at(110)) == [.interval(index: 3, push: true)])
        #expect(w.endIntervals(now: at(130)) == [.intervalsDone])
        #expect(w.guide?.phase == .cardio && w.cardio[0].minutes == 2) // 120 s since the first interval
        #expect(w.completeStep(now: at(140)) == [.done])
        #expect(w.cardio[0].done)
    }

    /// Undo after Next interval puts the interval back with the time it has left (#17).
    @Test func nextIntervalCanBeUndone() {
        var w = WorkoutDraft(planId: nil, name: "Row", gymId: nil, startedAt: t0, intent: nil, items: [], cardio: [rowIntervals()])
        _ = w.startGuide(now: at(0))
        _ = w.skipClock(now: at(1)) // get-ready → interval 1 (60 s, ends at 61)
        let before = w
        _ = w.skipClock(now: at(20)) // Next interval
        #expect(w.guide?.interval == 1)
        let undone = w.restoreInterval(before, now: at(23))
        #expect(undone)
        #expect(w.guide?.interval == 0 && w.guide?.endsAt == at(61))
        // Too late: the interval's time ran out.
        var late = before
        _ = late.skipClock(now: at(20))
        let tooLate = late.restoreInterval(before, now: at(62))
        #expect(!tooLate)
        // Next on the last interval moves to the log; undo takes the filled-in minutes back too.
        var last = WorkoutDraft(planId: nil, name: "Run", gymId: nil, startedAt: t0, intent: nil, items: [],
                                cardio: [{ var c = WorkoutDraft.CardioItem(modality: "run"); c.segments = [Segment(kind: "steady", duration_s: 600)]; return c }()])
        _ = last.startGuide(now: at(0)); _ = last.skipClock(now: at(1))
        let single = last
        _ = last.skipClock(now: at(30))
        #expect(last.guide?.phase == .cardio && last.cardio[0].minutes != nil)
        let back = last.restoreInterval(single, now: at(31))
        #expect(back)
        #expect(last.guide?.phase == .interval && last.cardio[0] == single.cardio[0])
    }

    @Test func intervalsFinishOnTheirOwnAndFillTheTime() {
        var c = rowIntervals()
        c.minutes = nil
        var w = WorkoutDraft(planId: nil, name: "Row", gymId: nil, startedAt: t0, intent: nil, items: [], cardio: [c])
        _ = w.startGuide(now: at(0))
        #expect(w.tick(now: at(1000)) == []) // caught up silently
        #expect(w.guide?.phase == .cardio && w.cardio[0].minutes == 5)
    }

    @Test func distanceSegmentsAreNotTimed() {
        var c = WorkoutDraft.CardioItem(modality: "run")
        c.segments = [Segment(kind: "steady", distance: 5)]
        #expect(c.intervals == nil)
        var w = WorkoutDraft(planId: nil, name: "Run", gymId: nil, startedAt: t0, intent: nil, items: [], cardio: [c])
        #expect(w.startGuide(now: at(0)) == [.go(newExercise: true)])
        #expect(w.guide?.phase == .cardio)
    }

    /// A plain cardio block counts up for the Dynamic Island, without paused time (#2).
    @Test func cardioElapsedCountsUpWithoutPauses() {
        var c = WorkoutDraft.CardioItem(modality: "run")
        c.segments = [Segment(kind: "steady", distance: 5)]
        var w = WorkoutDraft(planId: nil, name: "Run", gymId: nil, startedAt: t0, intent: nil, items: [], cardio: [c])
        _ = w.startGuide(now: at(0))
        #expect(w.cardioElapsed(at: at(90)) == 90)
        w.pauseGuide(now: at(100))
        #expect(w.cardioElapsed(at: at(400)) == 100) // frozen while paused
        w.resumeGuide(now: at(400))
        #expect(w.cardioElapsed(at: at(460)) == 160)
        _ = w.completeStep(now: at(500))
        #expect(w.cardioElapsed(at: at(500)) == nil)
    }

    @Test func pausedTimeIsLeftOutOfTheDuration() throws {
        let db = try AppDatabase.inMemory()
        var w = draft([item("squat", group: 0, sets: 1)])
        _ = w.startGuide(now: at(0))
        w.pauseGuide(now: at(60))
        w.resumeGuide(now: at(360))
        w.pauseGuide(now: at(400)) // still paused when finishing
        #expect(w.pausedSeconds(at: at(500)) == 400)
        w.items[0].sets[0].done = true
        let id = try Workouts(db: db).finish(w, sessionRpe: nil, endedAt: at(500))
        let s = try #require(try db.writer.read { try WorkoutSession.fetchOne($0, key: id) })
        #expect(s.pausedS == 400 && s.activeSeconds == 100)
    }
}

extension GuidedTests {
    @Test func restedCountsFromTheLastLoggedSet() {
        var w = draft([item("squat", group: 0, sets: 3, rest: 120)])
        _ = w.startGuide(now: at(0))
        #expect(w.guide?.lastLoggedAt == nil)
        _ = w.completeStep(now: at(30))
        _ = w.tick(now: at(150)) // rest over; the next set's screen appears
        #expect(w.guide?.phase == .set)
        #expect(w.guide?.lastLoggedAt == at(30)) // not when the screen appeared (150)
    }
}

struct WarmupCooldownTests {
    static let session = try! JSONDecoder().decode(SessionPlan.self, from: Data("""
    {"ref":"A","name":"Lower","estimated_minutes":60,"blocks":[
      {"type":"straight","phase":"cooldown","exercises":[{"exercise_id":"childs_pose","name":"Child's Pose","sets":[{"count":1,"time_s":45,"intensity":{}}]}]},
      {"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Back Squat","sets":[{"count":2,"reps":5,"intensity":{"rpe":8}}]}]},
      {"type":"circuit","phase":"warmup","format":"rounds","rounds":2,"exercises":[
        {"exercise_id":"arm_circles","name":"Arm Circles","sets":[{"count":1,"time_s":30,"intensity":{}}]},
        {"exercise_id":"ankle_circles","name":"Ankle Circles","sets":[{"count":1,"time_s":30,"intensity":{}}]}]},
      {"type":"cardio","phase":"warmup","modality":"row","segments":[{"kind":"steady","duration_s":300,"target":{"zone":1}}]}
    ]}
    """.utf8))

    func draft() throws -> (WorkoutDraft, AppDatabase) {
        let db = try AppDatabase.inMemory()
        return (try Workouts(db: db).draft(plan: nil, session: Self.session, gym: nil), db)
    }

    @Test func roundsGoFirstAndLastWhateverThePlanOrder() throws {
        let (w, _) = try draft()
        let names = w.guideSteps.map { step -> String in
            switch step { case let .set(i, _): w.items[i].name; case let .cardio(k): w.cardio[k].modality }
        }
        // Warm-up (circuit ×2, then the row, in block order), squats, cool-down.
        #expect(names == ["Arm Circles", "Ankle Circles", "Arm Circles", "Ankle Circles", "row", "Back Squat", "Back Squat", "Child's Pose"])
        #expect(w.items.first { $0.name == "Arm Circles" }?.restS == 0) // moves flow into each other
        #expect(w.mainPlannedCount == 2)
    }

    @Test func skippingTheWarmUpSkipsTheWholeRound() throws {
        var (w, _) = try draft()
        let t = Date(timeIntervalSince1970: 0)
        #expect(w.startGuide(now: t) == [.getReady])
        #expect(w.guide?.endsAt == t.addingTimeInterval(5)) // short lead-in for round moves
        _ = w.skipRound(now: t)
        guard case let .set(i, _)? = w.guideStep else { Issue.record("expected a set"); return }
        #expect(w.items[i].name == "Back Squat")
        #expect(w.cardio[0].skipped == true)
        // Squats done: no effort question is asked for the cool-down.
        _ = w.completeStep(now: t)
        _ = w.skipClock(now: t)
        _ = w.completeStep(now: t)
        #expect(w.guide?.rate != nil) // asked about the squats
        _ = w.skipClock(now: t)
        guard case let .set(k, _)? = w.guideStep else { Issue.record("expected the cool-down"); return }
        #expect(w.items[k].phase == "cooldown")
    }

    @Test func optionalRoundsDontCountTowardCompletionAndWarmUpsAreFlagged() throws {
        var (w, db) = try draft()
        for i in w.items.indices { for j in w.items[i].sets.indices { w.items[i].sets[j].done = w.items[i].phase != "cooldown" } }
        let record = PlanRecord(id: "p", kind: "plan", source: "import", receivedAt: .now, status: "inbox", payload: .null)
        try db.writer.write { try record.insert($0) }
        w.planId = "p"
        _ = try Workouts(db: db).finish(w, sessionRpe: nil)
        let (plan, warmups, working) = try db.writer.read { db in
            (try PlanRecord.fetchOne(db, key: "p")!,
             try SetLog.filter(sql: "is_warmup = 1").fetchCount(db),
             try SetLog.filter(sql: "is_warmup = 0").fetchCount(db))
        }
        #expect(plan.completionPct == 100) // cool-down skipped, row not done: still complete
        #expect(warmups == 4 && working == 2)
    }
}

extension GuidedTests {
    @Test func uncheckingAnEarlierSetTakesGuidedBackToIt() {
        var w = draft([item("squat", group: 0, sets: 3), item("row", group: 1, sets: 1)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10)) // set 1
        _ = w.skipClock(now: at(12))    // Start, then a second tap…
        _ = w.completeStep(now: at(13)) // …logs set 2 by accident
        #expect(w.guideStep == .set(item: 0, set: 2) && w.guide?.phase == .rest)
        w.items[0].sets[1].done = false // unticked in the list
        #expect(w.rewind(to: .set(item: 0, set: 1), now: at(20)) == [.go(newExercise: true)])
        #expect(w.guideStep == .set(item: 0, set: 1) && w.guide?.phase == .set && w.guide?.endsAt == nil)
        _ = w.completeStep(now: at(40))
        #expect(w.guideStep == .set(item: 0, set: 2)) // then on as usual
        // A set after where guided is: nothing moves.
        w.items[1].sets[0].done = true; w.items[1].sets[0].done = false
        #expect(w.rewind(to: .set(item: 1, set: 0), now: at(41)).isEmpty)
        #expect(w.guideStep == .set(item: 0, set: 2))
    }

    @Test func uncheckingASetAfterTheEndPicksGuidedUpAgain() {
        var w = draft([item("squat", group: 0, sets: 1)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        #expect(w.guide?.phase == .done)
        w.items[0].sets[0].done = false
        _ = w.rewind(to: .set(item: 0, set: 0), now: at(20))
        #expect(w.guide?.phase == .set && w.guideStep == .set(item: 0, set: 0))
    }

    @Test func theListsRestCarriesOnInGuidedMode() {
        var w = draft([item("squat", group: 0, sets: 3)])
        _ = w.startGuide(now: at(0))
        w.items[0].sets[0].done = true // ticked in the list
        w.noteLogged(.set(item: 0, set: 0), at: at(5))
        _ = w.resyncGuide(now: at(5))
        w.continueRest(until: at(95), total: 90, now: at(30))
        #expect(w.guide?.phase == .rest && w.guide?.endsAt == at(95) && w.guideStep == .set(item: 0, set: 1))
        #expect(w.tick(now: at(96)).contains(.go(newExercise: false)))
        #expect(w.guide?.phase == .set)
    }

    @Test func swipingAwayTheSetGuidedIsOnMovesItToTheNext() {
        var w = draft([item("squat", group: 0, sets: 3), item("row", group: 1, sets: 1)])
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        #expect(w.guide?.phase == .rest && w.guideStep == .set(item: 0, set: 1))
        _ = w.removeSet(item: 0, set: 1, now: at(20))
        #expect(w.items[0].sets.count == 2 && w.guideStep == .set(item: 0, set: 1) && w.guide?.phase == .rest)
        _ = w.removeSet(item: 0, set: 0, now: at(21)) // a logged one: guided stays put
        #expect(w.items[0].sets.count == 1 && w.guideStep == .set(item: 0, set: 0))
    }
}
