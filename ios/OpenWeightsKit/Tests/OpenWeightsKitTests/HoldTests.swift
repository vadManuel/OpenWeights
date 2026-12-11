import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Reps or hold, set by set, for exercises the catalog marks `hold`.
struct HoldTests {
    static let session = try! JSONDecoder().decode(SessionPlan.self, from: Data("""
    {"ref":"A","name":"Shins","estimated_minutes":20,"blocks":[
      {"type":"straight","exercises":[{"exercise_id":"tibialis_raise","name":"Tibialis Raise","sets":[
        {"count":1,"reps":15,"intensity":{}},
        {"count":2,"time_s":30,"intensity":{}}]}]},
      {"type":"straight","exercises":[{"exercise_id":"dumbbell_grip_hold","name":"Dumbbell Grip Hold","sets":[
        {"count":1,"time_s":45,"intensity":{"load":50}}]}]}
    ]}
    """.utf8))

    @Test func catalogMarksHoldsAndHasTheNewExercises() {
        let c = Catalog.shared
        #expect(c.exercise("tibialis_raise")?.hold == true)
        #expect(c.exercise("seated_dumbbell_palms_down_wrist_curl")?.hold == true)
        #expect(c.exercise("barbell_back_squat")?.hold == nil) // heavy compound: never
        #expect(c.exercise("kettlebell_swing")?.hold == nil) // explosive: never
        #expect(c.exercise("dumbbell_grip_hold")?.measure == .loadTime)
        #expect(c.exercise("knee_to_wall_ankle_rock") != nil && c.exercise("dumbbell_standing_march") != nil)
    }

    @Test func secondsPlannedForARepExerciseAreHolds() throws {
        let db = try AppDatabase.inMemory()
        let w = try Workouts(db: db).draft(plan: nil, session: Self.session, gym: nil)
        let tib = try #require(w.items.first { $0.exerciseId == "tibialis_raise" })
        #expect(tib.canHold == true)
        #expect(tib.sets.map { $0.hold == true } == [false, true, true])
        #expect(tib.measure(of: tib.sets[1]) == .time)
        let grip = try #require(w.items.first { $0.exerciseId == "dumbbell_grip_hold" })
        #expect(grip.measure(of: grip.sets[0]) == .loadTime && grip.sets[0].hold == nil)
    }

    @Test func switchingNeverConvertsAndRestoresTheOldValue() {
        var s = WorkoutDraft.PlannedSet(targetReps: .exact(15))
        #expect(s.reps == 15)
        s.setHold(true)
        #expect(s.hold == true && s.timeS == 30 && s.reps == 15) // 15 reps don't become 15 seconds
        s.timeS = 40
        s.setHold(false)
        #expect(s.hold == nil && s.reps == 15)
        s.setHold(true)
        #expect(s.timeS == 40) // switching back keeps what was typed
    }

    @Test func aHoldLogsSecondsAndNoReps() throws {
        let db = try AppDatabase.inMemory()
        let workouts = Workouts(db: db)
        var w = try workouts.draft(plan: nil, session: Self.session, gym: nil)
        let i = try #require(w.items.firstIndex { $0.exerciseId == "tibialis_raise" })
        w.items[i].sets[0].done = true
        w.items[i].sets[1].done = true
        let id = try workouts.finish(w, sessionRpe: nil)
        let sets = try db.writer.read { db in
            try SetLog.fetchAll(db, sql: """
                SELECT l.* FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id
                WHERE e.session_id = ? ORDER BY l.position
                """, arguments: [id])
        }
        #expect(sets.count == 2)
        #expect(sets[0].reps == 15 && sets[0].timeS == nil)
        #expect(sets[1].reps == nil && sets[1].timeS == 30)
        // "Last" per mode, and the longest hold for progress.
        #expect(try workouts.lastTime("tibialis_raise", measure: .reps, units: .metric, holds: true)?.hasSuffix("30s") == true)
        #expect(try workouts.lastTime("tibialis_raise", measure: .reps, units: .metric, holds: false)?.hasSuffix("15") == true)
        #expect(try ProgressStats(db: db).longestHold("tibialis_raise")?.seconds == 30)
    }

    @Test func guidedSwitchesOnlyBeforeTheSetStarts() throws {
        let db = try AppDatabase.inMemory()
        var w = try Workouts(db: db).draft(plan: nil, session: Self.session, gym: nil)
        let t = Date(timeIntervalSince1970: 0)
        _ = w.startGuide(now: t)
        #expect(w.guide?.phase == .set) // set 1: 15 reps
        _ = w.completeStep(now: t)
        _ = w.skipClock(now: t) // rest over: set 2 is a hold, so it gets ready
        #expect(w.guide?.phase == .ready)
        guard case let .set(i, j)? = w.guideStep else { Issue.record("expected a set"); return }
        _ = w.setHold(false, item: i, set: j, at: t) // "Do reps instead" during get-ready
        #expect(w.guide?.phase == .set && w.items[i].sets[j].hold == nil)
        _ = w.setHold(true, item: i, set: j, at: t) // and back
        #expect(w.guide?.phase == .ready)
        _ = w.skipClock(now: t)
        #expect(w.guide?.phase == .hold)
        _ = w.setHold(false, item: i, set: j, at: t) // a running hold isn't interrupted
        #expect(w.guide?.phase == .hold)
    }

    @Test func setStringsForHolds() {
        #expect(TrainingMath.setString(measure: .reps, load: nil, reps: nil, timeS: 30, distanceM: nil, rpe: nil) == "30s")
        #expect(TrainingMath.setString(measure: .loadReps, load: 10, reps: nil, timeS: 45, distanceM: nil, rpe: nil) == "10x45s")
        #expect(TrainingMath.setString(measure: .loadReps, load: 10, reps: 12, timeS: nil, distanceM: nil, rpe: 8) == "10x12@8")
    }

    @Test func backfillsCustomExercisesFromStoredPrograms() throws {
        let db = try AppDatabase.inMemory()
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"program":{"name":"P","new_exercises":[{"id":"custom:leg_swing","name":"Leg Swings","pattern":"mobility","measure":"reps",
          "primary_muscles":["glutes"],"equipment":[],"instructions":"Swing."}]}}
        """.utf8))
        try db.writer.write { try PlanRecord(id: "p1", kind: "program", source: "outbox", receivedAt: .now, status: "active", payload: payload).insert($0) }
        try InboxApplier.backfillCustomExercises(db.writer)
        try InboxApplier.backfillCustomExercises(db.writer) // idempotent
        let names = try db.writer.read { try CustomExercise.fetchAll($0).map(\.name) }
        #expect(names == ["Leg Swings"])
    }
}
