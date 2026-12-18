import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// A small, realistic history in a fresh database. "Now" is Thu 2026-12-10, noon in Chicago.
struct Fixture {
    static let tz = TimeZone(identifier: "America/Chicago")!
    static let cal = LocalCalendar(timeZone: tz)
    static let now = ISO8601DateFormatter().date(from: "2026-12-10T18:00:00Z")!
    static let lb = Units.kgPerLb

    let db: AppDatabase
    let home = Gym(id: "gym_home", name: "Home garage",
                   items: ["barbell", "squat_rack", "incline_bench", "adjustable_dumbbells", "pull_up_bar"],
                   weights: AvailableWeights(dumbbells: .range(min: 5, max: 52.5, step: 2.5), barbell: 45))
    let work = Gym(id: "gym_work", name: "Work gym",
                   items: ["barbell", "squat_rack", "dumbbells", "cable_machine", "machines", "leg_press"])

    init() throws {
        db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.imperial)
        var profile = Profile(experience: "intermediate")
        profile.birth_year = 1992
        profile.sex = "male"
        try db.setSetting(.profile, profile)
        var goals = Goals(primary: "strength")
        goals.focus_muscles = ["rear_delts"]
        try db.setSetting(.goals, goals)
        try db.setSetting(.schedule, SchedulePrefs(target_sessions_per_week: 4, session_minutes: 60))
        try db.setSetting(.gymSettings, GymSettings(default_gym_id: home.id, by_day: ["thu": work.id]))
        try db.writer.write { [home, work] db in
            try home.insert(db)
            try work.insert(db)
            try ConstraintRecord(kind: "injury", description: "Left shoulder impingement", muscles: ["front_delts"],
                                 severity: "mild", since: "2026-11-20").insert(db)
            try BodyMetric(id: "w1", type: "weight_kg", date: "2026-12-09", value: 185 * Self.lb, source: "healthkit").insert(db)
            try BodyMetric(id: "w0", type: "weight_kg", date: "2026-11-05", value: 188 * Self.lb, source: "healthkit").insert(db)
        }
        // Squats every Monday for 9 weeks, getting stronger; pull-ups with added weight.
        for week in 0..<9 {
            let day = Self.cal.adding(days: -3 - 7 * week, to: "2026-12-10") // Mondays
            try logStrength(day: day, name: "Lower A", exercises: [
                ("barbell_back_squat", (0..<3).map { _ in (load: Double(275 - 5 * week), reps: 5, rpe: 8.0) }),
                ("romanian_deadlift", [(205, 8, 8), (205, 8, 8.5)]),
            ])
            try logStrength(day: Self.cal.adding(days: 1, to: day), name: "Upper A", exercises: [
                ("pull_up", [(20, 6, 8), (20, 6, 8.5)]),
                ("incline_dumbbell_press", [(60, 8, 8)]),
            ])
        }
        // A zone 2 run yesterday.
        try db.writer.write { db in
            let s = WorkoutSession(startedAt: Self.at("2026-12-09", hour: 7), endedAt: Self.at("2026-12-09", hour: 7, minute: 42),
                                   localDate: "2026-12-09", source: "healthkit", externalId: "hk-1")
            try s.insert(db)
            try CardioLog(sessionId: s.id, modality: "run", indoor: false, durationS: 2520, distanceM: 4.8 * 1609.344,
                          avgHr: 142, zoneMinutes: [4, 30, 8, 0, 0]).insert(db)
        }
    }

    static func at(_ day: String, hour: Int, minute: Int = 0) -> Date {
        cal.date(day)!.addingTimeInterval(Double(hour * 3600 + minute * 60))
    }

    func logStrength(day: String, name: String, exercises: [(String, [(load: Double, reps: Int, rpe: Double)])]) throws {
        try db.writer.write { db in
            let s = WorkoutSession(startedAt: Self.at(day, hour: 18), endedAt: Self.at(day, hour: 19), localDate: day,
                                   name: name, gymId: "gym_home", sessionRpe: 8)
            try s.insert(db)
            for (i, (id, sets)) in exercises.enumerated() {
                let e = SessionExercise(sessionId: s.id, position: i, exerciseId: id)
                try e.insert(db)
                for (j, set) in sets.enumerated() {
                    try SetLog(sessionExerciseId: e.id, position: j, loadKg: set.load * Self.lb, reps: set.reps, rpe: set.rpe,
                               completedAt: Self.at(day, hour: 18, minute: 5 + 3 * j)).insert(db)
                }
            }
        }
    }

    func snapshot() throws -> Snapshot {
        try SnapshotBuilder(appVersion: "0.1.0").build(db, now: Self.now, timeZone: Self.tz)
    }
}

struct TrainingMathTests {
    @Test func e1rmAndInverse() throws {
        let e = try #require(TrainingMath.e1rm(load: 275, reps: 5, rpe: 8))
        #expect(abs(e - 339.17) < 0.01)
        #expect(abs(TrainingMath.load(forE1rm: e, reps: 5, rpe: 8) - 275) < 0.001)
        #expect(TrainingMath.e1rm(load: 100, reps: 15, rpe: 9) == nil)
    }

    @Test func setStrings() {
        #expect(TrainingMath.setString(measure: .loadReps, load: 102.5, reps: 5, timeS: nil, distanceM: nil, rpe: 8) == "102.5x5@8")
        #expect(TrainingMath.setString(measure: .bodyweight, load: 20, reps: 6, timeS: nil, distanceM: nil, rpe: 8.5) == "+20x6@8.5")
        #expect(TrainingMath.setString(measure: .bodyweight, load: -30, reps: 8, timeS: nil, distanceM: nil, rpe: nil) == "-30x8")
        #expect(TrainingMath.setString(measure: .bodyweight, load: nil, reps: 10, timeS: nil, distanceM: nil, rpe: 9) == "10@9")
        #expect(TrainingMath.setString(measure: .time, load: nil, reps: nil, timeS: 45, distanceM: nil, rpe: nil) == "45s")
        #expect(TrainingMath.setString(measure: .loadDistance, load: 70, reps: nil, timeS: nil, distanceM: 40, rpe: nil) == "70x40")
        #expect(TrainingMath.pace(seconds: 525, per: "mi") == "8:45/mi")
    }

    @Test func calendar() {
        let cal = Fixture.cal
        #expect(cal.weekStart("2026-12-10") == "2026-12-07")
        #expect(cal.weekdayKey("2026-12-10") == "thu")
        #expect(cal.timestamp(Fixture.now) == "2026-12-10T12:00:00-06:00")
    }
}

struct SnapshotBuilderTests {
    @Test func reportsInTheUsersUnits() throws {
        let s = try Fixture().snapshot()
        #expect(s.as_of == "2026-12-10T12:00:00-06:00")
        #expect(s.units.load == .lb)
        let squat = try #require(s.exercise_stats?.first { $0.exercise_id == "barbell_back_squat" })
        #expect(squat.last_top_set == "275x5@8")
        #expect(squat.e1rm == 339)
        #expect(squat.exposures_90d == 9)
        #expect((squat.e1rm_change_8w_pct ?? 0) > 5)
        #expect(squat.stalled == false)
        let pullup = try #require(s.exercise_stats?.first { $0.exercise_id == "pull_up" })
        #expect(pullup.last_top_set.hasPrefix("+20x6"))
        #expect(pullup.e1rm != nil) // body weight known
    }

    @Test func summarizesRecentSessionsAndSchedule() throws {
        let s = try Fixture().snapshot()
        let recent = try #require(s.recent_sessions)
        #expect(recent.first?.kind == "cardio")
        #expect(recent.first?.cardio?.first?.pace == "8:45/mi")
        #expect(recent.first?.cardio?.first?.distance == 4.8)
        let lower = try #require(recent.first { $0.name == "Lower A" })
        #expect(lower.exercises.first?.sets == ["275x5@8", "275x5@8", "275x5@8"])
        #expect(s.schedule.last_session_date == "2026-12-09")
        #expect(s.schedule.sessions_last_7d == 3)
        // Always there, 0 before any stretch session (the assistant reads it).
        #expect(s.schedule.stretch_sessions_last_28d == 0)
        #expect(String(data: try JSONEncoder().encode(s.schedule), encoding: .utf8)?.contains("\"stretch_sessions_last_28d\":0") == true)
        #expect(s.gyms.by_day == ["thu": "gym_work"])
        #expect(s.constraints.first?.severity == "mild")
        #expect(s.profile.age_years == 34)
        #expect(s.profile.heart_rate?.max_source == "estimated")
        #expect(s.body?.weight?.latest == 185)
        #expect(s.body?.weight?.change_30d == -3)
    }

    @Test func recoveryReflectsRecentWork() throws {
        let s = try Fixture().snapshot()
        let pct = Dictionary(uniqueKeysWithValues: s.recovery.map { ($0.muscle, $0.recovery_pct) })
        // Monday squats + yesterday's run: quads lag chest, which last trained Tuesday lightly.
        #expect(pct["quads"]! < pct["chest"]!)
        #expect(pct["neck"] == 100)
        #expect(s.training_load.acute_7d > 0)
        #expect(s.training_load.ratio > 0.5 && s.training_load.ratio < 2)
        #expect(s.volume_history?.count == 12)
        #expect(s.volume_history?.first?.week_start == "2026-12-07")
    }

    @Test func respectsSharing() throws {
        let f = try Fixture()
        try f.db.setSetting(.sharing, Sharing(body: false, notes: false))
        let s = try f.snapshot()
        #expect(s.body == nil)
        #expect(s.notes == nil)
        #expect(s.sharing == ["body": false, "notes": false])
    }

    @Test func staysWithinSizeBudget() throws {
        let data = try JSONEncoder.stable.encode(try Fixture().snapshot())
        #expect(data.count < 30_000)
    }

    /// Writes the fixture's snapshot for the server's tests. Run with OPENWEIGHTS_WRITE_SNAPSHOT=<path>.
    @Test func writeSnapshotWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["OPENWEIGHTS_WRITE_SNAPSHOT"] else { return }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(try Fixture().snapshot()).write(to: URL(fileURLWithPath: path))
    }
}
