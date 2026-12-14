import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Two of the same machine, kettlebells marked in the other unit, a stack's unit read from
/// the history, and moving a planned workout to another day.
struct LooseEndsTests {
    let lb = LoadResolver(units: .imperial)

    @Test func aSecondLatPulldownHasItsOwnStack() throws {
        let pulldown = Catalog.shared.exercise("lat_pulldown")!
        let second = MachineWeights(unit: "kg", min: 5, step: 5, max: 100, name: "By the window")
        let g = Gym(id: "g", name: "Gym", items: ["lat_pulldown"],
                    weights: AvailableWeights(machines: ["lat_pulldown": MachineWeights(step: 10, max: 250, others: [second])]))
        #expect(lb.implement(for: pulldown, gym: g) == .stack(step: 10, max: 250))
        var r = lb
        r.machineChoice = ["lat_pulldown": 1]
        guard case let .machine(m) = r.implement(for: pulldown, gym: g) else { Issue.record("expected the kg stack"); return }
        #expect(m.unit == "kg" && m.pins.first == 5)
        // Out of range falls back to the first.
        r.machineChoice = ["lat_pulldown": 7]
        #expect(r.implement(for: pulldown, gym: g) == .stack(step: 10, max: 250))
        let w = try #require(g.weights?.machines?["lat_pulldown"])
        #expect(w.all.count == 2 && w.label(0, machine: "Lat pulldown") == "Lat pulldown 1" && w.label(1, machine: "Lat pulldown") == "By the window")
        // Encoded with its others, decoded the same.
        let back = try JSONDecoder().decode(MachineWeights.self, from: JSONEncoder().encode(w))
        #expect(back == w)
    }

    @Test func theChoiceIsSavedWithTheSetup() throws {
        let db = try AppDatabase.inMemory()
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "lat_pulldown", machine: 1))
        #expect(try db.setups(gymId: "g")["lat_pulldown"]?.machine == 1)
        let r = try Workouts(db: db).resolver(.imperial, gym: Gym(id: "g", name: "Gym", items: ["lat_pulldown"]))
        #expect(r.machineChoice["lat_pulldown"] == 1)
        // Back to the first machine with nothing else saved: the row goes.
        try db.saveSetup(ExerciseSetup(gymId: "g", exerciseId: "lat_pulldown", machine: 0))
        #expect(try db.setups(gymId: "g")["lat_pulldown"] == nil)
    }

    @Test func kilogramKettlebellsInAPoundGym() {
        let swing = Catalog.shared.exercise("kettlebell_swing")!
        let g = Gym(id: "g", name: "Home", items: ["kettlebells"], weights: AvailableWeights(kettlebells: [8, 12, 16, 20], kettlebell_unit: "kg"))
        let imp = lb.implement(for: swing, gym: g)
        guard case let .bells(m) = imp else { Issue.record("expected marked bells"); return }
        #expect(m.pins == [8, 12, 16, 20] && m.unit == "kg")
        // 40 lb rounds down onto the 16 (35.3 lb).
        #expect(m.onStack(lb.round(40, with: imp)) == 16)
        #expect(imp.marked != nil)
        // Marked in the user's own unit: plain kettlebells, nothing to convert.
        let same = Gym(id: "g", name: "Home", items: ["kettlebells"], weights: AvailableWeights(kettlebells: [18, 26, 35], kettlebell_unit: "lb"))
        #expect(lb.implement(for: swing, gym: same) == .kettlebells([18, 26, 35]))
        #expect(lb.implement(for: swing, gym: same).marked == nil)
    }

    @Test func roundKilogramsInAPoundLogPointToAKilogramStack() {
        let kg = Units.kgPerLb
        // Typed as 154 and 104.5 lb (70 and 47.5 kg), and 110 lb (≈ 50 kg).
        let guess = MachineHistory.guess(kg: [154 * kg, 104.5 * kg, 110 * kg], units: .imperial)
        #expect(guess?.unit == "kg")
        #expect(guess?.printed == [47.5, 70])
        #expect(guess?.logged == [104.5, 154])
        // Plain pound numbers say nothing.
        #expect(MachineHistory.guess(kg: [100 * kg, 110 * kg, 120 * kg], units: .imperial) == nil)
        #expect(MachineHistory.guess(kg: [], units: .imperial) == nil)
    }

    @Test func aMovedProgramWorkoutKeepsItsNewDay() throws {
        let f = try Fixture()
        try f.db.writer.write { db in
            try PlanRecord(id: "prog1", kind: "program", source: "outbox", receivedAt: Fixture.now, status: "active", payload: ProgramTests.program).insert(db)
        }
        let programs = Programs(db: f.db, timeZone: Fixture.tz)
        try programs.move(planId: "prog1", ref: "w1-2", to: "2026-12-23")
        let s = ProgramSchedule(try #require(try programs.active()?.programPlan), calendar: Fixture.cal)
        #expect(s.entries.first { $0.id == "w1-2" }?.date == "2026-12-23")
        #expect(s.entries.prefix(4).map(\.id) == ["w1-1", "w1-2", "w1-3", "w1-4"])
    }

    @Test func aMovedPlanSessionKeepsItsNewDay() throws {
        let db = try AppDatabase.inMemory()
        let payload = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"plan_id":"p1","plan":{"based_on_snapshot_id":"S","rationale":"x","sessions":[
          {"ref":"A","name":"Upper","date":"2026-12-14","estimated_minutes":40,"blocks":[]},
          {"ref":"B","name":"Lower","estimated_minutes":40,"blocks":[]}]}}
        """.utf8))
        try db.writer.write { try PlanRecord(id: "p1", kind: "plan", source: "outbox", receivedAt: .now, status: "inbox", payload: payload).insert($0) }
        let programs = Programs(db: db)
        try programs.move(planId: "p1", ref: "B", to: "2026-12-16")
        try programs.move(planId: "p1", ref: "A", to: "2026-12-15")
        let plan = try #require(try db.writer.read { try PlanRecord.fetchOne($0, key: "p1") }?.workoutPlan)
        #expect(plan.sessions.map(\.date) == ["2026-12-15", "2026-12-16"])
    }
}
