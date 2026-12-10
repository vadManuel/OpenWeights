import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Seeds sessions through the import path: (day, exercise, [(kg, reps)]).
private func seed(_ db: AppDatabase, _ sessions: [(String, String, [(Double, Int)])], warmup: Bool = false) throws {
    let s = sessions.enumerated().map { k, x in
        HistoryImport.Session(external_id: "t:\(k):\(x.0):\(x.1)", started_at: "\(x.0)T12:00:00Z",
                              exercises: [.init(exercise_id: x.1, sets: x.2.map { .init(reps: $0.1, load_kg: $0.0, rpe: 9, warmup: warmup ? true : nil) })])
    }
    try db.writer.write { try HistoryImport(source: "test", sessions: s).apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
}

struct ProgressTests {
    let utc = TimeZone(identifier: "UTC")!

    @Test func trendRestartsAfterABreakSoTheHeadlineIsWhereYouAreNow() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, [("2026-01-05", "lat_pulldown", [(60, 6)]), ("2026-01-12", "lat_pulldown", [(65, 6)]),
                      ("2026-01-19", "lat_pulldown", [(70, 6)]),
                      // Four months off, then lighter.
                      ("2026-06-01", "lat_pulldown", [(45, 6)])])
        let lift = try #require(try ProgressStats(db: db, timeZone: utc).lifts(.year, today: "2026-06-02").first)
        #expect(lift.points.map(\.segment) == [0, 0, 0, 1])
        // The headline is the last point's own segment, not an average with January.
        #expect(abs(lift.currentKg - (TrainingMath.e1rm(load: 45, reps: 6, rpe: 9) ?? 0)) < 0.001)
        #expect(lift.changeKg < 0)
    }

    @Test func liftsSkipHighRepsBodyweightAndWarmups() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, [("2026-03-02", "dumbbell_curl", [(10, 20)]),   // 20 reps: no estimate
                      ("2026-03-02", "push_up", [(0, 15)])])           // no load
        try seed(db, [("2026-03-03", "barbell_bench_press", [(60, 5)])], warmup: true)
        #expect(try ProgressStats(db: db, timeZone: utc).lifts(.all, today: "2026-03-04").isEmpty)
    }

    @Test func consistencyCountsWeeksAndTheStreak() throws {
        let db = try AppDatabase.inMemory()
        // Mondays: Nov 16, 23, 30, Dec 7 2026. A gap week (Nov 23), then two weeks running.
        try seed(db, [("2026-11-17", "lat_pulldown", [(50, 8)]), ("2026-12-01", "lat_pulldown", [(50, 8)]),
                      ("2026-12-03", "lat_pulldown", [(50, 8)]), ("2026-12-08", "lat_pulldown", [(50, 8)])])
        let c = try ProgressStats(db: db, timeZone: utc).consistency(.all, today: "2026-12-10")
        #expect(c.weeks.map(\.workouts) == [1, 0, 2, 1])
        #expect(c.streak == 2)
    }

    @Test func workSetsPerMuscleCountHelpersAsHalf() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, [("2026-12-08", "barbell_bench_press", [(60, 5), (60, 5), (60, 5)])])
        let sets = try ProgressStats(db: db, timeZone: utc).muscleSets(today: "2026-12-10")
        #expect(sets.first { $0.name == "Chest" }?.thisWeek == 3)
        let arms = try #require(sets.first { $0.name == "Arms" })
        #expect(arms.thisWeek == 1.5) // triceps help
        #expect(sets.first { $0.name == "Legs" }?.thisWeek == 0)
    }
}

struct SwapTests {
    func draft(_ db: AppDatabase, gym: Gym) throws -> WorkoutDraft {
        let session = try JSONDecoder().decode(SessionPlan.self, from: Data("""
        {"ref":"s1","name":"Push","estimated_minutes":45,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Bench",
          "alternates":["dumbbell_bench_press"],"sets":[{"count":3,"reps":5,"intensity":{"rpe":8}}]}]}]}
        """.utf8))
        return try Workouts(db: db).draft(plan: nil, session: session, gym: gym)
    }

    @Test func offersThePlansAlternateFirstThenSimilarMovesTheGymCanDo() throws {
        let db = try AppDatabase.inMemory()
        let gym = Gym(name: "Garage", items: ["barbell", "bench", "dumbbells", "squat_rack"])
        let w = try draft(db, gym: gym)
        let c = try Workouts(db: db).swapCandidates(for: w.items[0], gym: gym)
        #expect(c.first?.exerciseId == "dumbbell_bench_press" && c.first?.source == .plan)
        #expect(c.dropFirst().allSatisfy { $0.source == .similar })
        let catalog = Catalog.shared, owned = catalog.owned(gym.items)
        #expect(c.allSatisfy { id in catalog.exercise(id.exerciseId).map { catalog.canDo(equipment: $0.equipment, alternatives: $0.equipment_alternatives, owned: owned) } ?? false })
        #expect(!c.contains { $0.exerciseId == "barbell_bench_press" })
    }

    @Test func swappingBeforeAnySetKeepsTheItemAndItsSetIds() throws {
        let db = try AppDatabase.inMemory()
        let gym = Gym(name: "Garage", items: ["barbell", "bench", "dumbbells", "squat_rack"])
        var w = try draft(db, gym: gym)
        let ids = w.items[0].sets.map(\.id)
        try Workouts(db: db).swap(&w, item: 0, to: "dumbbell_bench_press", gym: gym)
        #expect(w.items.count == 1)
        #expect(w.items[0].exerciseId == "dumbbell_bench_press" && w.items[0].substitutedFor == "barbell_bench_press")
        #expect(w.items[0].sets.map(\.id) == ids)
        #expect(w.items[0].calibrate) // no history with dumbbells: start light
        #expect(w.items[0].alternates == ["barbell_bench_press"])
    }

    @Test func swappingMidwayKeepsDoneSetsAndUsesHistoryForTheLoad() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.metric)
        try seed(db, [("2026-12-01", "dumbbell_bench_press", [(30, 8)])])
        let gym = Gym(name: "Garage", items: ["barbell", "bench", "dumbbells", "squat_rack"])
        var w = try draft(db, gym: gym)
        w.items[0].sets[0].done = true
        let rest = w.items[0].sets[1...].map(\.id)
        try Workouts(db: db).swap(&w, item: 0, to: "dumbbell_bench_press", gym: gym)
        #expect(w.items.map(\.exerciseId) == ["barbell_bench_press", "dumbbell_bench_press"])
        #expect(w.items[0].sets.count == 1 && w.items[0].sets[0].done)
        #expect(w.items[1].sets.map(\.id) == Array(rest))
        let load = try #require(w.items[1].sets[0].suggestedLoad)
        #expect(load > 20 && load < 40 && !w.items[1].calibrate)
    }
}

extension SwapTests {
    @Test func swappingInsideASupersetKeepsTheRoundsLinedUp() throws {
        let db = try AppDatabase.inMemory()
        let gym = Gym(name: "Garage", items: ["barbell", "bench", "dumbbells", "squat_rack", "pull_up_bar"])
        let session = try JSONDecoder().decode(SessionPlan.self, from: Data("""
        {"ref":"s1","name":"Upper","estimated_minutes":40,"blocks":[{"type":"superset","exercises":[
          {"exercise_id":"barbell_bench_press","name":"Bench","sets":[{"count":3,"reps":5,"intensity":{"rpe":8}}]},
          {"exercise_id":"dumbbell_curl","name":"Curl","sets":[{"count":3,"reps":10,"intensity":{"rpe":8}}]}]}]}
        """.utf8))
        var w = try Workouts(db: db).draft(plan: nil, session: session, gym: gym)
        let planned = w.mainPlannedCount
        w.items[0].sets[0].done = true
        w.items[1].sets[0].done = true
        try Workouts(db: db).swap(&w, item: 0, to: "dumbbell_bench_press", gym: gym)
        #expect(w.items.map(\.exerciseId) == ["barbell_bench_press", "dumbbell_bench_press", "dumbbell_curl"])
        #expect(w.items[0].groupKind == nil && w.items[0].sets.count == 1 && w.items[0].sets[0].done)
        #expect(w.items[1].groupKind == "superset" && w.items[1].sets.count == 3)
        #expect(w.items[1].sets[0].standIn == true && w.items[1].sets[0].skipped == true)
        #expect(w.displayGroups == [[0], [1, 2]])
        #expect(w.mainPlannedCount == planned)
    }
}

struct BackupTests {
    func tempURL() -> URL { FileManager.default.temporaryDirectory.appending(path: "ow-\(UUID().uuidString).sqlite") }

    @Test func backupRestoresEverythingIncludingTheAccount() throws {
        let src = try AppDatabase.inMemory()
        try seed(src, [("2026-12-01", "lat_pulldown", [(50, 8)]), ("2026-12-03", "lat_pulldown", [(52, 8)])])
        try src.writer.write { try Gym(name: "Garage", items: ["barbell"]).insert($0) }
        try src.setSetting(.account, AccountSettings(token: "TOKEN", server: URL(string: "https://x.example")!))
        try src.setSetting(.units, Units.imperial)
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let written = try DatabaseBackup.write(src, to: url)
        #expect(written.workouts == 2 && written.gyms == 1)
        #expect(try DatabaseBackup.inspect(url) == written)

        let dst = try AppDatabase.inMemory()
        try seed(dst, [("2026-01-01", "push_up", [(0, 10)])]) // replaced, not merged
        let restored = try DatabaseBackup.restore(dst, from: url)
        #expect(restored.workouts == 2)
        #expect(try dst.setting(.account, as: AccountSettings.self)?.token == "TOKEN")
        #expect(try dst.setting(.units, as: Units.self) == .imperial)
    }

    @Test func theWorkoutInProgressStaysOnThePhone() throws {
        let src = try AppDatabase.inMemory()
        try src.setSetting(.activeWorkout, WorkoutDraft(planId: nil, name: "W", gymId: nil, startedAt: .now, intent: nil, items: []))
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try DatabaseBackup.write(src, to: url)
        let dst = try AppDatabase.inMemory()
        try DatabaseBackup.restore(dst, from: url)
        #expect(try dst.setting(.activeWorkout, as: WorkoutDraft.self) == nil)
    }

    @Test func refusesABackupFromANewerAppWithoutTouchingAnything() throws {
        let src = try AppDatabase.inMemory()
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try DatabaseBackup.write(src, to: url)
        let q = try DatabaseQueue(path: url.path)
        try q.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99: from the future')") }
        try q.close()
        let dst = try AppDatabase.inMemory()
        try seed(dst, [("2026-01-01", "lat_pulldown", [(50, 8)])])
        #expect(throws: DatabaseBackup.Failure.newerApp) { try DatabaseBackup.restore(dst, from: url) }
        #expect(try DatabaseBackup.summary(dst).workouts == 1)
    }
}

struct ReplaceImportTests {
    func history(_ modality: String, replace: Bool?, id: String = "fitbod:2025-12-11T01:13:00Z") -> HistoryImport {
        HistoryImport(source: "fitbod", sessions: [.init(external_id: id, started_at: "2025-12-11T01:13:00Z",
                                                          cardio: [.init(modality: modality, indoor: true, duration_s: 3600)])],
                      replace: replace)
    }

    func apply(_ h: HistoryImport, _ db: AppDatabase) throws -> Int {
        try db.writer.write { try h.apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
    }

    @Test func correctionsReplaceImportedSessionsOnly() throws {
        let db = try AppDatabase.inMemory()
        #expect(try apply(history("other", replace: nil), db) == 1)
        // Without replace, a repeat is skipped.
        #expect(try apply(history("climb", replace: nil), db) == 0)
        // With replace, the imported session is swapped, not duplicated.
        #expect(try apply(history("climb", replace: true), db) == 1)
        let rows = try db.writer.read { db in (try WorkoutSession.fetchCount(db), try CardioLog.fetchAll(db).map(\.modality)) }
        #expect(rows.0 == 1 && rows.1 == ["climb"])

        // A session logged in the app is never overwritten, even with a matching id.
        try db.writer.write { db in
            try WorkoutSession(startedAt: .now, localDate: "2026-12-10", source: "app", externalId: "fitbod:mine").insert(db)
        }
        #expect(try apply(history("climb", replace: true, id: "fitbod:mine"), db) == 0)
    }
}
