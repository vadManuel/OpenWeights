import Foundation

/// Formulas shared by the snapshot builder and the workout screens.
public enum TrainingMath {
    /// RPE-adjusted Epley: load × (1 + (reps + RIR) / 30), with RIR = 10 − RPE.
    /// Missing RPE counts as 9. Sets above 12 reps don't estimate a 1RM.
    public static func e1rm(load: Double, reps: Int, rpe: Double?) -> Double? {
        guard reps >= 1, reps <= 12, load > 0 else { return nil }
        let rir = 10 - min(max(rpe ?? 9, 5), 10)
        return load * (1 + (Double(reps) + rir) / 30)
    }

    /// Inverse of e1rm: the load that should feel like `rpe` for `reps`.
    public static func load(forE1rm e1rm: Double, reps: Int, rpe: Double) -> Double {
        e1rm / (1 + (Double(reps) + (10 - rpe)) / 30)
    }

    /// Compact numbers: 100, 102.5, 52.5 (no trailing .0).
    public static func number(_ v: Double, places: Int = 1) -> String {
        let p = pow(10, Double(places))
        let r = (v * p).rounded() / p
        return r == r.rounded() ? String(Int(r)) : String(format: "%.\(places)f", r)
    }

    /// Round to the nearest 0.5 in the user's unit for display.
    public static func roundedLoad(_ v: Double) -> Double { (v * 2).rounded() / 2 }

    /// How one logged set was measured: a set with seconds and no reps was a hold.
    public static func measure(of base: Measure, reps: Int?, timeS: Int?) -> Measure {
        !base.isTimed && reps == nil && timeS != nil ? base.asHold : base
    }

    /// Set strings from docs/snapshot-schema.md ("100x5@8", "+20x6@8", "12@9", "45s", "20x45s", "70x40").
    public static func setString(measure base: Measure, load: Double?, reps: Int?, timeS: Int?, distanceM: Double?, rpe: Double?) -> String {
        let at = rpe.map { "@\(number($0))" } ?? ""
        let measure = Self.measure(of: base, reps: reps, timeS: timeS)
        switch measure {
        case .loadReps:
            return "\(number(roundedLoad(load ?? 0)))x\(reps ?? 0)\(at)"
        case .bodyweight:
            guard let l = load, abs(l) >= 0.25 else { return "\(reps ?? 0)\(at)" }
            return "\(l > 0 ? "+" : "-")\(number(roundedLoad(abs(l))))x\(reps ?? 0)\(at)"
        case .reps:
            return "\(reps ?? 0)\(at)"
        case .time:
            return "\(timeS ?? 0)s\(at)"
        case .loadTime:
            guard let l = load, abs(l) >= 0.25 else { return "\(timeS ?? 0)s\(at)" }
            return "\(number(roundedLoad(l)))x\(timeS ?? 0)s\(at)"
        case .loadDistance:
            return "\(number(roundedLoad(load ?? 0)))x\(number(distanceM ?? 0, places: 0))"
        }
    }

    /// "8:45/mi", "2:05/500m", "1:55/100yd".
    public static func pace(seconds: Double, per unit: String) -> String {
        let s = Int(seconds.rounded())
        return "\(s / 60):\(String(format: "%02d", s % 60))/\(unit)"
    }

    /// RPE inferred from average heart-rate zone, for imported workouts without one.
    public static func rpe(avgHr: Double, zones: [Double]) -> Double {
        let zone = zones.lastIndex(where: { avgHr >= $0 }).map { $0 + 1 } ?? 1
        return [3, 4, 6, 8, 9][zone - 1]
    }

    /// Tanaka: 208 − 0.7 × age.
    public static func estimatedMaxHr(age: Int) -> Double { (208 - 0.7 * Double(age)).rounded() }
}

/// Dates as the user sees them, in their time zone.
public struct LocalCalendar: Sendable {
    public let timeZone: TimeZone
    let calendar: Calendar
    let dayFormatter: DateFormatter

    public init(timeZone: TimeZone) {
        self.timeZone = timeZone
        var c = Calendar(identifier: .iso8601)
        c.timeZone = timeZone
        c.firstWeekday = 2 // Monday
        calendar = c
        let f = DateFormatter()
        f.calendar = c; f.timeZone = timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        dayFormatter = f
    }

    public func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    public func date(_ day: String) -> Date? { dayFormatter.date(from: day) }

    public func adding(days: Int, to day: String) -> String {
        guard let d = date(day), let r = calendar.date(byAdding: .day, value: days, to: d) else { return day }
        return self.day(r)
    }

    /// Whole days from one day to another (negative if `b` is earlier).
    public func days(from a: String, to b: String) -> Int {
        guard let x = date(a), let y = date(b) else { return 0 }
        return calendar.dateComponents([.day], from: x, to: y).day ?? 0
    }

    /// Monday of the week containing `day`.
    public func weekStart(_ day: String) -> String {
        guard let d = date(day) else { return day }
        let weekday = calendar.component(.weekday, from: d) // 1 = Sunday
        return adding(days: -((weekday + 5) % 7), to: day)
    }

    public func weekdayKey(_ day: String) -> String {
        guard let d = date(day) else { return "mon" }
        return ["sun", "mon", "tue", "wed", "thu", "fri", "sat"][calendar.component(.weekday, from: d) - 1]
    }

    /// ISO 8601 with the user's UTC offset: "2026-12-09T18:42:10-06:00".
    public func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}
