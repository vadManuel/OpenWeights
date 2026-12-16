import Foundation
import GRDB

/// You › Body: weight, tape and calipers as day-by-day histories you can add to, change and
/// delete (owner, Dec 16). The same rules serve the assistant's tools (Sync/Manage.swift).
public enum BodyKind: String, CaseIterable, Sendable {
    case weight, tape, calipers
    /// A DEXA, Bod Pod or underwater scan: body fat stored with the kind as its source.
    case scan

    /// The stored types this kind is made of.
    public var types: [String] {
        switch self {
        case .weight: ["weight_kg"]
        case .tape: ["neck_cm", "waist_cm", "hips_cm"]
        case .calipers: ["chest_mm", "midaxillary_mm", "triceps_mm", "subscapular_mm", "abdomen_mm", "suprailiac_mm", "thigh_mm"]
        case .scan: ["body_fat_pct"]
        }
    }

    /// Whether a stored value with this source belongs to this kind (a scan's body fat, not a
    /// tape or caliper estimate).
    public func holds(source: String) -> Bool {
        self == .scan ? ScanKind.sources.contains(source) : true
    }

    /// The body-fat estimate a day of this kind makes, by its source.
    public var bodyFatSource: String? {
        switch self { case .weight, .scan: nil; case .tape: "tape"; case .calipers: "caliper" }
    }
}

/// One day of one kind from one source: a weight, a day's tape, a day's caliper sites.
public struct BodyDay: Identifiable, Sendable, Equatable {
    public var date: String
    public var source: String
    /// Value by type (kg, cm, mm).
    public var values: [String: Double]
    /// That day's estimate from these values (tape or calipers), if it could be worked out.
    public var bodyFat: Double?
    public init(date: String, source: String, values: [String: Double], bodyFat: Double? = nil) {
        self.date = date; self.source = source; self.values = values; self.bodyFat = bodyFat
    }
    public var id: String { "\(date)|\(source)" }
    /// From Apple Health: changed in Health, not here.
    public var fromHealth: Bool { source == "healthkit" }
}

extension Calories {
    /// Works out a day's tape and caliper body fat again from what's stored (after a change or
    /// a deletion): each estimate is removed, then made again if its inputs are still there.
    public static func recomputeBodyFat(_ db: Database, on day: String) throws {
        try db.execute(sql: "DELETE FROM body_metric WHERE type = 'body_fat_pct' AND source IN ('tape', 'caliper') AND date = ?", arguments: [day])
        if try BodyMetric.filter(Column("date") == day && ["neck_cm", "waist_cm", "hips_cm"].contains(Column("type"))).fetchCount(db) > 0 {
            try updateTapeBodyFat(db, on: day)
        }
        try updateCaliperBodyFat(db, on: day)
    }
}

extension AppDatabase {
    /// A kind's days, newest first.
    public func bodyDays(_ kind: BodyKind) throws -> [BodyDay] {
        try writer.read { db in
            let rows = try BodyMetric.filter(kind.types.contains(Column("type"))).fetchAll(db).filter { kind.holds(source: $0.source) }
            let fat = try kind.bodyFatSource.map { src in
                Dictionary(try BodyMetric.filter(Column("type") == "body_fat_pct" && Column("source") == src).fetchAll(db).map { ($0.date, $0.value) },
                           uniquingKeysWith: { a, _ in a })
            } ?? [:]
            return Dictionary(grouping: rows) { "\($0.date)|\($0.source)" }.values.compactMap { group -> BodyDay? in
                guard let first = group.first else { return nil }
                return BodyDay(date: first.date, source: first.source,
                               values: Dictionary(group.map { ($0.type, $0.value) }, uniquingKeysWith: { a, _ in a }),
                               bodyFat: fat[first.date])
            }
            .sorted { ($0.date, $0.source) > ($1.date, $1.source) }
        }
    }

    /// Saves a day of `kind`: `values` (by type) on `day`, as the user's. Editing an entry
    /// passes it as `replacing`: its values go (a moved date too), and only the types given
    /// are written, so a day's other sites stay. Body fat is worked out again for both days.
    public func saveBodyDay(_ kind: BodyKind, values: [String: Double], on day: String, replacing old: BodyDay? = nil) throws {
        try writer.write { db in
            if let old, !old.fromHealth {
                try BodyMetric.filter(kind.types.contains(Column("type")) && Column("date") == old.date && Column("source") == old.source).deleteAll(db)
            }
            for (type, v) in values where kind.types.contains(type) {
                // One value per site and day: the user's replaces the assistant's (Health stays apart).
                try BodyMetric.filter(Column("type") == type && Column("date") == day && Column("source") != "healthkit").deleteAll(db)
                try db.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, ?, ?, ?, 'user')",
                               arguments: [ULID.make(), type, day, v])
            }
            if kind == .tape || kind == .calipers {
                try Calories.recomputeBodyFat(db, on: day)
                if let old, old.date != day { try Calories.recomputeBodyFat(db, on: old.date) }
            }
        }
    }

    /// Deletes a day of `kind` (not one from Apple Health) and returns what it removed, for Undo.
    @discardableResult
    public func deleteBodyDay(_ kind: BodyKind, _ entry: BodyDay) throws -> [BodyMetric] {
        guard !entry.fromHealth else { return [] }
        return try writer.write { db in
            let filter = BodyMetric.filter(kind.types.contains(Column("type")) && Column("date") == entry.date && Column("source") == entry.source)
            let rows = try filter.fetchAll(db)
            try filter.deleteAll(db)
            if kind == .tape || kind == .calipers { try Calories.recomputeBodyFat(db, on: entry.date) }
            return rows
        }
    }

    /// Undo for `deleteBodyDay`.
    public func restoreBody(_ rows: [BodyMetric]) throws {
        try writer.write { db in
            for r in rows { try r.insert(db, onConflict: .replace) }
            for day in Set(rows.map(\.date)) where rows.contains(where: { $0.type.hasSuffix("_cm") || $0.type.hasSuffix("_mm") }) {
                try Calories.recomputeBodyFat(db, on: day)
            }
        }
    }

    /// Whether `day` already has a value of `kind` from the user or the assistant (a move
    /// onto it replaces those sites).
    public func hasBodyDay(_ kind: BodyKind, on day: String, except old: BodyDay? = nil) throws -> [String: Double] {
        try writer.read { db in
            let rows = try BodyMetric.filter(kind.types.contains(Column("type")) && Column("date") == day && Column("source") != "healthkit").fetchAll(db)
                .filter { kind.holds(source: $0.source) && (old == nil || !($0.date == old!.date && $0.source == old!.source)) }
            return Dictionary(rows.map { ($0.type, $0.value) }, uniquingKeysWith: { a, _ in a })
        }
    }
}
