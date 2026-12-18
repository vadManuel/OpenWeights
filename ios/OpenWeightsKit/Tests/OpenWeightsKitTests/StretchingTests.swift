import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Stretching (canvas page "Stretching"): its own session of stretches. Not a workout day,
/// no score, no effort question; one-side holds run left, switch, right; Apple Health Flexibility.
struct StretchingTests {
    let utc = TimeZone(identifier: "UTC")!
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readyRoutinesAreRealTimedStretches() {
        #expect(Stretching.routines.map(\.name) == ["Stretch: full body", "Stretch: hips and hamstrings", "Stretch: shoulders and upper back",
                                                    "Stretch: after a run", "Stretch: lower back"])
        for r in Stretching.routines {
            for b in r.blocks { for p in b.exercises ?? [] {
                let ex = Catalog.shared.exercise(p.exercise_id)
                #expect(ex?.pattern == "mobility" && ex?.measure == .time, "\(p.exercise_id)")
                #expect(p.sets.allSatisfy { ($0.time_s ?? 0) >= 30 })
            } }
            #expect((5...12).contains(r.estimated_minutes), "\(r.name): \(r.estimated_minutes) min")
        }
        #expect(Stretching.shortName("Stretch: hips and hamstrings") == "Hips and hamstrings")
        #expect(Stretching.shortName("Evening mobility") == "Evening mobility")
        #expect(Catalog.shared.exercise("lying_glute")?.unilateral == true)
        #expect(Catalog.shared.exercise("childs_pose")?.unilateral == false)
    }

    func draft(_ routine: SessionPlan) throws -> WorkoutDraft {
        try Workouts(db: AppDatabase.inMemory(), timeZone: utc).draft(plan: nil, session: routine, gym: nil)
    }

    /// Lying Glute, 40 s each side: get ready 5 s, left 40, switch 8 ("Switch sides", pips, "Go"),
    /// right 40; then straight on to the next stretch with no Continue.
    @Test func oneSideStretchRunsLeftSwitchRight() throws {
        let hips = Stretching.routines[1]
        var w = try draft(hips)
        #expect(w.isStretch)
        let glute = try #require(w.items.firstIndex { $0.exerciseId == "lying_glute" })
        #expect(w.items[glute].twoSides && w.items[glute].restS == 0 && !w.items[glute].asksEffort)
        // Start at the glute stretch.
        for k in 0..<glute { for j in w.items[k].sets.indices { w.items[k].sets[j].done = true } }
        _ = w.startGuide(now: t0)
        #expect(w.guide?.phase == .ready && w.guide?.endsAt == t0.addingTimeInterval(5))
        _ = w.tick(now: t0.addingTimeInterval(5))
        let start = t0.addingTimeInterval(5)
        #expect(w.guide?.phase == .hold && w.guide?.total == 88) // 40 + 8 + 40
        #expect(w.stretchSide(now: start.addingTimeInterval(10))?.side == .first)
        var events: [GuideEvent] = []
        for s in 1...47 { events += w.tick(now: start.addingTimeInterval(Double(s) - 0.01)) }
        #expect(events.contains(.halfway(switchSides: true)))
        #expect(w.stretchSide(now: start.addingTimeInterval(44))?.side == .switching)
        for s in 48...50 { events += w.tick(now: start.addingTimeInterval(Double(s) - 0.01)) }
        #expect(events.filter { if case .pip = $0 { return true }; return false }.count == 3)
        #expect(events.contains(.secondSide))
        #expect(w.stretchSide(now: start.addingTimeInterval(60))?.side == .second)
        // The hold ends: the next stretch gets ready by itself.
        _ = w.tick(now: start.addingTimeInterval(88))
        #expect(w.items[glute].sets[0].done && w.items[glute].sets[0].timeS == 40)
        #expect(w.guide?.phase == .ready)
        if case let .set(i, _)? = w.guideStep { #expect(i == glute + 1) } else { Issue.record("not on the next stretch") }
    }

    func logged(_ db: AppDatabase, _ w: Workouts, day: String, ids: [String], seconds: Int = 40) throws {
        var d = w.emptyDraft(gym: nil, now: LocalCalendar(timeZone: utc).date(day)!.addingTimeInterval(18 * 3600))
        d.items = try ids.enumerated().map { k, id in
            var it = try w.item(for: id, group: k, gym: nil)
            it.sets[0].timeS = seconds
            it.sets[0].reps = id.contains("curl") ? 8 : nil
            it.sets[0].load = id.contains("curl") ? 30 : nil
            it.sets[0].done = true
            return it
        }
        _ = try w.finish(d, sessionRpe: nil, endedAt: d.startedAt.addingTimeInterval(600))
    }

    /// Stretch-only days aren't workouts: Workouts and Weeks in a row don't count them, the score
    /// gets no point; the Stretching award and Calories burned do.
    @Test func stretchDaysAreNotWorkoutDays() throws {
        let db = try AppDatabase.inMemory()
        var p = Profile(); p.sex = "male"; p.birth_year = 1996; p.height_cm = 178
        try db.setSetting(.profile, p)
        try db.saveWeight(kg: 80, on: "2026-12-01")
        let w = Workouts(db: db, timeZone: utc)
        try logged(db, w, day: "2026-12-07", ids: ["dumbbell_alternate_bicep_curl"])
        for d in ["2026-12-08", "2026-12-09", "2026-12-10", "2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17"] {
            try logged(db, w, day: d, ids: ["childs_pose", "lying_glute"])
        }
        let log = try TrainingLog.load(db)
        #expect(log.sessions.filter(\.stretch).count == 10)
        let cal = LocalCalendar(timeZone: utc)
        let score = Score.compute(log, today: "2026-12-18", calendar: cal)
        #expect(score?.points.filter(\.workout).count == 1)
        let awards = Dictionary(uniqueKeysWithValues: AwardBook.compute(log, score: score, units: .imperial, targetPerWeek: 3, today: "2026-12-18",
                                                                       calendar: cal).map { ($0.id, $0) })
        #expect(awards["workouts"]?.progress == 1)
        #expect(awards["stretch"]?.earned == ["2026-12-17"]) // the 10th
        #expect(awards["stretch"]?.earnedIn.first.flatMap { $0 } != nil)
        let kcal = try db.writer.read { try Calories.all($0) }
        let stretchKcal = try #require(log.sessions.last { $0.stretch }.flatMap { kcal[$0.id]?.total })
        let liftKcal = try #require(log.sessions.first { !$0.stretch }.flatMap { kcal[$0.id]?.total })
        #expect(stretchKcal > 0 && stretchKcal < liftKcal) // stretching's rate, not lifting's
        #expect(awards["kcal"]?.progress ?? 0 > liftKcal) // stretching counts toward Calories burned
        #expect(try db.writer.read { try Stretching.sessionIds($0) }.count == 10)
    }

    @Test func stretchSessionsSaveToHealthAsFlexibility() throws {
        let db = try AppDatabase.inMemory()
        let w = Workouts(db: db, timeZone: utc)
        try logged(db, w, day: "2026-12-08", ids: ["childs_pose"])
        try logged(db, w, day: "2026-12-09", ids: ["dumbbell_alternate_bicep_curl", "childs_pose"])
        let saves = try db.writer.read { try HealthSync.toSave($0) }
        #expect(saves.map(\.modality) == ["stretch", nil])
    }
}
