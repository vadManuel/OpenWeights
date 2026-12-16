import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// The assistant's management changes, as the phone applies them.
struct ManageTests {
    let utc = TimeZone(identifier: "UTC")!

    func seeded() throws -> (AppDatabase, String) {
        let db = try AppDatabase.inMemory()
        let h = HistoryImport(source: "fitbod", sessions: [
            .init(external_id: "fitbod:a", started_at: "2026-12-01T12:00:00Z", name: "Push",
                  exercises: [.init(exercise_id: "barbell_bench_press", sets: [.init(reps: 5, load_kg: 80), .init(reps: 5, load_kg: 80)])],
                  cardio: [.init(modality: "row", duration_s: 300, distance_m: 1000)]),
        ])
        try db.writer.write { try h.apply($0, timeZone: utc, now: .now) }
        let id = try db.writer.read { try String.fetchOne($0, sql: "SELECT id FROM session")! }
        return (db, id)
    }

    func apply(_ kind: InboxItem.Kind, _ db: AppDatabase, now: Date = .now) throws {
        try InboxApplier().apply([.init(id: ULID.make(), kind: kind)], source: "outbox", to: db, now: now)
    }

    @Test func deleteGoesToRecentlyDeletedAndRestoresExactly() throws {
        let (db, id) = try seeded()
        let before = try db.writer.read { try StoredWorkout.load(id, $0) }
        try apply(.workoutDelete(sessionIds: [id]), db)
        #expect(try db.writer.read { try WorkoutSession.fetchCount($0) } == 0)
        #expect(try db.writer.read { try SetLog.fetchCount($0) } == 0)
        let trash = try db.writer.read { try WorkoutTrash.list($0) }
        #expect(trash.count == 1 && trash[0].deletedBy == "assistant" && trash[0].reason == "deleted")
        try apply(.workoutRestore(sessionIds: [id]), db)
        #expect(try db.writer.read { try StoredWorkout.load(id, $0) } == before)
        #expect(try db.writer.read { try WorkoutTrash.list($0) }.isEmpty)
    }

    @Test func editKeepsTheIdAndThePreviousVersionCanComeBack() throws {
        let (db, id) = try seeded()
        let changes = WorkoutChanges(name: "Push day", exercises: [.init(exercise_id: "dumbbell_bench_press", sets: [.init(reps: 8, load_kg: 30)])],
                                     cardio: [.init(modality: "climb", duration_s: 1800)])
        try apply(.workoutUpdate(sessionId: id, changes: changes), db)
        let now = try #require(try db.writer.read { try StoredWorkout.load(id, $0) })
        #expect(now.session.name == "Push day" && now.session.externalId == "fitbod:a")
        #expect(now.exercises.map(\.exerciseId) == ["dumbbell_bench_press"] && now.sets.count == 1)
        #expect(now.cardio.map(\.modality) == ["climb"])
        #expect(try db.writer.read { try WorkoutTrash.list($0) }.first?.reason == "edited")
        // Restoring swaps back; the edited version is now the one in the trash.
        try apply(.workoutRestore(sessionIds: [id]), db)
        let back = try #require(try db.writer.read { try StoredWorkout.load(id, $0) })
        #expect(back.session.name == "Push" && back.exercises.map(\.exerciseId) == ["barbell_bench_press"])
        #expect(try db.writer.read { try WorkoutTrash.list($0) }.first?.payload.session.name == "Push day")
    }

    @Test func trashIsKeptThirtyDays() throws {
        let (db, id) = try seeded()
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        try apply(.workoutDelete(sessionIds: [id]), db, now: then)
        try db.writer.write { try WorkoutTrash.purge($0, now: then.addingTimeInterval(29 * 86_400)) }
        #expect(try db.writer.read { try WorkoutTrash.list($0) }.count == 1)
        try db.writer.write { try WorkoutTrash.purge($0, now: then.addingTimeInterval(31 * 86_400)) }
        #expect(try db.writer.read { try WorkoutTrash.list($0) }.isEmpty)
    }

    @Test func settingsMergeFieldByField() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.metric)
        try db.setSetting(.goals, Goals(primary: "strength"))
        try apply(.settings(.init(units: .init(load: .lb), profile: .init(experience: "advanced"),
                                  goals: .init(focus_muscles: ["glutes"]), schedule: .init(session_minutes: 45))), db)
        let units = try #require(try db.setting(.units, as: Units.self))
        #expect(units.load == .lb && units.distance == .km)
        #expect(try db.setting(.profile, as: Profile.self)?.experience == "advanced")
        let goals = try #require(try db.setting(.goals, as: Goals.self))
        #expect(goals.primary == "strength" && goals.focus_muscles == ["glutes"])
        #expect(try db.setting(.schedule, as: SchedulePrefs.self)?.session_minutes == 45)
    }

    @Test func constraintsNotesBodyAndPrograms() throws {
        let db = try AppDatabase.inMemory()
        try apply(.constraint(.init(constraint: .init(id: "c1", kind: "injury", description: "Sore left shoulder", muscles: ["front_delts"],
                                                      severity: "mild"))), db)
        #expect(try db.writer.read { try ConstraintRecord.fetchOne($0, key: "c1")?.muscles } == ["front_delts"])
        try apply(.constraint(.init(remove_id: "c1")), db)
        #expect(try db.writer.read { try ConstraintRecord.fetchCount($0) } == 0)

        try apply(.note(.init(note: .init(id: "n1", date: "2026-12-10", text: "Felt strong", tags: ["energy"]))), db)
        #expect(try db.writer.read { try Note.fetchOne($0, key: "n1")?.text } == "Felt strong")

        try apply(.bodyMetrics(.init(metrics: [.init(type: "weight_kg", date: "2026-12-10", value: 80)])), db)
        try apply(.bodyMetrics(.init(metrics: [.init(type: "weight_kg", date: "2026-12-10", value: 79.5)])), db)
        #expect(try db.writer.read { try BodyMetric.fetchAll($0).map(\.value) } == [79.5])

        // The assistant deletes a wrong value (delete_body_metrics); a tape value takes its
        // body-fat estimate with it.
        var profile = Profile()
        profile.sex = "male"
        profile.height_cm = 178
        try db.setSetting(.profile, profile)
        try apply(.bodyMetrics(.init(metrics: [.init(type: "neck_cm", date: "2026-12-11", value: 39),
                                               .init(type: "waist_cm", date: "2026-12-11", value: 88)])), db)
        #expect(try db.writer.read { try BodyMetric.filter(Column("type") == "body_fat_pct").fetchCount($0) } == 1)
        try apply(.bodyMetricsDelete(.init(metrics: [.init(type: "weight_kg", date: "2026-12-10"), .init(type: "waist_cm", date: "2026-12-11")])), db)
        #expect(try db.writer.read { try BodyMetric.fetchAll($0).map(\.type) } == ["neck_cm"])

        // update_body_metrics: a weight moved to the right day with the right number.
        try apply(.bodyMetrics(.init(metrics: [.init(type: "weight_kg", date: "2026-12-08", value: 84.1)])), db)
        try apply(.bodyMetricsUpdate(.init(changes: [.init(type: "weight_kg", date: "2026-12-08", new_date: "2026-12-09", value: 82.2)])), db)
        #expect(try db.writer.read { try BodyMetric.filter(Column("type") == "weight_kg").fetchAll($0).map { [$0.date, String($0.value)] } } == [["2026-12-09", "82.2"]])

        try db.writer.write { try PlanRecord(id: "p1", kind: "program", source: "outbox", receivedAt: .now, status: "inbox", payload: .object([:])).insert($0) }
        try apply(.programResponse(programId: "p1", accept: true), db)
        #expect(try db.writer.read { try PlanRecord.fetchOne($0, key: "p1")?.status } == "active")
    }

    @Test func historyDocHasEverythingAndHonoursNoteSharing() throws {
        let (db, id) = try seeded()
        try db.writer.write { try $0.execute(sql: "UPDATE session SET notes = 'private' WHERE id = ?", arguments: [id]) }
        var doc = try HistoryDoc.build(db, timeZone: utc)
        #expect(doc.workouts.count == 1 && doc.workouts[0].session_id == id && doc.workouts[0].notes == "private")
        #expect(doc.workouts[0].exercises[0].sets.count == 2 && doc.workouts[0].cardio[0].distance_m == 1000)
        try db.setSetting(.sharing, Sharing(body: true, notes: false))
        doc = try HistoryDoc.build(db, timeZone: utc)
        #expect(doc.workouts[0].notes == nil)
        // Body values go along when body data is shared, so the assistant can fix them.
        try db.saveWeight(kg: 80, on: "2026-12-09")
        #expect(try HistoryDoc.build(db, timeZone: utc).body_metrics?.map(\.type) == ["weight_kg"])
        try db.setSetting(.sharing, Sharing(body: false, notes: false))
        #expect(try HistoryDoc.build(db, timeZone: utc).body_metrics == nil)
        try db.setSetting(.sharing, Sharing(body: true, notes: false))
        try apply(.workoutDelete(sessionIds: [id]), db)
        doc = try HistoryDoc.build(db, timeZone: utc)
        #expect(doc.workouts.isEmpty && doc.recently_deleted.first?.workout.session_id == id)
    }
}

/// You › Body's history screens: days you can add, change (a new date too) and delete, with Undo.
struct BodyLogTests {
    @Test func changeMoveDeleteAndUndo() throws {
        let db = try AppDatabase.inMemory()
        var profile = Profile()
        profile.sex = "male"; profile.birth_year = 1994; profile.height_cm = 178
        try db.setSetting(.profile, profile)
        try db.saveBodyDay(.weight, values: ["weight_kg": 84.1], on: "2026-12-12")
        try db.saveBodyDay(.weight, values: ["weight_kg": 82.0], on: "2026-12-10")
        var days = try db.bodyDays(.weight)
        #expect(days.map(\.date) == ["2026-12-12", "2026-12-10"])

        // A typo: change the number; then move it onto Dec 10, which replaces that day's.
        try db.saveBodyDay(.weight, values: ["weight_kg": 82.1], on: "2026-12-12", replacing: days[0])
        days = try db.bodyDays(.weight)
        #expect(try db.hasBodyDay(.weight, on: "2026-12-10", except: days[0]) == ["weight_kg": 82.0])
        try db.saveBodyDay(.weight, values: ["weight_kg": 82.1], on: "2026-12-10", replacing: days[0])
        #expect(try db.bodyDays(.weight).map { [$0.date, String($0.values["weight_kg"]!)] } == [["2026-12-10", "82.1"]])

        // Calipers: the day's body fat comes and goes with its sites.
        try db.saveBodyDay(.calipers, values: ["chest_mm": 12, "abdomen_mm": 20, "thigh_mm": 15], on: "2026-12-12")
        let cal = try #require(try db.bodyDays(.calipers).first)
        #expect(cal.bodyFat.map { Int($0.rounded()) } == 14)
        let removed = try db.deleteBodyDay(.calipers, cal)
        #expect(try db.bodyDays(.calipers).isEmpty)
        #expect(try db.writer.read { try BodyMetric.filter(Column("type") == "body_fat_pct").fetchCount($0) } == 0)
        try db.restoreBody(removed)
        #expect(try db.bodyDays(.calipers).first?.bodyFat.map { Int($0.rounded()) } == 14)
    }
}
