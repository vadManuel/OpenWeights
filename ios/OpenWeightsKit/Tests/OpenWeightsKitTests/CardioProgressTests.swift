import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Cardio that grows: a program week's cardio_scale, and "auto" blocks that get about 10%
/// longer after each session that went well, up to the plan's limit (owner, Dec 16).
struct CardioProgressTests {
    static func block(_ json: String) -> Block { try! JSONDecoder().decode(Block.self, from: Data(json.utf8)) }

    static let run = block("""
    {"type":"cardio","modality":"run","progression":"auto","max_minutes":35,"segments":[
      {"kind":"warmup","duration_s":300},{"kind":"steady","duration_s":1200,"target":{"zone":2}},{"kind":"cooldown","duration_s":300}]}
    """)
    static let walkRun = block("""
    {"type":"cardio","modality":"run","progression":"auto","segments":[
      {"kind":"repeat","times":7,"segments":[{"kind":"recover","duration_s":60},{"kind":"work","duration_s":120}]}]}
    """)

    @Test func scalingGrowsTheMainPartOnly() {
        let b = Self.run.scalingCardio(by: 1.1)
        #expect(b.segments?.map(\.duration_s) == [300, 1320, 300]) // 20 → 22 min; warm-up and cool-down stay
        #expect(Self.walkRun.scalingCardio(by: 1.1).segments?[0].times == 8) // one more round
        #expect(Self.walkRun.scalingCardio(by: 1.1).segments?[0].segments?.map(\.duration_s) == [60, 120])
    }

    @Test func thePlansLimitCaps() {
        let b = Self.run.scalingCardio(by: 2)
        #expect(CardioPlanText.seconds(b.segments ?? []).map { $0 <= 35 * 60 } == true)
        #expect(b.segments?[1].duration_s == 1500) // 5 + 25 + 5 = 35 min
    }

    @Test func nextStepFollowsHowItWent() {
        let p = CardioProgress()
        #expect(p.next(completed: true, feel: .easy).factor == 1.1)
        #expect(p.next(completed: true, feel: nil).factor == 1.1)
        #expect(p.next(completed: false, feel: .right).factor == 1)
        let once = p.next(completed: true, feel: .hard)
        #expect(once.factor == 1 && once.hard == 1)
        let twice = once.next(completed: true, feel: .hard)
        #expect(twice.factor == 0.95 && twice.hard == nil)
    }

    static let program: JSONValue = try! JSONDecoder().decode(JSONValue.self, from: Data("""
    {"program_id":"p1","program":{"based_on_snapshot_id":"S","name":"Runs","intent":"x","start_date":"2026-12-21",
     "split":"Runs","days":["tue"],"calendar_weeks":true,
     "templates":[{"ref":"R1","name":"Easy run","estimated_minutes":30,"blocks":[
       {"type":"cardio","modality":"run","progression":"auto","max_minutes":35,"segments":[
         {"kind":"warmup","duration_s":300},{"kind":"steady","duration_s":1200,"target":{"zone":2}},{"kind":"cooldown","duration_s":300}]}]}],
     "rotation":["R1"],
     "weeks":[{"week":1,"phase":"accumulation"},{"week":2,"phase":"accumulation","cardio_scale":1.1},{"week":3,"phase":"deload","cardio_scale":0.7}]}}
    """.utf8))

    @Test func weeksScaleCardioAndSessionsMoveItOn() throws {
        let db = try AppDatabase.inMemory()
        let record = PlanRecord(id: "p1", kind: "program", source: "outbox", receivedAt: .now, status: "active", payload: Self.program)
        try db.writer.write { try record.insert($0) }
        let cal = LocalCalendar(timeZone: TimeZone(identifier: "America/Chicago")!)
        var s = ProgramSchedule(try #require(record.programPlan), calendar: cal)
        #expect(s.entries.map { $0.session.blocks[0].segments?[1].duration_s } == [1200, 1320, 840])
        #expect(s.entries[0].template == "R1")

        // Week 1's run, done in full and easy: the block moves on 10%.
        let workouts = Workouts(db: db)
        var w = try workouts.draft(plan: record, session: s.entries[0].session, gym: nil)
        w.planId = Programs.sessionPlanId(program: "p1", entry: s.entries[0].id)
        #expect(w.cardio[0].autoProgress == true)
        w.cardio[0].done = true
        w.cardio[0].rpe = CardioFeel.easy.rpe
        try workouts.finish(w, sessionRpe: 5)
        let after = try #require(try db.writer.read { try PlanRecord.fetchOne($0, key: "p1") }?.programPlan)
        #expect(after.cardio_progress?["R1:0"]?.factor == 1.1)
        s = ProgramSchedule(after, calendar: cal)
        #expect(s.entries[1].session.blocks[0].segments?[1].duration_s == 1440) // 20 min × 1.1 × 1.1, rounded to 30 s

        // The assistant sees how far the run has grown.
        let snap = try SnapshotBuilder(appVersion: "test").build(db, now: .now, timeZone: TimeZone(identifier: "America/Chicago")!)
        let growth = try #require(snap.program?.cardio_growth?.first)
        #expect(growth.template == "R1" && growth.factor == 1.1 && growth.modality == "run")
        #expect(growth.minutes_now == 32 && growth.max_minutes == 35) // 5 + 22 + 5
    }
}
