import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

private let utc = TimeZone(identifier: "UTC")!

/// Seeds sessions through the import path: (day, exercise, [(kg, reps)]).
private func seed(_ db: AppDatabase, _ sessions: [(String, String, [(Double, Int)])]) throws {
    let s = sessions.enumerated().map { k, x in
        HistoryImport.Session(external_id: "t:\(k):\(x.0):\(x.1)", started_at: "\(x.0)T12:00:00Z",
                              exercises: [.init(exercise_id: x.1, sets: x.2.map { .init(reps: $0.1, load_kg: $0.0, rpe: 9) })])
    }
    try db.writer.write { try HistoryImport(source: "test", sessions: s).apply($0, timeZone: utc, now: .now) }
}

private func sessionId(_ db: AppDatabase, day: String) throws -> String {
    try #require(try db.writer.read { try String.fetchOne($0, sql: "SELECT id FROM session WHERE local_date = ?", arguments: [day]) })
}

struct LeftOutTests {
    /// A typo (180 kg for 100) pushes the trend, bests and loads up until it's left out.
    @Test func aLeftOutWorkoutStopsCountingButStaysInHistory() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, [("2026-11-30", "barbell_back_squat", [(100, 5)]), ("2026-12-03", "barbell_back_squat", [(180, 5)]),
                      ("2026-12-07", "barbell_back_squat", [(102.5, 5)])])
        let stats = ProgressStats(db: db, timeZone: utc)
        let typo = try #require(TrainingMath.e1rm(load: 180, reps: 5, rpe: 9))
        #expect(abs((try Workouts(db: db).currentE1rmKg("barbell_back_squat") ?? 0) - typo) < 0.01)

        try db.setLeftOut(true, sessionId: try sessionId(db, day: "2026-12-03"), exerciseId: "barbell_back_squat")

        let lift = try #require(try stats.lifts(.all, today: "2026-12-10").first)
        #expect(lift.points.map(\.day) == ["2026-11-30", "2026-12-07"])
        #expect(lift.leftOut.map(\.day) == ["2026-12-03"])
        #expect(lift.trend.allSatisfy { $0 < typo })
        let current = try #require(try Workouts(db: db).currentE1rmKg("barbell_back_squat"))
        #expect(abs(current - (TrainingMath.e1rm(load: 102.5, reps: 5, rpe: 9) ?? 0)) < 0.01)
        #expect((try Workouts(db: db).bestE1rmKg("barbell_back_squat") ?? 0) < typo)
        let detail = try #require(try stats.detail("barbell_back_squat", range: .all, today: "2026-12-10"))
        #expect(detail.heaviest?.loadKg == 102.5)
        #expect(detail.recent.map(\.leftOut) == [false, true, false])
        // The work happened: muscle sets still count it.
        #expect(try stats.muscleSets(today: "2026-12-10").first { $0.name == "Legs" }?.thisWeek ?? 0 > 0)
        // The assistant's snapshot doesn't see the typo as strength either.
        let input = try db.writer.read { try SnapshotBuilder.fetchInput($0) }
        #expect(input.leftOut.count == 1)

        try db.setLeftOut(false, sessionId: try sessionId(db, day: "2026-12-03"), exerciseId: "barbell_back_squat")
        #expect(try stats.lifts(.all, today: "2026-12-10").first?.points.count == 3)
    }
}

struct MuscleDetailTests {
    @Test func aGroupSplitsIntoItsMusclesAndTheLiftsThatCounted() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, [("2026-12-08", "barbell_back_squat", [(100, 5), (100, 5), (100, 5), (100, 5)]),
                      ("2026-12-09", "lying_leg_curl", [(30, 12), (30, 12)])])
        let d = try #require(try ProgressStats(db: db, timeZone: utc).groupDetail("Legs", today: "2026-12-10"))
        #expect(d.group.thisWeek == 6)
        let by = Dictionary(uniqueKeysWithValues: d.muscles.map { ($0.id, $0.thisWeek) })
        #expect(by["quads"] == 4)
        #expect(by["hamstrings"] == 4)  // 2 main (curl) + 4 × ½ (squat helps)
        #expect(by["glutes"] == 2)
        #expect(by["abductors"] == 0)
        #expect(d.muscles.first?.thisWeek == 4)
        #expect(d.counted.map(\.exerciseId) == ["barbell_back_squat", "lying_leg_curl"])
        #expect(d.counted.first?.main == ["Quads"])
        #expect(try ProgressStats(db: db, timeZone: utc).groupDetail("Wings", today: "2026-12-10") == nil)
    }
}

struct GymUndoTests {
    func apply(_ db: AppDatabase, _ change: GymChange, gymId: String, created: Bool = false) throws {
        try InboxApplier().apply([.init(id: ULID.make(), kind: .gym(gymId: gymId, created: created, change: change))], source: "test", to: db)
    }

    @Test func undoPutsTheGymBackAndRedoAppliesItAgain() throws {
        let db = try AppDatabase.inMemory()
        let garage = Gym(id: "g1", name: "Garage", items: ["barbell", "dip_station"])
        let other = Gym(id: "g2", name: "Club", items: ["barbell"])
        try db.writer.write { db in
            try garage.save(db); try other.save(db)
            try AppDatabase.setSetting(db, .gymSettings, GymSettings(default_gym_id: "g2", by_day: ["mon": "g2"]))
        }
        var change = GymChange()
        change.add_items = ["pull_up_bar"]; change.remove_items = ["dip_station"]
        change.make_default = true; change.set_days = ["mon", "wed"]
        try apply(db, change, gymId: "g1")

        let record = try #require(try db.undoableGymChange(gymId: "g1"))
        let summary = record.summary(units: .imperial)
        #expect(summary.contains("Added pull-up bar"))
        #expect(summary.contains("Removed dip station"))
        #expect(summary.contains("default"))
        #expect(try db.gymChanges(since: .distantPast).count == 1)

        try db.setGymChangeUndone(true, id: record.id)
        let back = try #require(try db.writer.read { try Gym.fetchOne($0, key: "g1") })
        #expect(back.items == ["barbell", "dip_station"])
        let s = try #require(try db.setting(.gymSettings, as: GymSettings.self))
        #expect(s.default_gym_id == "g2")
        #expect(s.by_day == ["mon": "g2"])
        #expect(try db.gymChanges(since: .distantPast).isEmpty)
        #expect(try db.undoableGymChange(gymId: "g1")?.undoneAt != nil) // offered as Redo

        try db.setGymChangeUndone(false, id: record.id)
        #expect(try db.writer.read { try Gym.fetchOne($0, key: "g1") }?.items.contains("pull_up_bar") == true)
        #expect(try db.setting(.gymSettings, as: GymSettings.self)?.by_day == ["mon": "g1", "wed": "g1"])
    }

    @Test func aGymTheUserEditedAfterwardsIsNoLongerUndoable() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            try Gym(id: "g1", name: "Garage", items: ["barbell"]).save(db)
            try AppDatabase.setSetting(db, .gymSettings, GymSettings(default_gym_id: "g1"))
        }
        var change = GymChange(); change.add_items = ["bench"]
        try apply(db, change, gymId: "g1")
        #expect(try db.undoableGymChange(gymId: "g1") != nil)
        try db.writer.write { db in
            var g = try #require(try Gym.fetchOne(db, key: "g1"))
            g.items.append("bands"); g.updatedBy = "user"
            try g.save(db)
        }
        #expect(try db.undoableGymChange(gymId: "g1") == nil)
    }

    @Test func undoingAGymTheAssistantMadeArchivesIt() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            try Gym(id: "g1", name: "Garage", items: ["barbell"]).save(db)
            try AppDatabase.setSetting(db, .gymSettings, GymSettings(default_gym_id: "g1"))
        }
        var change = GymChange(); change.name = "Hotel"; change.items = ["dumbbells"]; change.set_days = ["fri"]
        try apply(db, change, gymId: "g9", created: true)
        let record = try #require(try db.gymChanges(since: .distantPast).first)
        #expect(record.summary(units: .metric) == "Added this gym.")
        try db.setGymChangeUndone(true, id: record.id)
        #expect(try db.writer.read { try Gym.fetchOne($0, key: "g9") }?.archivedAt != nil)
        #expect(try db.setting(.gymSettings, as: GymSettings.self)?.by_day["fri"] == nil)
    }
}
