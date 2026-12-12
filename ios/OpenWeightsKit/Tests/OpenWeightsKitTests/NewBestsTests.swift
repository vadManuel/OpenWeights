import Foundation
import Testing
@testable import OpenWeightsKit

struct NewBestsTests {
    func set(_ load: Double, _ reps: Int, rpe: Double? = nil, done: Bool = true) -> WorkoutDraft.PlannedSet {
        var s = WorkoutDraft.PlannedSet(targetReps: .exact(reps), suggestedLoad: load)
        s.done = done; s.rpe = rpe
        return s
    }

    func item(_ id: String, _ sets: [WorkoutDraft.PlannedSet], phase: String? = nil) -> WorkoutDraft.Item {
        var i = WorkoutDraft.Item(exerciseId: id, name: id, measure: .loadReps, restS: 120, group: 0, groupKind: nil,
                                  restBetweenS: nil, roundRestS: nil, sets: sets, calibrate: false)
        i.phase = phase
        return i
    }

    /// Bench has history (best 82.5 × 5); squat has none.
    func seeded() throws -> AppDatabase {
        let db = try AppDatabase.inMemory()
        let item = InboxItem(id: "h1", kind: .history(id: "h1", payload: try JSONDecoder().decode(HistoryImport.self, from: Data(HistoryTests.json.utf8))))
        try InboxApplier().apply([item], source: "outbox", to: db)
        return db
    }

    @Test func aLiftThatBeatsItsBestIsNewAndOneNeverDoneIsNot() throws {
        let db = try seeded()
        let w = Workouts(db: db)
        let draft = WorkoutDraft(planId: nil, name: "Push", gymId: nil, startedAt: Date(timeIntervalSince1970: 1_738_400_000), intent: nil, items: [
            item("barbell_bench_press", [set(200, 1)], phase: "warmup"), // warm-ups never count
            item("barbell_bench_press", [set(80, 5), set(85, 5), set(90, 5, done: false)]),
            item("barbell_back_squat", [set(140, 5)]), // first time: no record to beat
        ])
        _ = try w.finish(draft, sessionRpe: nil)
        let bests = try w.newBests(in: draft)
        #expect(bests.count == 1)
        #expect(bests.first?.exerciseId == "barbell_bench_press" && bests.first?.load == 85 && bests.first?.reps == 5)
        #expect(abs((bests.first?.gain ?? 0) - (85.0 / 82.5 - 1)) < 1e-9)
    }

    @Test func matchingTheOldBestIsNotNew() throws {
        let db = try seeded()
        let w = Workouts(db: db)
        let draft = WorkoutDraft(planId: nil, name: "Push", gymId: nil, startedAt: Date(timeIntervalSince1970: 1_738_400_000), intent: nil,
                                 items: [item("barbell_bench_press", [set(82.5, 5)])])
        _ = try w.finish(draft, sessionRpe: nil)
        #expect(try w.newBests(in: draft).isEmpty)
    }
}
