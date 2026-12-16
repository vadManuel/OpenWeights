import Foundation
import GRDB

/// Calorie estimates (#12). Only from what the user gave: without sex, age, height and weight
/// there is no estimate (no defaults are guessed). Tape measurements (neck, waist, hips) add a
/// body-fat estimate, which makes the resting rate, and so every estimate, more accurate.
public enum Calories {
    /// What's needed and missing, in the order the app asks for it.
    public enum Need: String, CaseIterable, Sendable { case sex, age, height, weight }

    /// The person, as of a day.
    public struct Body: Sendable, Equatable {
        public var sex: String // female | male
        public var age: Int
        public var heightCm: Double
        public var weightKg: Double
        public var bodyFatPct: Double?

        public init(sex: String, age: Int, heightCm: Double, weightKg: Double, bodyFatPct: Double? = nil) {
            self.sex = sex; self.age = age; self.heightCm = heightCm; self.weightKg = weightKg; self.bodyFatPct = bodyFatPct
        }

        /// Resting metabolic rate, kcal/day: Katch-McArdle from lean mass when body fat is
        /// known, else Mifflin-St Jeor.
        public var restingKcalPerDay: Double {
            if let bf = bodyFatPct, bf > 0, bf < 75 {
                return 370 + 21.6 * weightKg * (1 - bf / 100)
            }
            let base = 10 * weightKg + 6.25 * heightCm - 5 * Double(age)
            return sex == "male" ? base + 5 : base - 161
        }

        /// Active calories (above resting) for `minutes` at `met`: METs scaled by this
        /// person's own resting rate rather than the textbook 3.5 ml/kg/min.
        public func activeKcal(met: Double, minutes: Double) -> Double {
            max(0, met - 1) * restingKcalPerDay / 1440 * minutes
        }
    }

    public struct Estimate: Sendable, Equatable {
        public var strengthKcal: Double
        public var cardio: [(modality: String, kcal: Double)]
        public var total: Double { strengthKcal + cardio.reduce(0) { $0 + $1.kcal } }

        public static func == (a: Estimate, b: Estimate) -> Bool {
            a.strengthKcal == b.strengthKcal && a.cardio.map(\.modality) == b.cardio.map(\.modality) && a.cardio.map(\.kcal) == b.cardio.map(\.kcal)
        }
    }

    // MARK: Body fat

    /// US Navy tape method. Lengths in cm; women need hips. Nil when the numbers don't make sense.
    public static func navyBodyFat(sex: String, heightCm: Double, neckCm: Double, waistCm: Double, hipsCm: Double?) -> Double? {
        let bf: Double
        if sex == "female" {
            guard let hips = hipsCm, waistCm + hips - neckCm > 0 else { return nil }
            bf = 495 / (1.29579 - 0.35004 * log10(waistCm + hips - neckCm) + 0.22100 * log10(heightCm)) - 450
        } else {
            guard waistCm - neckCm > 0 else { return nil }
            bf = 495 / (1.0324 - 0.19077 * log10(waistCm - neckCm) + 0.15456 * log10(heightCm)) - 450
        }
        return (3...60).contains(bf) ? (bf * 10).rounded() / 10 : nil
    }

    /// Skinfold sites (mm) for the Jackson-Pollock 3-site method, by sex; or all seven.
    public static func caliperSites(sex: String?, seven: Bool = false) -> [String] {
        if seven { return sevenSites }
        return sex == "female" ? ["triceps_mm", "suprailiac_mm", "thigh_mm"] : ["chest_mm", "abdomen_mm", "thigh_mm"]
    }

    /// Jackson-Pollock 7-site, the same for both sexes, in the order they're usually pinched.
    public static let sevenSites = ["chest_mm", "midaxillary_mm", "triceps_mm", "subscapular_mm", "abdomen_mm", "suprailiac_mm", "thigh_mm"]

    /// Jackson-Pollock 7-site body density, then Siri. Skinfolds in mm, all seven summed.
    public static func caliperBodyFat7(sex: String, age: Int, sumMm: Double) -> Double? {
        guard sumMm > 10, sumMm < 500 else { return nil }
        let a = Double(age)
        let density = sex == "female"
            ? 1.097 - 0.00046971 * sumMm + 0.00000056 * sumMm * sumMm - 0.00012828 * a
            : 1.112 - 0.00043499 * sumMm + 0.00000055 * sumMm * sumMm - 0.00028826 * a
        let bf = 495 / density - 450
        return (3...60).contains(bf) ? (bf * 10).rounded() / 10 : nil
    }

    /// Jackson-Pollock 3-site body density, then Siri. Skinfolds in mm, by `caliperSites`.
    public static func caliperBodyFat(sex: String, age: Int, sumMm: Double) -> Double? {
        guard sumMm > 5, sumMm < 250 else { return nil }
        let a = Double(age)
        let density = sex == "female"
            ? 1.0994921 - 0.0009929 * sumMm + 0.0000023 * sumMm * sumMm - 0.0001392 * a
            : 1.10938 - 0.0008267 * sumMm + 0.0000016 * sumMm * sumMm - 0.0002574 * a
        let bf = 495 / density - 450
        return (3...60).contains(bf) ? (bf * 10).rounded() / 10 : nil
    }

    /// Works out the caliper body fat for a day from that day's skinfolds and saves it (source
    /// "caliper"), when sex and birth year are set: all seven sites by Jackson-Pollock 7, else
    /// the three for the user's sex by Jackson-Pollock 3.
    public static func updateCaliperBodyFat(_ db: Database, on day: String) throws {
        let p = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
        guard let sex = p.sex, let born = p.birth_year, let year = Int(day.prefix(4)) else { return }
        func sum(_ sites: [String]) throws -> Double? {
            var total = 0.0
            for site in sites {
                guard let v = try Double.fetchOne(db, sql: "SELECT value FROM body_metric WHERE type = ? AND date = ? LIMIT 1", arguments: [site, day]) else { return nil }
                total += v
            }
            return total
        }
        let bf: Double
        if let s7 = try sum(sevenSites), let v = caliperBodyFat7(sex: sex, age: year - born, sumMm: s7) {
            bf = v
        } else if let s3 = try sum(caliperSites(sex: sex)), let v = caliperBodyFat(sex: sex, age: year - born, sumMm: s3) {
            bf = v
        } else { return }
        try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, 'body_fat_pct', ?, ?, 'caliper')",
                       arguments: [ULID.make(), day, bf])
    }

    // MARK: Activities

    /// METs for a cardio block. Walks, runs and hikes with a distance use the ACSM equations
    /// (speed and treadmill incline); everything else a table by effort (RPE ≤ 4, 5–7, 8+).
    public static func cardioMET(modality: String, durationS: Int, distanceM: Double?, inclinePct: Double?, rpe: Double?) -> Double {
        let grade = max(0, inclinePct ?? 0) / 100
        if let d = distanceM, d > 0, durationS > 0, ["walk", "run", "hike"].contains(modality) {
            let speed = d / (Double(durationS) / 60) // m/min
            let running = modality == "run" || speed > 134
            let vo2 = running ? 0.2 * speed + 0.9 * speed * grade + 3.5 : 0.1 * speed + 1.8 * speed * grade + 3.5
            return min(20, max(2, vo2 / 3.5))
        }
        let table: [String: (Double, Double, Double)] = [
            "run": (7.0, 9.8, 11.5), "walk": (3.0, 3.8, 5.0), "hike": (5.3, 6.0, 7.8), "bike": (4.0, 6.8, 10.0),
            "row": (4.8, 7.0, 12.0), "swim": (5.8, 8.3, 10.0), "elliptical": (4.6, 5.0, 7.0), "stair": (4.0, 8.8, 9.0),
            "ski_erg": (6.8, 8.5, 12.0), "jump_rope": (8.8, 11.8, 12.3), "climb": (5.8, 7.5, 8.0),
        ]
        let (low, mid, high) = table[modality] ?? (4.0, 6.0, 8.0)
        var met = rpe.map { $0 <= 4 ? low : $0 >= 8 ? high : mid } ?? mid
        // An incline walk without a distance still costs more: about 1 MET per 5 %.
        if modality == "walk" || modality == "hike" { met += grade * 20 }
        return met
    }

    /// Resistance training: light to moderate, or vigorous at RPE 8 and up.
    public static func strengthMET(sessionRpe: Double?) -> Double { (sessionRpe ?? 7) >= 8 ? 5.0 : 3.5 }

    // MARK: From the database

    /// What the user still needs to give for calories, as of a day.
    public static func missing(_ db: Database, on day: String) throws -> [Need] {
        let p = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
        var out: [Need] = []
        if p.sex != "female" && p.sex != "male" { out.append(.sex) }
        if p.birth_year == nil { out.append(.age) }
        if p.height_cm == nil { out.append(.height) }
        if try latest(db, "weight_kg", onOrBefore: day) == nil { out.append(.weight) }
        return out
    }

    /// The person on a day, or nil when something's missing.
    public static func body(_ db: Database, on day: String) throws -> Body? {
        let p = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
        guard let sex = p.sex, sex == "female" || sex == "male", let born = p.birth_year, let height = p.height_cm,
              let weight = try latest(db, "weight_kg", onOrBefore: day),
              let year = Int(day.prefix(4)) else { return nil }
        // This week's combined estimate (scans, corrected tape and calipers, the scale).
        let bf = try BodyFat(rows: BodyMetric.filter(Column("type") == "body_fat_pct").fetchAll(db)).week(onOrBefore: day)?.estimate
        return Body(sex: sex, age: max(10, year - born), heightCm: height, weightKg: weight, bodyFatPct: bf)
    }

    /// The latest value of a metric on or before a day; else the earliest after it (a weight
    /// logged a week after a workout is still the best guess for it).
    static func latest(_ db: Database, _ type: String, onOrBefore day: String) throws -> Double? {
        // Same day, calipers beat a tape estimate.
        let order = "(source = 'caliper') DESC"
        if let v = try Double.fetchOne(db, sql: "SELECT value FROM body_metric WHERE type = ? AND date <= ? ORDER BY date DESC, \(order) LIMIT 1", arguments: [type, day]) {
            return v
        }
        return try Double.fetchOne(db, sql: "SELECT value FROM body_metric WHERE type = ? ORDER BY date, \(order) LIMIT 1", arguments: [type])
    }

    /// Works out the Navy body fat from the latest tape measurements for a day and saves it
    /// (source "tape"), when sex, height, neck and waist (and hips for women) are there.
    public static func updateTapeBodyFat(_ db: Database, on day: String) throws {
        let p = try AppDatabase.setting(db, .profile, as: Profile.self) ?? Profile()
        guard let sex = p.sex, let h = p.height_cm,
              let neck = try latest(db, "neck_cm", onOrBefore: day),
              let waist = try latest(db, "waist_cm", onOrBefore: day),
              let bf = navyBodyFat(sex: sex, heightCm: h, neckCm: neck, waistCm: waist,
                                   hipsCm: try latest(db, "hips_cm", onOrBefore: day)) else { return }
        try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, 'body_fat_pct', ?, ?, 'tape')",
                       arguments: [ULID.make(), day, bf])
    }

    /// Active calories for a logged workout, or nil when the body data isn't there.
    public static func estimate(sessionId: String, _ db: Database) throws -> Estimate? {
        guard let s = try WorkoutSession.fetchOne(db, key: sessionId), let body = try body(db, on: s.localDate) else { return nil }
        let cardio = try CardioLog.filter(Column("session_id") == sessionId).order(Column("position")).fetchAll(db)
        let cardioKcal = cardio.map { c in
            (c.modality, body.activeKcal(met: cardioMET(modality: c.modality, durationS: c.durationS, distanceM: c.distanceM,
                                                         inclinePct: c.inclinePct, rpe: c.rpe),
                                         minutes: Double(c.durationS) / 60))
        }
        let hasSets = try SessionExercise.filter(Column("session_id") == sessionId).fetchCount(db) > 0
        let activeMin = (s.activeSeconds ?? 0) / 60
        let cardioMin = Double(cardio.reduce(0) { $0 + $1.durationS }) / 60
        let strengthMin = hasSets ? max(0, activeMin - cardioMin) : 0
        let strength = body.activeKcal(met: strengthMET(sessionRpe: s.sessionRpe), minutes: strengthMin)
        return Estimate(strengthKcal: strength.rounded(), cardio: cardioKcal.map { ($0.0, $0.1.rounded()) })
    }
}

extension AppDatabase {
    /// Saves tape measurements for a day and, when they give one, the Navy body-fat estimate
    /// (source "tape"). Lengths in cm.
    public func saveMeasurements(neckCm: Double?, waistCm: Double?, hipsCm: Double?, on day: String) throws {
        try writer.write { db in
            for (type, v) in [("neck_cm", neckCm), ("waist_cm", waistCm), ("hips_cm", hipsCm)] {
                guard let v else { continue }
                try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, ?, ?, ?, 'user')",
                               arguments: [ULID.make(), type, day, v, ])
            }
            try Calories.updateTapeBodyFat(db, on: day)
        }
    }

    /// Saves a day's skinfolds (mm, by site type such as "chest_mm") and the caliper body fat
    /// they give.
    public func saveSkinfolds(_ sites: [String: Double], on day: String) throws {
        try writer.write { db in
            for (type, v) in sites {
                try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, ?, ?, ?, 'user')",
                               arguments: [ULID.make(), type, day, v])
            }
            try Calories.updateCaliperBodyFat(db, on: day)
        }
    }

    /// Logs a body weight for a day (kg), replacing one the user logged that day.
    public func saveWeight(kg: Double, on day: String) throws {
        try writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, 'weight_kg', ?, ?, 'user')",
                           arguments: [ULID.make(), day, kg])
        }
    }
}
