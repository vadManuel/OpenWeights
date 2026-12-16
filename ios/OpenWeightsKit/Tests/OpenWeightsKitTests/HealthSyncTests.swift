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
    // MARK: Calories a wearable measured

    func withKcal(_ w: HealthWorkout, _ kcal: Double, hr: Double? = 130) -> HealthWorkout {
        var w = w; w.activeKcal = kcal; w.avgHr = hr; return w
    }

    @Test func aWatchWorkoutGivesItsCaloriesToTheWorkoutLoggedHere() throws {
        let db = try AppDatabase.inMemory()
        let s = WorkoutSession(startedAt: d("2026-12-15T18:00:00Z"), endedAt: d("2026-12-15T19:04:00Z"), localDate: "2026-12-15")
        try db.writer.write {
            try s.insert($0)
            try SessionExercise(sessionId: s.id, position: 0, exerciseId: "incline_dumbbell_press").insert($0)
        }
        // The Watch ran from 18:02 to 19:05: the same session, not a new one.
        let r = try read(db, [withKcal(workout("W", "2026-12-15T18:02:00Z", minutes: 63, nil), 312)])
        #expect(r.added == 0)
        let after = try #require(try sessions(db).first)
        #expect(after.measuredKcal == 312 && after.measuredKcalSource == "Apple Watch" && after.healthId == nil)
        let e = try #require(try db.writer.read { try Calories.estimate(sessionId: s.id, $0) })
        #expect(e.isMeasured && e.total == 312 && e.shown == 312 && !e.estimated) // no body details: still counts
    }

    @Test func caloriesWithoutHeartRateArentMeasured() throws {
        let db = try AppDatabase.inMemory()
        _ = try read(db, [withKcal(workout("R", "2026-12-05T07:12:00Z", minutes: 32, "run"), 350, hr: nil)])
        #expect(try sessions(db).first?.measuredKcal == nil)
        // Read again with heart rate (the old read had no calories): they come in.
        _ = try read(db, [withKcal(workout("R", "2026-12-05T07:12:00Z", minutes: 32, "run"), 350)])
        #expect(try sessions(db).first?.measuredKcal == 350)
    }

    @Test func importsTimedByHealthTakeItsCalories() throws {
        let db = try AppDatabase.inMemory()
        try importFitbod(db, ["2026-12-01T18:00:00Z"])
        _ = try read(db, [withKcal(workout("A", "2026-12-01T18:01:00Z", minutes: 55, nil, source: "Fitbod"), 280)])
        let s = try #require(try sessions(db).first)
        #expect(s.measuredKcal == 280 && s.measuredKcalSource == "Fitbod")
    }

    @Test func estimatesRoundToTenMeasuredStayExact() {
        let e = Calories.Estimate(strengthKcal: 180, cardio: [("elliptical", 48)])
        #expect(e.shown == 230 && !e.isMeasured)
        var m = e; m.measured = 312
        #expect(m.shown == 312 && m.total == 312 && m.estimatedTotal == 228)
    }
}

/// The same ride saved to Health by two apps comes in once.
struct HealthDuplicateTests {
    let utc = TimeZone(identifier: "UTC")!
    let iso = ISO8601DateFormatter()
    func d(_ s: String) -> Date { iso.date(from: s)! }
    func ride(_ id: String, _ start: String, minutes: Double, _ source: String, distance: Double? = nil, modality: String = "bike") -> HealthWorkout {
        HealthWorkout(id: id, start: d(start), end: d(start).addingTimeInterval(minutes * 60), modality: modality, name: "Ride",
                      sourceName: source, distanceM: distance)
    }
    func count(_ db: AppDatabase) throws -> Int { try db.writer.read { try WorkoutSession.fetchCount($0) } }

    @Test func aRideFromTwoAppsComesInOnce() throws {
        let db = try AppDatabase.inMemory()
        let r = try db.writer.write { try HealthSync.apply([ride("A", "2023-10-14T13:00:00Z", minutes: 264, "Wahoo", distance: 110_000),
                                                            ride("B", "2023-10-14T13:01:00Z", minutes: 263, "Strava", distance: 110_000)],
                                                           window: nil, settings: .init(), $0, timeZone: utc) }
        #expect(r.added == 1)
        #expect(try count(db) == 1)
    }

    @Test func backToBackRunsAreNotTheSameWorkout() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { _ = try HealthSync.apply([ride("A", "2015-01-02T10:00:00Z", minutes: 10, "Watch", modality: "run"),
                                                        ride("B", "2015-01-02T10:11:00Z", minutes: 10, "Watch", modality: "run"),
                                                        ride("C", "2015-01-02T10:05:00Z", minutes: 10, "Watch", modality: "walk")],
                                                       window: nil, settings: .init(kinds: ["walk": true]), $0, timeZone: utc) }
        #expect(try count(db) == 3)
    }

    @Test func duplicatesAlreadyInHistoryAreRemovedKeepingTheRicherOne() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { db in
            for (id, src, dist) in [("A", "Strava", nil), ("B", "Wahoo", 110_000.0 as Double?)] {
                try HealthSync.add(ride(id, "2023-10-14T13:00:00Z", minutes: 264, src, distance: dist), modality: "bike", db,
                                   cal: LocalCalendar(timeZone: utc))
            }
            #expect(try HealthSync.removeDuplicates(db) == 1)
        }
        let left = try db.writer.read { try WorkoutSession.fetchAll($0) }
        #expect(left.map(\.healthSource) == ["Wahoo"])
    }
}

/// The one-time clean-up runs inside a migration: it must leave no orphans, or the database
/// won't open (this broke on a real phone's copy before foreign keys were kept on).
struct HealthDuplicateMigrationTests {
    @Test func theCleanUpMigrationRemovesDuplicatesAndTheirCardio() throws {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        try AppDatabase.migrator.migrate(queue, upTo: "v9: session start index")
        let utc = TimeZone(identifier: "UTC")!
        let start = ISO8601DateFormatter().date(from: "2023-10-14T13:00:00Z")!
        // Rows written as a v9 database holds them (raw SQL: today's records have later columns).
        _ = utc
        try queue.write { db in
            for (id, src) in [("A", "Strava"), ("B", "Wahoo")] {
                try db.execute(sql: """
                    INSERT INTO session (id, started_at, ended_at, local_date, name, source, external_id, health_id, health_source)
                    VALUES (?, ?, ?, '2023-10-14', 'Ride', 'healthkit', ?, ?, ?)
                    """, arguments: [id, start, start.addingTimeInterval(4 * 3600), "healthkit:\(id)", id, src])
                try db.execute(sql: """
                    INSERT INTO cardio_log (id, session_id, position, modality, duration_s, distance_m)
                    VALUES (?, ?, 0, 'bike', 14400, 100000)
                    """, arguments: ["c" + id, id])
            }
        }
        let db = try AppDatabase(queue)   // runs v10 (and later)
        let (sessions, cardio, orphans) = try db.writer.read { db in
            (try WorkoutSession.fetchCount(db), try CardioLog.fetchCount(db), try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").count)
        }
        #expect(sessions == 1 && cardio == 1 && orphans == 0)
    }

}
