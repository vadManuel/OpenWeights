import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Machine resistance and climbing routes: planned, logged, exported, and graded per gym.
struct ClimbingTests {
    @Test func gradeListsRunEasiestToHardest() {
        #expect(ClimbingGrades.list("v").first == "VB" && ClimbingGrades.list("v").last == "V17")
        #expect(ClimbingGrades.list("yds").prefix(6) == ["5.5", "5.6", "5.7", "5.8", "5.9", "5.10a"])
        #expect(ClimbingGrades.list("yds").last == "5.15d")
        #expect(ClimbingGrades.list("ydspm").contains("5.10−") && ClimbingGrades.list("ydspm").contains("5.10+"))
        #expect(ClimbingGrades.list("font").contains("6B+") && ClimbingGrades.list("font").last == "9A")
        #expect(ClimbingGrades.list("french").first == "4a" && ClimbingGrades.list("french").last == "9c")
        #expect(ClimbingGrades.list("vrange").contains("V2–V4"))
    }

    @Test func aGymsColorsAreItsGradesAndRankThem() {
        let g = ClimbingGrades(boulder: "colors", rope: "ydspm", boulderColors: ["Yellow", "Green", "Blue"])
        #expect(g.grades(.boulder) == ["Yellow", "Green", "Blue"])
        let blue = g.climb(.boulder, grade: "Blue")
        #expect(blue.rank == 3 && blue.scale == "colors" && blue.kind == .boulder)
        #expect(g.climb(.rope, grade: "5.10+").scale == "ydspm")
        let list = [g.climb(.rope, grade: "5.9"), g.climb(.boulder, grade: "Green"), blue].hardestFirst
        #expect(list.map(\.grade) == ["Blue", "Green", "5.9"])
    }

    @Test func sendsNeverExceedTries() {
        let c = Climb(kind: .boulder, grade: "V4", scale: "v", rank: 6, tries: 2, sent: 5)
        #expect(c.tries == 2 && c.sent == 2)
    }

    @Test func wallsSayWhichKinds() {
        var gym = Gym(name: "Home", items: ["barbell", "bouldering_wall"])
        #expect(gym.climbKinds == [.boulder])
        gym.items = ["barbell"]
        #expect(gym.climbKinds == [.boulder, .rope]) // no wall ticked: both, standard scales
        gym.items = ["climbing_wall"]
        #expect(gym.hasBoulderingWall && gym.hasRopeWall)
        #expect(Catalog.shared.owned(["climbing_wall"]).isSuperset(of: ["bouldering_wall", "rope_wall"]))
    }

    @Test func resistanceIsNamedByTheMachine() {
        #expect(WorkoutDraft.CardioItem.resistanceName("elliptical", indoor: nil) == "Level")
        #expect(WorkoutDraft.CardioItem.resistanceName("row", indoor: nil) == "Damper")
        #expect(WorkoutDraft.CardioItem.resistanceName("bike", indoor: false) == nil)
        #expect(WorkoutDraft.CardioItem.resistanceName("bike", indoor: true) == "Level")
        #expect(WorkoutDraft.CardioItem.resistanceName("run", indoor: true) == nil)
        var run = WorkoutDraft.CardioItem(modality: "run", indoor: true)
        run.resistance = 5
        #expect(run.loggedResistance == nil)
        var row = WorkoutDraft.CardioItem(modality: "row")
        row.resistance = 12
        #expect(row.loggedResistance == 10) // the server takes a damper of 1–10
    }

    @Test func plannedResistanceFillsTheDraftAndRoutesAreSaved() throws {
        let db = try AppDatabase.inMemory()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let plan = SessionPlan(ref: "A", name: "Engine", estimated_minutes: 60, blocks: [
            Block(type: "cardio", modality: "elliptical", resistance: 8, segments: [Segment(kind: "steady", duration_s: 1200)]),
            Block(type: "cardio", modality: "climb", segments: [Segment(kind: "steady", duration_s: 3600)]),
        ])
        var draft = try w.draft(plan: nil, session: plan, gym: nil)
        #expect(draft.cardio[0].resistance == 8)
        draft.cardio[0].done = true
        draft.cardio[1].climbs = [ClimbingGrades.standard.climb(.boulder, grade: "V4"), ClimbingGrades.standard.climb(.rope, grade: "5.10c")]
        draft.cardio[1].climbs?[0].tries = 5
        draft.cardio[1].climbs?[0].sent = 2
        draft.cardio[1].done = true
        let id = try w.finish(draft, sessionRpe: nil)
        let logs = try db.writer.read { try CardioLog.filter(Column("session_id") == id).order(Column("position")).fetchAll($0) }
        #expect(logs[0].resistance == 8 && logs[0].climbs == nil)
        #expect(logs[1].climbs?.map(\.grade) == ["V4", "5.10c"] && logs[1].climbs?[0].sent == 2 && logs[1].resistance == nil)

        // It reaches the assistant: the snapshot and the full history.
        let snap = try SnapshotBuilder(appVersion: "test").build(db, now: .now, timeZone: TimeZone(identifier: "UTC")!)
        #expect(snap.recent_sessions?.first?.cardio?.first?.resistance == 8)
        let doc = try HistoryDoc.build(db, now: .now, timeZone: TimeZone(identifier: "UTC")!)
        #expect(doc.workouts.first?.cardio.last?.climbs?.first?.grade == "V4")
        let exported = try db.writer.read { try DataExport.history($0) }
        #expect(exported.sessions.first?.cardio?.last?.climbs?.count == 2)
    }

    @Test func theOldClimbingWallBecomesBothWalls() throws {
        let queue = try DatabaseQueue()
        var migrator = AppDatabase.migrator
        try migrator.migrate(queue, upTo: "v10: health workouts brought in twice")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO gym (id, name, items, updated_by, updated_at) VALUES ('g1', 'Home', '["barbell","climbing_wall","rower"]', 'user', '2026-12-01 00:00:00.000')
                """)
        }
        migrator = AppDatabase.migrator
        try migrator.migrate(queue)
        let items: String? = try queue.read { try String.fetchOne($0, sql: "SELECT items FROM gym WHERE id = 'g1'") }
        #expect(items == #"["barbell","bouldering_wall","rope_wall","rower"]"#)
    }
}
