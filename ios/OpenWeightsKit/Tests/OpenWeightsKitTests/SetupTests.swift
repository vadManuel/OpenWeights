import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Bar weights per bar type, plate-loaded machines with a saved sled, saved machine setup,
/// and assisted bodyweight sets.
struct SetupTests {
    func session(_ json: String) throws -> SessionPlan {
        try JSONDecoder().decode(SessionPlan.self, from: Data(json.utf8))
    }

    func db() throws -> AppDatabase {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.imperial)
        return db
    }

    @Test func barsHaveTheirOwnWeights() throws {
        let catalog = Catalog.shared
        let gym = Gym(id: "g", name: "Gym", items: ["barbell", "ez_bar", "trap_bar", "smith_machine", "bench", "squat_rack"],
                      weights: AvailableWeights(barbell: 45, plates: [45, 45, 25, 10, 5, 2.5], trap_bar: 60, smith_bar: 15))
        let r = LoadResolver(units: .imperial, catalog: catalog)
        func bar(_ id: String) throws -> (Double, String?) {
            let ex = try #require(catalog.exercise(id))
            guard case let .barbell(b, _) = r.implement(for: ex, gym: gym) else { Issue.record("\(id) isn't a bar"); return (0, nil) }
            return (b, r.barKind(for: ex, gym: gym))
        }
        #expect(try bar("barbell_back_squat") == (45, "barbell"))
        // Not set: the standard EZ bar. Set: this gym's trap and Smith bars.
        if let ez = catalog.exercises.first(where: { $0.equipment.contains("ez_bar") }) { #expect(try bar(ez.id).0 == 25) }
        if let trap = catalog.exercises.first(where: { $0.equipment == ["trap_bar"] }) { #expect(try bar(trap.id) == (60, "trap_bar")) }
        if let smith = catalog.exercises.first(where: { $0.equipment.contains("smith_machine") && !$0.equipment.contains("leg_press") }) {
            #expect(try bar(smith.id) == (15, "smith_machine"))
        }
    }

    @Test func plateLoadedMachinesCountTheSledOnceItIsSaved() throws {
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let gym = Gym(id: "g", name: "Gym", items: ["leg_press"], weights: AvailableWeights(plates: [45, 45, 45, 25, 10]))
        try db.writer.write { try gym.insert($0) }
        let plan = try session("""
            {"ref":"A","name":"Legs","estimated_minutes":30,"blocks":[{"type":"straight","exercises":[
              {"exercise_id":"leg_press","name":"Leg Press","sets":[{"count":1,"reps":10,"intensity":{"load":390}}]}]}]}
            """)
        // No sled yet: plates only, and the load is what's on the horns.
        var draft = try w.draft(plan: nil, session: plan, gym: gym)
        #expect(draft.items[0].implement == .plateLoaded(sled: nil, platePairs: [45, 45, 45, 25, 10]))
        // Every plate on each horn is 170 a side: 340, the most it makes under 390.
        #expect(draft.items[0].sets[0].suggestedLoad == 340)
        #expect(LoadResolver.platesPerSide(load: 340, implement: draft.items[0].implement!) == [45, 45, 45, 25, 10])

        // With a 118 lb sled saved, the sled counts: 118 + 2 × 135 = 388.
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "leg_press", sledKg: Units.imperial.kg(fromLoad: 118)))
        draft = try w.draft(plan: nil, session: plan, gym: gym)
        guard case let .plateLoaded(sled, _)? = draft.items[0].implement else { Issue.record("not plate-loaded"); return }
        #expect(abs((sled ?? 0) - 118) < 0.01)
        let load = try #require(draft.items[0].sets[0].suggestedLoad)
        #expect(abs(load - 388) < 0.01)
        #expect(LoadResolver.platesPerSide(load: load, implement: draft.items[0].implement!) == [45, 45, 45])
    }

    @Test func setupIsSavedPerGymAndClearedWhenEmpty() throws {
        let db = try db()
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "cable_row", pulley: 3, attachment: "Single handle", note: nil))
        try db.saveSetup(ExerciseSetup(gymId: "other", exerciseId: "cable_row", pulley: 7))
        #expect(try db.setups(gymId: "g")["cable_row"]?.pulley == 3)
        #expect(try db.setups(gymId: "other")["cable_row"]?.pulley == 7)
        #expect(try db.setups(gymId: nil).isEmpty)
        // Saving it again replaces it; saving it empty removes it.
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "cable_row", pulley: 4))
        #expect(try db.setups(gymId: "g")["cable_row"]?.attachment == nil)
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "cable_row"))
        #expect(try db.setups(gymId: "g").isEmpty)
    }

    @Test func assistedSetsStartFromLastTimesHelp() throws {
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let plan = try session("""
            {"ref":"A","name":"Pull","estimated_minutes":30,"blocks":[{"type":"straight","exercises":[
              {"exercise_id":"assisted_pull_up_machine","name":"Assisted Pull-up","sets":[{"count":2,"reps":8,"intensity":{"rpe":8,"assisted":true}}]}]}]}
            """)
        // First time: no help to start from.
        var draft = try w.draft(plan: nil, session: plan, gym: nil)
        #expect(draft.items[0].assisted == true && draft.items[0].sets[0].suggestedLoad == nil)
        // Log 50 lb of help (stored negative), then the next workout starts there.
        draft.items[0].sets[0].load = -50
        draft.items[0].sets[0].reps = 8
        draft.items[0].sets[0].done = true
        _ = try w.finish(draft, sessionRpe: nil)
        draft = try w.draft(plan: nil, session: plan, gym: nil)
        let help = try #require(draft.items[0].sets[0].suggestedLoad)
        #expect(abs(help + 50) < 0.01)
    }

    /// The assisted machine is assisted whatever the plan says (#33): help shows as help and is
    /// stored negative, never as added weight. With no help logged it starts from last time at
    /// another gym, else body weight minus what the lat pulldown says can be pulled.
    @Test func assistedByTheExerciseWithAStartingHelp() throws {
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let plan = try session("""
            {"ref":"B","name":"Back","estimated_minutes":30,"blocks":[{"type":"straight","exercises":[
              {"exercise_id":"assisted_pull_up_machine","name":"Assisted Pull-up","sets":[{"count":3,"reps":8,"intensity":{"rpe":8}}]}]}]}
            """)
        var draft = try w.draft(plan: nil, session: plan, gym: nil)
        #expect(draft.items[0].assisted == true && draft.items[0].sets[0].suggestedLoad == nil)
        #expect(try w.item(for: "assisted_pull_up_machine", group: 1, gym: nil).assisted == true)
        #expect(try w.item(for: "pull_up", group: 1, gym: nil).assisted == nil)

        // 200 lb body weight and a 140 × 8 lat pulldown at RPE 8: about 60 lb of help.
        try db.saveWeight(kg: 200 * Units.kgPerLb, on: "2026-12-01")
        var pull = w.emptyDraft(gym: nil)
        pull.items = [try w.item(for: "lat_pulldown", group: 0, gym: nil)]
        pull.items[0].sets[0].load = 140
        pull.items[0].sets[0].reps = 8
        pull.items[0].sets[0].rpe = 8
        pull.items[0].sets[0].done = true
        _ = try w.finish(pull, sessionRpe: nil)
        draft = try w.draft(plan: nil, session: plan, gym: nil)
        let estimate = try #require(draft.items[0].sets[0].suggestedLoad)
        #expect(estimate < -50 && estimate > -70)

        // Help logged at another gym comes first.
        draft.items[0].sets[0].load = -45
        draft.items[0].sets[0].done = true
        draft.gymId = "elsewhere"
        _ = try w.finish(draft, sessionRpe: nil)
        let home = Gym(id: "home", name: "Home", items: ["assisted_pull_up_machine"])
        let next = try w.draft(plan: nil, session: plan, gym: home)
        #expect(abs((next.items[0].sets[0].suggestedLoad ?? 0) + 45) < 0.01)
    }

    @Test func oneSideAtATimeIsStillOneTap() throws {
        // The owner: a set done one side at a time logs with one Set done (no per-side steps).
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let plan = try session("""
            {"ref":"A","name":"Legs","estimated_minutes":30,"blocks":[{"type":"straight","exercises":[
              {"exercise_id":"bulgarian_split_squat","name":"Bulgarian Split Squat","sets":[{"count":2,"reps":8,"intensity":{"load":35}}]}]}]}
            """)
        var draft = try w.draft(plan: nil, session: plan, gym: nil)
        #expect(draft.items[0].perSide == true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        _ = draft.startGuide(now: now)
        _ = draft.completeStep(now: now)
        #expect(draft.items[0].sets[0].done)
    }

    @Test func savingASledMovesThatMachinesLoggedLoads() throws {
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let gym = Gym(id: "g", name: "Gym", items: ["leg_press"], weights: AvailableWeights(plates: [45, 45, 45, 25, 10]))
        try db.writer.write { try gym.insert($0) }
        let plan = try session("""
            {"ref":"A","name":"Legs","estimated_minutes":30,"blocks":[{"type":"straight","exercises":[
              {"exercise_id":"leg_press","name":"Leg Press","sets":[{"count":1,"reps":10,"intensity":{"load":270}}]}]}]}
            """)
        var draft = try w.draft(plan: nil, session: plan, gym: gym)
        draft.items[0].sets[0].load = 270
        draft.items[0].sets[0].reps = 10
        draft.items[0].sets[0].done = true
        _ = try w.finish(draft, sessionRpe: nil)
        func logged() throws -> Double { try #require(try db.writer.read { try Double.fetchOne($0, sql: "SELECT load_kg FROM set_log") }) }
        let plates = try logged()
        // 118 lb sled saved: the same plates now log as 388.
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "leg_press", sledKg: Units.imperial.kg(fromLoad: 118)))
        #expect(abs(Units.imperial.load(fromKg: try logged()) - 388) < 0.01)
        // Another gym's setup leaves it alone; removing the sled puts it back.
        try db.saveSetup(ExerciseSetup(gymId: "other", exerciseId: "leg_press", sledKg: 50))
        #expect(abs(Units.imperial.load(fromKg: try logged()) - 388) < 0.01)
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "leg_press"))
        #expect(abs(try logged() - plates) < 0.0001)
    }

    @Test func exerciseNamesDropNumbering() {
        #expect(ExerciseName.plain("1a. Dumbbell Shoulder Press, palms in") == "Dumbbell Shoulder Press, palms in")
        #expect(ExerciseName.plain("A1: Bench Press") == "Bench Press")
        #expect(ExerciseName.plain("B2) Cable Row") == "Cable Row")
        #expect(ExerciseName.plain("A1 Bench Press") == "Bench Press")
        for n in ["T-Bar Row", "21s Curl", "3/4 Sit-up", "V-Up", "Z Press", "90/90 Hip Switch"] { #expect(ExerciseName.plain(n) == n) }
    }

    @Test func aPlanStaysOpenUntilEverySessionIsLogged() throws {
        let db = try db()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data("""
            {"plan_id":"p1","plan":{"based_on_snapshot_id":"s","rationale":"Two days.","sessions":[
              {"ref":"A","name":"Upper","estimated_minutes":40,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Bench","sets":[{"count":1,"reps":5,"intensity":{"load":135}}]}]}]},
              {"ref":"B","name":"Lower","estimated_minutes":40,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Squat","sets":[{"count":1,"reps":5,"intensity":{"load":185}}]}]}]}]}}
            """.utf8))
        let record = PlanRecord(id: "p1", kind: "plan", source: "outbox", receivedAt: .now, status: "inbox", payload: payload)
        try db.writer.write { try record.insert($0) }
        func log(_ i: Int) throws {
            var d = try w.draft(plan: record, session: try #require(record.workoutPlan?.sessions[i]), gym: nil)
            d.items[0].sets[0].fillFromTarget()
            d.items[0].sets[0].done = true
            _ = try w.finish(d, sessionRpe: nil)
        }
        func status() throws -> String? { try db.writer.read { try PlanRecord.fetchOne($0, key: "p1")?.status } }
        try log(0)
        // Upper is logged; Lower is still waiting, so the plan stays open.
        #expect(try w.loggedSessions(plan: "p1") == ["A"])
        #expect(try status() == "inbox")
        try log(1)
        #expect(try status() == "completed")
    }
}
