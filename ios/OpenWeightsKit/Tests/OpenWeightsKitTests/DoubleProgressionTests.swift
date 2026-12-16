import Foundation
import Testing
@testable import OpenWeightsKit

/// Double progression (plan `progression: "double"`): the same weight until every set reaches
/// the top of the rep range, then one step heavier on the gym's equipment.
struct DoubleProgressionTests {
    static let session = try! JSONDecoder().decode(SessionPlan.self, from: Data("""
    {"ref":"A","name":"Press","estimated_minutes":20,"blocks":[
      {"type":"straight","exercises":[{"exercise_id":"incline_dumbbell_press","name":"Incline Dumbbell Press","progression":"double",
        "sets":[{"count":3,"reps":[10,12],"intensity":{"load":20}}]}]}]}
    """.utf8))

    /// Logs the session with these reps at its planned weight, then builds it again.
    func next(after reps: [Int]?) throws -> (first: WorkoutDraft.Item, next: WorkoutDraft.Item) {
        let db = try AppDatabase.inMemory()
        let workouts = Workouts(db: db)
        var w = try workouts.draft(plan: nil, session: Self.session, gym: nil)
        let first = w.items[0]
        if let reps {
            for (j, r) in reps.enumerated() { w.items[0].sets[j].reps = r; w.items[0].sets[j].done = true }
            try workouts.finish(w, sessionRpe: nil)
        }
        return (first, try workouts.draft(plan: nil, session: Self.session, gym: nil).items[0])
    }

    @Test func startsAtThePlansWeight() throws {
        let (first, next) = try next(after: nil)
        #expect(first.sets.map(\.suggestedLoad) == [20, 20, 20])
        #expect(next.sets.map(\.suggestedLoad) == [20, 20, 20])
        #expect(first.asksEffort == false) // reps decide the weight, not how hard it felt
    }

    @Test func goesUpOnceEverySetHitsTheTop() throws {
        let (first, next) = try next(after: [12, 12, 12])
        let up = LoadResolver.nextLoad(after: 20, up: true, implement: first.implement)
        #expect(up > 20)
        #expect(next.sets.map(\.suggestedLoad) == [up, up, up])
    }

    @Test func staysUntilThen() throws {
        #expect(try next(after: [12, 12, 10]).next.sets.map(\.suggestedLoad) == [20, 20, 20])
        #expect(try next(after: [12, 12]).next.sets.map(\.suggestedLoad) == [20, 20, 20]) // a set short
    }
}
