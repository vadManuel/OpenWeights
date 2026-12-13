import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Apple Health: what comes in, what goes out, and keeping both in step.
struct HealthSyncTests {
    let utc = TimeZone(identifier: "UTC")!
    let iso = ISO8601DateFormatter()

    func d(_ s: String) -> Date { iso.date(from: s)! }

    func importFitbod(_ db: AppDatabase, _ starts: [String]) throws {
        let h = HistoryImport(source: "fitbod", sessions: starts.enumerated().map { i, s in
            .init(external_id: "fitbod:\(i)", started_at: s, name: "Lift \(i)",
                  exercises: [.init(exercise_id: "barbell_bench_press", sets: [.init(reps: 5, load_kg: 80)])])
        })
        try db.writer.write { try h.apply($0, timeZone: utc, now: .now) }
    }

    func workout(_ id: String, _ start: String, minutes: Double, _ modality: String?, source: String = "Apple Watch") -> HealthWorkout {
        HealthWorkout(id: id, start: d(start), end: d(start).addingTimeInterval(minutes * 60), modality: modality,
                      name: modality ?? "Strength training", sourceName: source, distanceM: modality == "run" ? 5000 : nil)
    }

    func read(_ db: AppDatabase, _ w: [HealthWorkout], window: DateInterval? = nil, settings: HealthSettings = .init()) throws -> HealthSync.ReadResult {
        try db.writer.write { try HealthSync.apply(w, window: window, settings: settings, $0, timeZone: utc) }
    }

    func sessions(_ db: AppDatabase) throws -> [WorkoutSession] {
        try db.writer.read { try WorkoutSession.order(Column("started_at")).fetchAll($0) }
    }

    @Test func fitbodWorkoutsInHealthTimeTheImportsAndAddNothing() throws {
        let db = try AppDatabase.inMemory()
        try importFitbod(db, ["2026-12-01T18:00:00Z", "2026-12-03T18:02:00Z"])
        let r = try read(db, [workout("A", "2026-12-01T18:01:00Z", minutes: 55, nil, source: "Fitbod"),
                              workout("B", "2026-12-03T17:10:00Z", minutes: 52, nil, source: "Fitbod"), // CSV time = the end
                              workout("C", "2026-12-05T18:00:00Z", minutes: 50, nil, source: "Fitbod")]) // not imported
        #expect(r.timed == 2 && r.added == 0)
        let s = try sessions(db)
        #expect(s.count == 2)
        #expect(s[0].startedAt == d("2026-12-01T18:01:00Z") && s[0].activeSeconds == 55 * 60 && s[0].healthId == "A")
        #expect(s[1].startedAt == d("2026-12-03T17:10:00Z") && s[1].healthSource == "Fitbod")
        // Read again: nothing changes.
        let again = try read(db, [workout("A", "2026-12-01T18:01:00Z", minutes: 55, nil, source: "Fitbod")])
        #expect(try again.timed == 0 && again.added == 0 && sessions(db).count == 2)
    }

    @Test func cardioComesInByKindAndWalksStayOutUnlessTurnedOn() throws {
        let db = try AppDatabase.inMemory()
        let w = [workout("R", "2026-12-05T07:12:00Z", minutes: 32, "run"), workout("W", "2026-12-06T12:00:00Z", minutes: 40, "walk")]
        let r = try read(db, w)
        #expect(r.added == 1 && r.available == ["run": 1, "walk": 1])
        let run = try #require(try sessions(db).first)
        #expect(run.source == "healthkit" && run.name == "run" && run.externalId == "healthkit:R")
        let cardio = try db.writer.read { try CardioLog.fetchAll($0) }
        #expect(cardio.count == 1 && cardio[0].modality == "run" && cardio[0].durationS == 32 * 60 && cardio[0].distanceM == 5000)

        var settings = HealthSettings()
        try db.writer.write { try HealthSync.setKind("walk", on: true, settings: &settings, $0) }
        #expect(try read(db, w, settings: settings).added == 1)
        #expect(try sessions(db).count == 2)
        try db.writer.write { try HealthSync.setKind("run", on: false, settings: &settings, $0) }
        #expect(try sessions(db).map(\.healthId) == ["W"])
    }

    @Test func aWatchWorkoutDuringAWorkoutLoggedHereIsSkipped() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            try WorkoutSession(startedAt: d("2026-12-10T17:00:00Z"), endedAt: d("2026-12-10T18:00:00Z"), localDate: "2026-12-10").insert(db)
        }
        let r = try read(db, [workout("X", "2026-12-10T17:05:00Z", minutes: 50, "other"), workout("Y", "2026-12-10T17:02:00Z", minutes: 58, nil)])
        #expect(try r.added == 0 && r.timed == 0 && sessions(db).count == 1)
    }

    @Test func deletedInHealthLeavesHistoryButAnEmptyReadChangesNothing() throws {
        let db = try AppDatabase.inMemory()
        _ = try read(db, [workout("R1", "2026-12-05T07:00:00Z", minutes: 30, "run"), workout("R2", "2026-12-07T07:00:00Z", minutes: 30, "run")])
        #expect(try read(db, []).removed == 0)
        #expect(try sessions(db).count == 2)
        let r = try read(db, [workout("R2", "2026-12-07T07:00:00Z", minutes: 30, "run")])
        #expect(try r.removed == 1 && sessions(db).map(\.healthId) == ["R2"])
        // A read of a few days only removes what it covered.
        _ = try read(db, [workout("R1", "2026-12-05T07:00:00Z", minutes: 30, "run"), workout("R2", "2026-12-07T07:00:00Z", minutes: 30, "run")])
        let window = DateInterval(start: d("2026-12-07T00:00:00Z"), end: d("2026-12-08T00:00:00Z"))
        #expect(try read(db, [workout("Z", "2026-12-07T09:00:00Z", minutes: 30, "run")], window: window).removed == 1)
        #expect(try Set(sessions(db).map(\.healthId)) == ["R1", "Z"])
    }

    @Test func readingInBatchesOnlyTouchesEachBatchsDays() throws {
        let db = try AppDatabase.inMemory()
        let w1 = workout("A", "2026-12-02T07:00:00Z", minutes: 30, "run"), w2 = workout("B", "2026-12-07T07:00:00Z", minutes: 30, "run")
        // Newest first, as the app reads: Dec 6–8, then Dec 1–6.
        var total = HealthSync.ReadResult()
        total.add(try read(db, [w2], window: DateInterval(start: d("2026-12-06T00:00:00Z"), end: d("2026-12-08T00:00:00Z"))))
        total.add(try read(db, [w1], window: DateInterval(start: d("2026-12-01T00:00:00Z"), end: d("2026-12-06T00:00:00Z"))))
        #expect(total.added == 2 && total.removed == 0 && total.available == ["run": 2])
        // A workout starting exactly at a batch's end belongs to the next batch only.
        let edge = workout("C", "2026-12-06T00:00:00Z", minutes: 30, "run")
        #expect(try read(db, [w1], window: DateInterval(start: d("2026-12-01T00:00:00Z"), end: d("2026-12-06T00:00:00Z"))).removed == 0)
        #expect(try read(db, [edge, w2], window: DateInterval(start: d("2026-12-06T00:00:00Z"), end: d("2026-12-08T00:00:00Z"))).added == 1)
        #expect(try sessions(db).count == 3)
    }

    @Test func yearsOfHistoryApplyQuickly() throws {
        let db = try AppDatabase.inMemory()
        let base = d("2020-01-01T07:00:00Z")
        try importFitbod(db, (0..<1500).map { iso.string(from: base.addingTimeInterval(Double($0) * 86_400 + 600)) })
        let watch = (0..<3000).map { i in
            HealthWorkout(id: "W\(i)", start: base.addingTimeInterval(Double(i) * 43_200), end: base.addingTimeInterval(Double(i) * 43_200 + 1800),
                          modality: i % 2 == 0 ? nil : "run", name: "x", sourceName: "Apple Watch")
        }
        let started = Date.now
        let r = try read(db, watch)
        #expect(r.timed == 1500 && r.added == 1500)
        #expect(Date.now.timeIntervalSince(started) < 5)
    }

    @Test func aHealthWorkoutDeletedHereDoesNotComeBack() throws {
        let db = try AppDatabase.inMemory()
        let w = [workout("R", "2026-12-05T07:12:00Z", minutes: 32, "run")]
        _ = try read(db, w)
        let id = try #require(try sessions(db).first?.id)
        try db.writer.write { try WorkoutTrash.delete(id, by: "user", $0, now: .now) }
        #expect(try db.writer.write { try HealthSync.reconcile($0, now: .now) }.isEmpty) // not ours to remove from Health
        try db.writer.write { try TrashEntry.deleteAll($0) } // purged after 30 days
        #expect(try read(db, w).added == 0)
        #expect(try sessions(db).isEmpty)
    }

    @Test func workoutsLoggedHereAreSavedOnceAndFollowDeletesEditsAndRestores() throws {
        let db = try AppDatabase.inMemory()
        let id = try db.writer.write { db -> String in
            let s = WorkoutSession(startedAt: d("2026-12-10T17:00:00Z"), endedAt: d("2026-12-10T18:00:00Z"), localDate: "2026-12-10", name: "Upper A")
            try s.insert(db)
            try SessionExercise(sessionId: s.id, position: 0, exerciseId: "barbell_bench_press").insert(db)
            // Imported and Health workouts never go to Health.
            try WorkoutSession(startedAt: d("2026-12-01T17:00:00Z"), endedAt: d("2026-12-01T18:00:00Z"), localDate: "2026-12-01", source: "import").insert(db)
            return s.id
        }
        var save = try db.writer.read { try HealthSync.toSave($0) }
        #expect(save.map(\.sessionId) == [id] && save[0].modality == nil && save[0].name == "Upper A")
        try db.writer.write { try HealthSync.markSaved(id, healthId: "H1", $0) }
        #expect(try db.writer.read { try HealthSync.toSave($0) }.isEmpty)
        // Our own copy, read back from Health, is already linked.
        #expect(try read(db, [workout("H1", "2026-12-10T17:00:00Z", minutes: 60, nil, source: "OpenWeights")]).added == 0)

        // Edited by the assistant: the copy is replaced.
        try db.writer.write { db in
            try InboxApplier().applyWorkoutUpdate(id, WorkoutChanges(name: "Upper B"), db, now: .now)
        }
        #expect(try db.writer.write { try HealthSync.reconcile($0, now: .now) } == ["H1"])
        save = try db.writer.read { try HealthSync.toSave($0) }
        #expect(save.map(\.name) == ["Upper B"])
        try db.writer.write { try HealthSync.markSaved(id, healthId: "H2", $0) }
        #expect(try db.writer.write { try HealthSync.reconcile($0, now: .now) }.isEmpty)

        // Deleted: the copy goes. Restored: saved again.
        try db.writer.write { try WorkoutTrash.delete(id, by: "user", $0, now: .now) }
        #expect(try db.writer.write { try HealthSync.reconcile($0, now: .now) } == ["H2"])
        try db.writer.write { try WorkoutTrash.restore(id, by: "user", $0, now: .now) }
        #expect(try db.writer.write { try HealthSync.reconcile($0, now: .now) }.isEmpty)
        #expect(try db.writer.read { try HealthSync.toSave($0) }.map(\.sessionId) == [id])
    }

    @Test func bodyValuesFromHealthGiveWayToTypedOnes() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            try db.execute(sql: "INSERT INTO body_metric (id, type, date, value, source) VALUES ('u', 'weight_kg', '2026-12-09', 82, 'user')")
            try HealthSync.apply([HealthSample(type: "weight_kg", date: "2026-12-09", value: 83),
                                  HealthSample(type: "weight_kg", date: "2026-12-10", value: 82.5),
                                  HealthSample(type: "resting_hr", date: "2026-12-10", value: 54)], db)
            try HealthSync.apply([HealthSample(type: "weight_kg", date: "2026-12-10", value: 82.4)], db)
        }
        let rows = try db.writer.read { try BodyMetric.order(Column("date"), Column("type")).fetchAll($0) }
        #expect(rows.map { "\($0.date) \($0.type) \($0.value) \($0.source)" } == [
            "2026-12-09 weight_kg 82.0 user", "2026-12-10 resting_hr 54.0 healthkit", "2026-12-10 weight_kg 82.4 healthkit"])
    }

    @Test func backupsLeaveHealthDataOut() throws {
        let db = try AppDatabase.inMemory()
        try importFitbod(db, ["2026-12-01T18:00:00Z"])
        _ = try read(db, [workout("A", "2026-12-01T18:01:00Z", minutes: 55, nil, source: "Fitbod"), workout("R", "2026-12-05T07:12:00Z", minutes: 32, "run")])
        try db.writer.write { db in
            try HealthSync.apply([HealthSample(type: "weight_kg", date: "2026-12-10", value: 82.5)], db)
            try AppDatabase.setSetting(db, .healthRead, HealthReadState(workoutsReadAt: .now))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "health-backup-\(ULID.make()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let summary = try DatabaseBackup.write(db, to: url)
        #expect(summary.workouts == 1)
        let copy = try DatabaseQueue(path: url.path)
        let (seconds, metrics, readState): (Double?, Int, HealthReadState?) = try copy.read { db in
            (try WorkoutSession.fetchOne(db)?.activeSeconds, try BodyMetric.fetchCount(db),
             try AppDatabase.setting(db, .healthRead, as: HealthReadState.self))
        }
        #expect(seconds == 3300) // the import keeps its times
        #expect(metrics == 0 && readState == nil)
    }
}
