import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Calories from body data (#12): no estimate without sex, age, height and weight.
struct CaloriesTests {
    @Test func navyBodyFatForMenAndWomen() throws {
        let man = try #require(Calories.navyBodyFat(sex: "male", heightCm: 178, neckCm: 38, waistCm: 86, hipsCm: nil))
        #expect(abs(man - 17.2) < 0.2)
        #expect(Calories.navyBodyFat(sex: "female", heightCm: 165, neckCm: 32, waistCm: 70, hipsCm: nil) == nil) // needs hips
        let woman = try #require(Calories.navyBodyFat(sex: "female", heightCm: 165, neckCm: 32, waistCm: 70, hipsCm: 96))
        #expect((20...30).contains(woman))
        #expect(Calories.navyBodyFat(sex: "male", heightCm: 178, neckCm: 40, waistCm: 38, hipsCm: nil) == nil) // nonsense
    }

    @Test func caliperBodyFatJacksonPollockThreeSite() throws {
        // Man, 30, chest 10 + abdomen 20 + thigh 15 = 45 mm → density 1.0677 → 13.6 %
        let man = try #require(Calories.caliperBodyFat(sex: "male", age: 30, sumMm: 45))
        #expect(abs(man - 13.6) < 0.1)
        // Woman, 30, triceps 15 + suprailiac 15 + thigh 25 = 55 mm → ≈ 22 %
        let woman = try #require(Calories.caliperBodyFat(sex: "female", age: 30, sumMm: 55))
        #expect((20...24).contains(woman))
        #expect(Calories.caliperSites(sex: "female") == ["triceps_mm", "suprailiac_mm", "thigh_mm"])
    }

    @Test func caliperWinsOverTapeOnTheSameDay() throws {
        let db = try AppDatabase.inMemory()
        var p = Profile(); p.sex = "male"; p.birth_year = 1996; p.height_cm = 178
        try db.setSetting(.profile, p)
        try db.saveMeasurements(neckCm: 38, waistCm: 86, hipsCm: nil, on: "2026-12-01")
        try db.saveSkinfolds(["chest_mm": 10, "abdomen_mm": 20], on: "2026-12-01") // one site short: no estimate
        #expect(try db.writer.read { try Double.fetchOne($0, sql: "SELECT COUNT(*) FROM body_metric WHERE source = 'caliper'") } == 0)
        try db.saveSkinfolds(["thigh_mm": 15], on: "2026-12-01")
        let bf = try db.writer.read { try Calories.latest($0, "body_fat_pct", onOrBefore: "2026-12-05") }
        #expect(bf.map { abs($0 - 13.6) < 0.1 } == true) // the caliper value, not the tape's 17 %
    }

    @Test func restingRateUsesLeanMassWhenKnown() {
        var b = Calories.Body(sex: "male", age: 32, heightCm: 178, weightKg: 80)
        #expect(b.restingKcalPerDay == 1757.5) // Mifflin-St Jeor
        b.sex = "female"
        #expect(b.restingKcalPerDay == 1591.5)
        b.bodyFatPct = 20
        #expect(abs(b.restingKcalPerDay - (370 + 21.6 * 64)) < 0.01) // Katch-McArdle
    }

    @Test func treadmillInclineRaisesTheCost() {
        let flat = Calories.cardioMET(modality: "walk", durationS: 1800, distanceM: 2500, inclinePct: 0, rpe: nil)
        let steep = Calories.cardioMET(modality: "walk", durationS: 1800, distanceM: 2500, inclinePct: 12, rpe: nil)
        #expect(abs(flat - 3.38) < 0.05)
        #expect(abs(steep - 8.52) < 0.05)
        #expect(Calories.cardioMET(modality: "row", durationS: 600, distanceM: nil, inclinePct: nil, rpe: 9) == 12)
    }

    @Test func noEstimateUntilEverythingIsThereThenOne() throws {
        let db = try AppDatabase.inMemory()
        let h = HistoryImport(source: "fitbod", sessions: [
            .init(external_id: "x:1", started_at: "2026-12-01T12:00:00Z", ended_at: "2026-12-01T13:00:00Z", session_rpe: 8,
                  exercises: [.init(exercise_id: "barbell_back_squat", sets: [.init(reps: 5, load_kg: 100)])],
                  cardio: [.init(modality: "walk", indoor: true, duration_s: 1800, distance_m: 2500, incline_pct: 12)]),
        ])
        try db.writer.write { try h.apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
        let id = try db.writer.read { try String.fetchOne($0, sql: "SELECT id FROM session")! }
        #expect(try db.writer.read { try Calories.missing($0, on: "2026-12-01") } == [.sex, .age, .height, .weight])
        #expect(try db.writer.read { try Calories.estimate(sessionId: id, $0) } == nil)

        var p = Profile(); p.sex = "male"; p.birth_year = 1994; p.height_cm = 178
        try db.setSetting(.profile, p)
        #expect(try db.writer.read { try Calories.missing($0, on: "2026-12-01") } == [.weight])
        try db.saveWeight(kg: 80, on: "2026-12-05") // after the workout: still the best guess
        let e = try #require(try db.writer.read { try Calories.estimate(sessionId: id, $0) })
        #expect(abs(e.cardio[0].kcal - 275) <= 1)
        #expect(e.strengthKcal > 0 && e.total == e.strengthKcal + e.cardio[0].kcal)

        // Measurements add body fat (source "tape"), and the estimate moves with it.
        try db.saveMeasurements(neckCm: 38, waistCm: 86, hipsCm: nil, on: "2026-11-30")
        let bf = try db.writer.read { try Double.fetchOne($0, sql: "SELECT value FROM body_metric WHERE type = 'body_fat_pct' AND source = 'tape'") }
        #expect(bf.map { abs($0 - 17.2) < 0.2 } == true)
        let lean = try #require(try db.writer.read { try Calories.estimate(sessionId: id, $0) })
        #expect(lean.total > e.total)
    }
}
