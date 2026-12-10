import Foundation
import Testing
@testable import OpenWeightsKit

struct LoadResolverTests {
    let lb = LoadResolver(units: .imperial)
    let home = Gym(id: "h", name: "Home", items: ["barbell", "squat_rack", "incline_bench", "adjustable_dumbbells"],
                   weights: AvailableWeights(dumbbells: .range(min: 5, max: 52.5, step: 2.5), barbell: 45,
                                             plates: [45, 45, 25, 10, 5, 2.5]))

    @Test func rpeTargetRoundsToPlates() throws {
        let squat = Catalog.shared.exercise("barbell_back_squat")!
        let e1rmKg = 339.17 * Units.kgPerLb
        let t = try #require(lb.target(Intensity(rpe: 8), reps: .exact(5), measure: .loadReps, e1rmKg: e1rmKg, topSet: nil))
        #expect(abs(t - 275) < 0.1)
        let imp = lb.implement(for: squat, gym: home)
        #expect(imp == .barbell(bar: 45, platePairs: [45, 45, 25, 10, 5, 2.5]))
        #expect(lb.round(t, with: imp) == 275) // 45 + 2 × (45 + 45 + 25)
        #expect(lb.round(282, with: imp) == 280) // 45 + 2 × 117.5
        #expect(lb.round(400, with: imp) == 310) // everything on the bar
    }

    @Test func backoffsAndDumbbells() throws {
        let press = Catalog.shared.exercise("incline_dumbbell_press")!
        let imp = lb.implement(for: press, gym: home)
        guard case .dumbbells(let list) = imp else { Issue.record("expected dumbbells"); return }
        #expect(list.first == 5 && list.last == 52.5)
        let back = try #require(lb.target(Intensity(pct_of_top: 0.88), reps: .exact(8), measure: .loadReps, e1rmKg: nil, topSet: 60))
        #expect(lb.round(back, with: imp) == 52.5) // 52.8 → 52.5
        #expect(lb.round(80, with: imp) == 52.5) // capped by what the gym has
        #expect(lb.round(3, with: imp) == 5)
    }

    @Test func noHistoryMeansCalibration() {
        #expect(lb.target(Intensity(rpe: 8), reps: .range(8, 10), measure: .loadReps, e1rmKg: nil, topSet: nil) == nil)
        #expect(lb.target(Intensity(load: 30), reps: .exact(10), measure: .loadReps, e1rmKg: nil, topSet: nil) == 30)
        #expect(lb.target(Intensity(rpe: 8, bodyweight: true), reps: .exact(8), measure: .bodyweight, e1rmKg: 100, topSet: nil) == nil)
    }

    @Test func alternateEquipmentAndMachines() {
        let goblet = Catalog.shared.exercise("goblet_squat")!
        guard case .dumbbells = lb.implement(for: goblet, gym: home) else { Issue.record("goblet squat should use dumbbells at home"); return }
        let pushdown = Catalog.shared.exercise("triceps_pushdown")!
        let work = Gym(id: "w", name: "Work", items: ["cable_machine"])
        #expect(lb.implement(for: pushdown, gym: work) == .stack(step: 10, max: nil))
        #expect(lb.round(57, with: .stack(step: 10, max: nil)) == 50)
    }
}

struct PlanModelTests {
    @Test func decodesTheDocExample() throws {
        let md = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "docs/plan-schema.md"), encoding: .utf8)
        let json = try #require(md.components(separatedBy: "```json\n").last?.components(separatedBy: "```").first)
        let plan = try JSONDecoder().decode(WorkoutPlan.self, from: Data(json.utf8))
        #expect(plan.sessions.first?.blocks.count == 4)
        #expect(plan.sessions.first?.blocks.first?.exercises?.first?.sets.last?.intensity.pct_of_top == 0.88)
        #expect(plan.sessions.first?.blocks[1].exercises?.first?.sets.first?.reps == .range(8, 10))
        #expect(plan.sessions.first?.blocks.last?.phase == "cooldown")
    }
}

struct WorkoutsTests {
    func plan(gym: String) throws -> (PlanRecord, SessionPlan) {
        let json = """
        {"plan_id":"p1","plan":{"based_on_snapshot_id":"S","rationale":"x","sessions":[{"ref":"A","name":"Lower","gym_id":"\(gym)","estimated_minutes":60,
          "blocks":[
            {"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Squat","sets":[
               {"count":1,"kind":"top","reps":5,"intensity":{"rpe":8}},{"count":2,"kind":"backoff","reps":5,"intensity":{"pct_of_top":0.9}}]}]},
            {"type":"straight","exercises":[{"exercise_id":"leg_press","name":"Leg Press","alternates":["goblet_squat"],"sets":[
               {"count":3,"reps":[10,12],"intensity":{"rpe":8}}]}]},
            {"type":"cardio","modality":"bike","segments":[{"kind":"steady","duration_s":600,"target":{"zone":2}}]}]}]}}
        """
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let record = PlanRecord(id: "p1", kind: "plan", source: "outbox", receivedAt: Fixture.now, status: "inbox", payload: payload)
        return (record, try #require(record.workoutPlan?.sessions.first))
    }

    @Test func draftsWithLoadsAndSwaps() throws {
        let f = try Fixture()
        let w = Workouts(db: f.db, timeZone: Fixture.tz)
        let (record, session) = try plan(gym: "gym_home")
        let draft = try w.draft(plan: record, session: session, gym: f.home, now: Fixture.now)
        #expect(draft.items.map(\.exerciseId) == ["barbell_back_squat", "goblet_squat"]) // no leg press at home
        #expect(draft.items[1].substitutedFor == "leg_press")
        let squat = draft.items[0].sets
        #expect(squat.map(\.suggestedLoad) == [275, 245, 245]) // top from e1RM; back-offs 90% → plates
        #expect(draft.items[1].calibrate) // never done goblet squats
        #expect(draft.items[1].sets.allSatisfy { $0.suggestedLoad == nil })
    }

    @Test func finishSavesSetsInKgAndUpdatesThePlan() throws {
        let f = try Fixture()
        let w = Workouts(db: f.db, timeZone: Fixture.tz)
        let (record, session) = try plan(gym: "gym_home")
        try f.db.writer.write { try record.insert($0) }
        var draft = try w.draft(plan: record, session: session, gym: f.home, now: Fixture.now)
        for i in draft.items[0].sets.indices { draft.items[0].sets[i].done = true; draft.items[0].sets[i].rpe = 8 }
        let id = try w.finish(draft, sessionRpe: 7, endedAt: Fixture.now.addingTimeInterval(3600))
        let (sets, plan) = try f.db.writer.read { db in
            (try SetLog.fetchAll(db, sql: "SELECT l.* FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id WHERE e.session_id = ?", arguments: [id]),
             try PlanRecord.fetchOne(db, key: "p1")!)
        }
        #expect(sets.count == 3)
        #expect(abs(sets[0].loadKg! - 275 * Units.kgPerLb) < 0.001)
        #expect(plan.status == "partial")
        #expect(plan.completionPct == 50)
        #expect(plan.completedSessionId == id)
        #expect(plan.substitutions == 1)
        #expect(try w.currentE1rmKg("barbell_back_squat") != nil)
    }
}

struct ProgramTests {
    static let program: JSONValue = try! JSONDecoder().decode(JSONValue.self, from: Data("""
    {"program_id":"prog1","program":{"based_on_snapshot_id":"S","name":"6-Week Strength","intent":"x","start_date":"2026-12-21",
     "split":"Upper/Lower","days":["mon","tue","thu","fri"],
     "templates":[
       {"ref":"UA","name":"Upper A","estimated_minutes":60,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Bench","sets":[{"count":4,"reps":5,"intensity":{"rpe":8}}]}]}]},
       {"ref":"LA","name":"Lower A","estimated_minutes":60,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Squat","sets":[{"count":4,"reps":5,"intensity":{"rpe":8}}]}]}]}],
     "rotation":["UA","LA","UA","LA"],
     "weeks":[{"week":1,"phase":"accumulation","rpe_offset":-1},{"week":2,"phase":"accumulation"},{"week":3,"phase":"deload","rpe_offset":-2,"volume_scale":0.5}]}}
    """.utf8))

    @Test func expandsWeeksIntoDatedAdjustedSessions() throws {
        let record = PlanRecord(id: "prog1", kind: "program", source: "outbox", receivedAt: Fixture.now, status: "inbox", payload: Self.program)
        let p = try #require(record.programPlan)
        let s = ProgramSchedule(p, calendar: Fixture.cal)
        #expect(s.entries.count == 12)
        #expect(s.entries.prefix(4).map(\.date) == ["2026-12-21", "2026-12-22", "2026-12-24", "2026-12-25"])
        #expect(s.entries[4].date == "2026-12-28")
        #expect(s.entries[0].session.name == "Upper A" && s.entries[1].session.name == "Lower A")
        let w1 = s.entries[0].session.blocks[0].exercises![0].sets[0]
        #expect(w1.intensity.rpe == 7 && w1.count == 4)
        let deload = s.entries[8].session.blocks[0].exercises![0].sets[0]
        #expect(deload.intensity.rpe == 6 && deload.count == 2)
        #expect(s.week(containing: "2026-12-30") == 2)
        #expect(s.lastDate == "2027-01-08")
    }

    @Test func acceptTrackAndFinish() throws {
        let f = try Fixture()
        let programs = Programs(db: f.db, timeZone: Fixture.tz)
        try f.db.writer.write { db in
            try PlanRecord(id: "old", kind: "program", source: "outbox", receivedAt: Fixture.now, status: "active", payload: Self.program).insert(db)
            try PlanRecord(id: "prog1", kind: "program", source: "outbox", receivedAt: Fixture.now, status: "inbox", payload: Self.program).insert(db)
        }
        #expect(try programs.incoming().map(\.id) == ["prog1"])
        try programs.accept("prog1")
        #expect(try programs.active()?.id == "prog1")
        #expect(try f.db.writer.read { try PlanRecord.fetchOne($0, key: "old")?.status } == "replaced")

        // Log the first scheduled session.
        let schedule = ProgramSchedule(try #require(try programs.active()?.programPlan), calendar: Fixture.cal)
        let entry = schedule.entries[0]
        let w = Workouts(db: f.db, timeZone: Fixture.tz)
        var draft = try w.draft(plan: nil, session: entry.session, gym: f.home)
        draft.planId = Programs.sessionPlanId(program: "prog1", entry: entry.id)
        draft.items[0].sets[0].done = true
        try w.finish(draft, sessionRpe: 7)
        #expect(try programs.completed("prog1") == ["w1-1"])
        #expect(try f.db.writer.read { try PlanRecord.fetchOne($0, key: "prog1")?.status } == "active") // logging doesn't end it

        // The snapshot reports the active program.
        let snap = try f.snapshot()
        #expect(snap.program?.name == "6-Week Strength")
        #expect(snap.program?.total_weeks == 3)

        try programs.finishIfOver(today: "2027-01-09")
        #expect(try programs.active() == nil)
    }

    @Test func tripGymWinsDuringItsDates() {
        let home = Gym(id: "h", name: "Home", items: [])
        let hotel = Gym(id: "t", name: "Hotel", items: [], temporaryFrom: "2026-12-14", temporaryUntil: "2026-12-18")
        let settings = GymSettings(default_gym_id: "h", by_day: ["tue": "h"])
        let pick = { (d: String) in GymResolution.gym(for: nil, date: d, gyms: [home, hotel], settings: settings, today: "2026-12-10", calendar: Fixture.cal)?.id }
        #expect(pick("2026-12-15") == "t")
        #expect(pick("2026-12-22") == "h")
        #expect(pick("2026-12-13") == "h")
    }
}
