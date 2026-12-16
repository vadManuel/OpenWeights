import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// The numbers on the canvas page "Closer body fat" (bodyfat): the owner's Dec 16 entries, then
/// a made-up DEXA in January and the weeks after it.
struct BodyFatTests {
    static let height = 170.18
    static func navy(waistIn: Double) -> Double { Calories.navyBodyFat(sex: "male", heightCm: height, neckCm: 41, waistCm: waistIn * 2.54, hipsCm: nil)! }
    static func jp3(_ sum: Double, age: Int) -> Double { Calories.caliperBodyFat(sex: "male", age: age, sumMm: sum)! }
    static func row(_ date: String, _ value: Double, _ source: String) -> BodyMetric {
        BodyMetric(id: ULID.make(), type: "body_fat_pct", date: date, value: value, source: source)
    }

    @Test func formulasMatchTheHandChecks() {
        #expect(Calories.navyBodyFat(sex: "male", heightCm: Self.height, neckCm: 41, waistCm: 95, hipsCm: nil) == 22.9)
        #expect(Calories.caliperBodyFat(sex: "male", age: 29, sumMm: 63) == 18.7)
        #expect(Calories.caliperBodyFat7(sex: "male", age: 29, sumMm: 118) == 17.0)
        // Women, JP7: density 1.097 − 0.00046971·S + 0.00000056·S² − 0.00012828·age.
        let s = 140.0, age = 35.0
        let d = 1.097 - 0.00046971 * s + 0.00000056 * s * s - 0.00012828 * age
        #expect(Calories.caliperBodyFat7(sex: "female", age: 35, sumMm: s) == ((495 / d - 450) * 10).rounded() / 10)
    }

    @Test func todayCombinesTapeAndCalipersByTheirMargins() throws {
        let fat = BodyFat(rows: [Self.row("2026-12-16", 22.9, "tape"), Self.row("2026-12-16", 18.7, "caliper")])
        let w = try #require(fat.latest)
        #expect(w.start == "2026-12-14") // Monday
        #expect(abs(w.estimate - 20.52) < 0.01) // shown "21%" (stored estimates are rounded to 0.1)
        #expect(abs(w.margin - 2.63) < 0.01) // shown "± 3"
        #expect(w.readings.map(\.method) == [.tape, .calipers])
        #expect(w.readings.allSatisfy { $0.corrected == nil } && !w.corrected && w.apart == nil)
    }

    /// The example: DEXA 21.0 on Jan 12, 2027, with that day's tape, calipers and scale.
    static func example() -> [BodyMetric] {
        var rows = [
            row("2026-12-16", navy(waistIn: 37.4), "tape"), row("2026-12-16", 18.7, "caliper"),
            row("2027-01-12", 21.0, "dexa"),
            row("2027-01-12", navy(waistIn: 37.1), "tape"), row("2027-01-12", jp3(61, age: 30), "caliper"),
            row("2027-02-01", navy(waistIn: 36.9), "tape"), row("2027-02-01", jp3(58, age: 30), "caliper"),
            row("2027-02-15", jp3(56, age: 30), "caliper"),
            row("2027-03-03", navy(waistIn: 36.4), "tape"), row("2027-03-03", jp3(56, age: 30), "caliper"),
        ]
        // The scale: 25.6 on average the 2 weeks to Jan 12, 24.4 the 2 weeks to Mar 3.
        rows += ["2027-01-02", "2027-01-07", "2027-01-12"].map { row($0, 25.6, "healthkit") }
        rows += [("2027-02-20", 24.0), ("2027-02-25", 24.4), ("2027-03-03", 24.8)].map { row($0.0, $0.1, "healthkit") }
        return rows
    }

    @Test func aScanSetsEachMethodsOffset() throws {
        let fat = BodyFat(rows: Self.example())
        let scan = try #require(fat.latestScan)
        #expect(scan.kind == .dexa)
        #expect(abs(scan.offsets[.tape]! - -1.4) < 0.001)
        #expect(abs(scan.offsets[.calipers]! - 2.8) < 0.001)
        #expect(abs(scan.offsets[.scale]! - -4.6) < 0.01)
    }

    @Test func weeksAfterTheScanAreCorrected() throws {
        let fat = BodyFat(rows: Self.example())
        let byStart = Dictionary(uniqueKeysWithValues: fat.weeks.map { ($0.start, $0) })
        #expect(fat.weeks.map(\.start) == ["2027-03-01", "2027-02-15", "2027-02-01", "2027-01-11", "2026-12-14"])

        let mar = try #require(byStart["2027-03-01"])
        #expect(mar.readings.map(\.method) == [.tape, .calipers, .scale])
        #expect(mar.readings.map { ($0.value * 10).rounded() / 10 } == [19.7, 19.6, 19.8])
        #expect(abs(mar.estimate - 19.67) < 0.01 && abs(mar.margin - 1.56) < 0.01) // "20% ± 2"
        #expect(mar.readings[2].count == 3 && mar.corrected)

        let feb15 = try #require(byStart["2027-02-15"])
        #expect(abs(feb15.estimate - 19.6) < 0.01 && abs(feb15.margin - 2.24) < 0.01)
        let feb1 = try #require(byStart["2027-02-01"])
        #expect(abs(feb1.estimate - 20.36) < 0.01 && abs(feb1.margin - 1.72) < 0.01)

        // The scan's week is the scan.
        let jan = try #require(byStart["2027-01-11"])
        #expect(jan.estimate == 21 && jan.margin == 1 && jan.scan?.kind == .dexa && !jan.corrected)

        // Before the first scan: corrected by it too.
        let dec = try #require(byStart["2026-12-14"])
        #expect(abs(dec.estimate - 21.5) < 0.01 && abs(dec.margin - 1.72) < 0.01)
        #expect(dec.readings.map { "\(Int($0.measured.rounded())) → \(Int($0.value.rounded()))" } == ["23 → 22", "19 → 22"])
    }

    @Test func eachReadingUsesTheLatestScanBeforeIt() {
        let rows = [
            Self.row("2027-01-10", 20, "dexa"), Self.row("2027-01-10", 22, "tape"),   // tape −2
            Self.row("2027-07-10", 18, "bod_pod"), Self.row("2027-07-12", 21, "tape"), // tape −3
            Self.row("2026-11-01", 24, "tape"), Self.row("2027-04-01", 23, "tape"), Self.row("2027-09-01", 20, "tape"),
        ]
        let fat = BodyFat(rows: rows)
        #expect(fat.correct(.tape, measured: 24, on: "2026-11-01").corrected == 22) // before both: the first
        #expect(fat.correct(.tape, measured: 23, on: "2027-04-01").corrected == 21) // between: the January one
        #expect(fat.correct(.tape, measured: 20, on: "2027-09-01").corrected == 17) // after both: July's
        // A Bod Pod's own margin is ±2: corrected tape ±√(2.5² + 2²).
        #expect(abs(fat.correct(.tape, measured: 20, on: "2027-09-01").margin - 3.2) < 0.01)
        // A method with no reading near any scan stays as measured.
        #expect(fat.correct(.calipers, measured: 15, on: "2027-09-01").corrected == nil)
    }

    @Test func warnsWhenTapeAndCalipersAreFarApart() throws {
        let fat = BodyFat(rows: [Self.row("2026-12-16", 28, "tape"), Self.row("2026-12-16", 17, "caliper")])
        let w = try #require(fat.latest)
        #expect(w.apart == 11)
        #expect(abs(w.estimate - 21.77) < 0.01)
    }

    @Test func theScaleNeedsThreeReadingsInTwoWeeks() {
        let two = BodyFat(rows: [Self.row("2026-12-10", 25, "healthkit"), Self.row("2026-12-16", 24, "healthkit")])
        #expect(two.weeks.isEmpty)
        let three = BodyFat(rows: [Self.row("2026-12-03", 26, "healthkit"), Self.row("2026-12-10", 25, "healthkit"), Self.row("2026-12-16", 24, "healthkit")])
        #expect(three.latest?.estimate == 25 && three.latest?.margin == 5)
    }

    @Test func caloriesUseThisWeeksCombinedNumber() throws {
        let f = try Fixture()
        try f.db.setSetting(.profile, { var p = Profile(experience: "beginner"); p.sex = "male"; p.birth_year = 1997; p.height_cm = Self.height; return p }())
        try f.db.writer.write { db in
            try BodyMetric(id: "w", type: "weight_kg", date: "2026-12-16", value: 91, source: "user").insert(db)
            try Self.row("2026-12-16", 22.9, "tape").insert(db)
            try Self.row("2026-12-16", 18.7, "caliper").insert(db)
        }
        let body = try f.db.writer.read { try Calories.body($0, on: "2026-12-17") }
        #expect(abs((body?.bodyFatPct ?? 0) - 20.52) < 0.01)
    }

    @Test func sevenSitesOnADayUseJacksonPollock7() throws {
        let f = try Fixture()
        try f.db.setSetting(.profile, { var p = Profile(experience: "beginner"); p.sex = "male"; p.birth_year = 1997; p.height_cm = Self.height; return p }())
        let sites: [String: Double] = ["chest_mm": 9, "midaxillary_mm": 14, "triceps_mm": 12, "subscapular_mm": 16, "abdomen_mm": 31, "suprailiac_mm": 13, "thigh_mm": 23]
        #expect(sites.values.reduce(0, +) == 118)
        try f.db.saveBodyDay(.calipers, values: sites, on: "2026-12-16")
        let day = try #require(try f.db.bodyDays(.calipers).first)
        #expect(day.values.count == 7 && day.bodyFat == 17.0)
        // Three sites alone: Jackson-Pollock 3.
        try f.db.saveBodyDay(.calipers, values: ["chest_mm": 9, "abdomen_mm": 31, "thigh_mm": 23], on: "2026-12-17")
        #expect(try f.db.bodyDays(.calipers).first?.bodyFat == 18.7)
    }

    @Test func scansAreTheirOwnEntriesBesideTheDaysEstimates() throws {
        let f = try Fixture()
        try f.db.writer.write { try Self.row("2027-01-12", 22.4, "tape").insert($0) }
        try f.db.saveScan(.dexa, value: 21, on: "2027-01-12")
        let scans = try f.db.bodyDays(.scan)
        #expect(scans.map(\.source) == ["dexa"] && scans.first?.values["body_fat_pct"] == 21)
        // Changed to a Bod Pod on another day: the old one goes, the tape estimate stays.
        try f.db.saveScan(.bod_pod, value: 20.5, on: "2027-01-13", replacing: scans.first)
        #expect(try f.db.bodyDays(.scan).map(\.id) == ["2027-01-13|bod_pod"])
        try f.db.deleteBodyDay(.scan, try f.db.bodyDays(.scan)[0])
        #expect(try f.db.bodyDays(.scan).isEmpty)
        #expect(try f.db.bodyFat().latest?.readings.map(\.method) == [.tape])
    }

    @Test func healthBodyFatStaysBesideTheDaysEstimates() throws {
        let f = try Fixture()
        try f.db.writer.write { db in
            try Self.row("2026-12-16", 22.9, "tape").insert(db)
            try HealthSync.apply([HealthSample(type: "body_fat_pct", date: "2026-12-16", value: 24.1)], db)
        }
        let sources = try f.db.writer.read { try String.fetchAll($0, sql: "SELECT source FROM body_metric WHERE type = 'body_fat_pct' ORDER BY source") }
        #expect(sources == ["healthkit", "tape"])
        // A number typed by the assistant that day still wins over Health's.
        try f.db.writer.write { db in
            try Self.row("2026-12-17", 23, "assistant").insert(db)
            try HealthSync.apply([HealthSample(type: "body_fat_pct", date: "2026-12-17", value: 24.1)], db)
        }
        #expect(try f.db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM body_metric WHERE date = '2026-12-17' AND source = 'healthkit'") } == 0)
    }

    @Test func theAssistantLogsChangesAndDeletesAScan() throws {
        let f = try Fixture()
        try f.db.writer.write { db in
            try Self.row("2027-01-12", 22.4, "tape").insert(db)
            try Self.row("2027-01-12", 18.2, "caliper").insert(db)
        }
        try f.db.writer.write { db in
            try InboxApplier().applyBodyMetrics(.init(metrics: [.init(type: "body_fat_pct", date: "2027-01-12", value: 21, scan: "dexa")]), db)
        }
        let all = { try f.db.writer.read { try BodyMetric.filter(Column("type") == "body_fat_pct").order(Column("source")).fetchAll($0).map { "\($0.source) \($0.date) \($0.value)" } } }
        #expect(try all() == ["caliper 2027-01-12 18.2", "dexa 2027-01-12 21.0", "tape 2027-01-12 22.4"])
        try f.db.writer.write { db in
            try InboxApplier().applyBodyMetricsUpdate(.init(changes: [.init(type: "body_fat_pct", date: "2027-01-12", new_date: "2027-01-11", value: 20.8, source: "dexa")]), db)
        }
        #expect(try all() == ["caliper 2027-01-12 18.2", "dexa 2027-01-11 20.8", "tape 2027-01-12 22.4"])
        try f.db.writer.write { db in
            try InboxApplier().applyBodyMetricsDelete(.init(metrics: [.init(type: "body_fat_pct", date: "2027-01-11", source: "dexa")]), db)
        }
        #expect(try all() == ["caliper 2027-01-12 18.2", "tape 2027-01-12 22.4"])
    }

    @Test func theAssistantReadsTheCombinedNumber() throws {
        let fat = BodyFat(rows: Self.example())
        let out = try #require(SnapshotBuilder.bodyFat(fat, today: "2027-03-04"))
        #expect(out.estimate == 19.7 && out.plus_minus == 1.6 && out.week == "2027-03-01")
        #expect(out.readings.map(\.method) == ["tape", "calipers", "scale"])
        #expect(out.readings[0].measured == 21.1 && out.readings[0].corrected == 19.7)
        #expect(out.scan?.kind == "dexa" && out.scan?.days_ago == 51 && out.scan?.offsets["calipers"] == 2.8)
    }
}
