import Foundation
import GRDB

/// Closer body fat (owner, Dec 16): one number a week from every way it was measured.
///
/// Tape (US Navy) and calipers (Jackson-Pollock) are each about ±3–4 points, and they miss in
/// different directions for different people. A scan (DEXA, Bod Pod, underwater weighing) is
/// close to the truth, so it sets each method's offset for this person: the scan minus that
/// method's reading within 2 weeks of it. Each later reading uses the latest scan before it;
/// readings before the first scan use the first scan.
///
/// Each calendar week (Monday to Sunday) combines each method's latest reading that week,
/// weighted by 1/margin² (a smart scale from Apple Health as a 2-week average, weighted low).
/// The week of a scan shows the scan.
public enum BodyFatMethod: String, CaseIterable, Sendable, Codable {
    case tape, calipers, scale
    /// Body fat logged as a number (by the assistant, or typed into Health by hand): no method known.
    case other

    /// How far one reading can be from the truth, in points, before a scan corrects it.
    public var margin: Double {
        switch self { case .tape: 4; case .calipers: 3.5; case .scale: 5; case .other: 4 }
    }

    /// After a scan corrects it, before adding the scan's own margin.
    public var correctedMargin: Double? {
        switch self { case .tape: 2.5; case .calipers: 2; case .scale: 3.5; case .other: nil }
    }

    /// The body_metric source a reading of this method is stored under.
    static func of(source: String) -> BodyFatMethod? {
        switch source {
        case "tape": .tape
        case "caliper": .calipers
        case "healthkit": .scale
        default: ScanKind(rawValue: source) == nil ? .other : nil
        }
    }
}

/// A body-fat scan, stored as body_fat_pct with the kind as its source.
public enum ScanKind: String, CaseIterable, Sendable, Codable {
    case dexa, bod_pod, underwater

    public var title: String {
        switch self { case .dexa: "DEXA"; case .bod_pod: "Bod Pod"; case .underwater: "Underwater" }
    }

    /// The scan's own margin against the truth.
    public var margin: Double { self == .dexa ? 1 : 2 }

    public static let sources: [String] = allCases.map(\.rawValue)
}

public struct BodyFatScan: Sendable, Equatable {
    public var date: String
    public var kind: ScanKind
    public var value: Double
    /// Scan minus the method's reading near it, by method: what the scan corrects.
    public var offsets: [BodyFatMethod: Double]
}

public struct BodyFatReading: Sendable, Equatable {
    public var method: BodyFatMethod
    /// The day measured (for the scale, the last day of its 2-week average).
    public var date: String
    public var measured: Double
    /// After the scan's offset; nil when no scan corrects this method.
    public var corrected: Double?
    /// The scan that corrected it.
    public var scan: BodyFatScan?
    public var margin: Double
    /// The scale's 2-week average is made of this many readings.
    public var count: Int = 1

    public var value: Double { corrected ?? measured }
}

public struct BodyFatWeek: Sendable, Equatable {
    /// The Monday.
    public var start: String
    public var estimate: Double
    public var margin: Double
    /// Each method's latest reading that week: tape, calipers, scale, other.
    public var readings: [BodyFatReading]
    /// The scan, when the week had one: it is the week's number.
    public var scan: BodyFatScan?
    /// Points between tape and calipers, when over `BodyFat.apartPoints`.
    public var apart: Double?

    /// Whether a scan corrected the readings behind the number.
    public var corrected: Bool { scan == nil && readings.contains { $0.corrected != nil } }
    /// The newest day that went into it.
    public var lastDate: String { ([scan?.date] + readings.map(\.date)).compactMap { $0 }.max() ?? start }
}

public struct BodyFat: Sendable, Equatable {
    /// Tape and calipers further apart than this (about twice their usual spread): a site is
    /// probably off.
    public static let apartPoints = 10.0
    /// Days from a scan to the readings it calibrates against.
    public static let calibrationDays = 14
    /// The scale's average spans this many days and needs `scaleReadings` of them.
    public static let scaleDays = 14
    public static let scaleReadings = 3
    /// From this many days the card asks for a new scan.
    public static let rescanDays = 365

    /// Oldest first.
    public var scans: [BodyFatScan]
    /// Newest first.
    public var weeks: [BodyFatWeek]

    public var latest: BodyFatWeek? { weeks.first }
    public var latestScan: BodyFatScan? { scans.last }

    /// The week holding `day`, or the newest before it; else the first one after (like
    /// Calories.latest: a reading a week later is still the best guess).
    public func week(onOrBefore day: String) -> BodyFatWeek? {
        weeks.first { $0.start <= day } ?? weeks.last
    }

    /// A reading's value once corrected, by the latest scan before `date` with an offset for
    /// the method, else the first such scan.
    public func correct(_ method: BodyFatMethod, measured: Double, on date: String) -> BodyFatReading {
        Self.correct(method, measured: measured, on: date, scans: scans)
    }

    // MARK: Building

    public init(rows: [BodyMetric]) {
        let fat = rows.filter { $0.type == "body_fat_pct" }
        let byMethod: [BodyFatMethod: [(date: String, value: Double)]] = Dictionary(grouping: fat.compactMap { r in
            BodyFatMethod.of(source: r.source).map { ($0, r.date, r.value) }
        }, by: \.0).mapValues { $0.map { (date: $0.1, value: $0.2) }.sorted { $0.date < $1.date } }
        let scale = byMethod[.scale] ?? []

        // Scans and what each corrects: each method's reading nearest the scan within 2 weeks
        // (the earlier one on a tie).
        var scans: [BodyFatScan] = fat.compactMap { r in
            ScanKind(rawValue: r.source).map { BodyFatScan(date: r.date, kind: $0, value: r.value, offsets: [:]) }
        }
        .sorted { ($0.date, $0.kind.rawValue) < ($1.date, $1.kind.rawValue) }
        for i in scans.indices {
            let s = scans[i]
            let day = CivilDay.number(s.date)
            for m in [BodyFatMethod.tape, .calipers] {
                let near = (byMethod[m] ?? []).filter { abs(CivilDay.number($0.date) - day) <= Self.calibrationDays }
                if let best = near.min(by: { (abs(CivilDay.number($0.date) - day), $0.date) < (abs(CivilDay.number($1.date) - day), $1.date) }) {
                    scans[i].offsets[m] = s.value - best.value
                }
            }
            let averages = scale.filter { abs(CivilDay.number($0.date) - day) <= Self.calibrationDays }
                .compactMap { Self.scaleAverage(scale, endingOn: $0.date) }
            if let best = averages.min(by: { (abs(CivilDay.number($0.date) - day), $0.date) < (abs(CivilDay.number($1.date) - day), $1.date) }) {
                scans[i].offsets[.scale] = s.value - best.value
            }
        }
        self.scans = scans

        // Weeks: each method's latest reading in the week.
        var weekly: [Int: [BodyFatMethod: (date: String, value: Double)]] = [:]
        for (m, list) in byMethod {
            for r in list { weekly[CivilDay.weekStart(CivilDay.number(r.date)), default: [:]][m] = r } // sorted: the latest stays
        }
        var scanWeeks: [Int: BodyFatScan] = [:]
        for s in scans { scanWeeks[CivilDay.weekStart(CivilDay.number(s.date))] = s } // oldest first: the latest stays
        var weeks: [BodyFatWeek] = []
        for start in Set(weekly.keys).union(scanWeeks.keys).sorted(by: >) {
            var readings: [BodyFatReading] = []
            for m in BodyFatMethod.allCases {
                guard let r = weekly[start]?[m] else { continue }
                if m == .scale {
                    guard let avg = Self.scaleAverage(scale, endingOn: r.date) else { continue }
                    var reading = Self.correct(.scale, measured: avg.value, on: r.date, scans: scans)
                    reading.count = avg.count
                    readings.append(reading)
                } else {
                    readings.append(Self.correct(m, measured: r.value, on: r.date, scans: scans))
                }
            }
            let apart: Double? = {
                guard let t = readings.first(where: { $0.method == .tape }), let c = readings.first(where: { $0.method == .calipers }) else { return nil }
                let d = abs(t.value - c.value)
                return d > Self.apartPoints ? d : nil
            }()
            if let s = scanWeeks[start] {
                weeks.append(BodyFatWeek(start: CivilDay.string(start), estimate: s.value, margin: s.kind.margin, readings: readings, scan: s, apart: apart))
            } else if !readings.isEmpty {
                let w = readings.map { 1 / ($0.margin * $0.margin) }
                let estimate = zip(readings, w).reduce(0) { $0 + $1.0.value * $1.1 } / w.reduce(0, +)
                weeks.append(BodyFatWeek(start: CivilDay.string(start), estimate: estimate, margin: 1 / w.reduce(0, +).squareRoot(),
                                         readings: readings, scan: nil, apart: apart))
            }
        }
        self.weeks = weeks
    }

    /// The scale's average of the 2 weeks ending on `day`, if it has enough readings.
    static func scaleAverage(_ scale: [(date: String, value: Double)], endingOn day: String) -> (date: String, value: Double, count: Int)? {
        let end = CivilDay.number(day)
        let window = scale.filter { let d = CivilDay.number($0.date); return d <= end && d > end - Self.scaleDays }
        guard window.count >= Self.scaleReadings else { return nil }
        return (day, window.map(\.value).reduce(0, +) / Double(window.count), window.count)
    }

    static func correct(_ method: BodyFatMethod, measured: Double, on date: String, scans: [BodyFatScan]) -> BodyFatReading {
        let usable = scans.filter { $0.offsets[method] != nil }
        guard let cm = method.correctedMargin, let scan = usable.last(where: { $0.date <= date }) ?? usable.first,
              let offset = scan.offsets[method] else {
            return BodyFatReading(method: method, date: date, measured: measured, corrected: nil, scan: nil, margin: method.margin)
        }
        return BodyFatReading(method: method, date: date, measured: measured, corrected: measured + offset, scan: scan,
                              margin: (cm * cm + scan.kind.margin * scan.kind.margin).squareRoot())
    }
}

extension AppDatabase {
    /// Body fat from everything stored.
    public func bodyFat() throws -> BodyFat {
        try writer.read { try BodyFat(rows: BodyMetric.filter(Column("type") == "body_fat_pct").fetchAll($0)) }
    }

    /// Logs a scan (body fat %) for a day, replacing that day's scan of the same kind. Editing
    /// one passes it as `replacing`: it goes (a moved date or a new kind too).
    public func saveScan(_ kind: ScanKind, value: Double, on day: String, replacing old: BodyDay? = nil) throws {
        try writer.write { db in
            if let old, ScanKind(rawValue: old.source) != nil {
                try BodyMetric.filter(Column("type") == "body_fat_pct" && Column("date") == old.date && Column("source") == old.source).deleteAll(db)
            }
            try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, 'body_fat_pct', ?, ?, ?)",
                           arguments: [ULID.make(), day, value, kind.rawValue])
        }
    }
}
