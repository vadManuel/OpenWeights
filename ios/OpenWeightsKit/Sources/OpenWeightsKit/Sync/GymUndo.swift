import Foundation
import GRDB

/// A gym change the assistant made, kept so the user can undo it (and redo the undo).
/// Only the latest assistant change to a gym can be undone, and only while the gym is still
/// as that change left it: once the user edits the gym, the change is theirs to keep.
public struct GymChangeRecord: AppRecord, Equatable {
    public static let databaseTableName = "gym_change"
    public var id: String
    public var gymId: String
    public var appliedAt: Date
    /// The gym before; nil when the assistant made it.
    public var before: Gym?
    public var after: Gym
    /// The default gym before, when this change made this gym the default.
    public var previousDefault: String?
    /// Weekday → gym id before ("" for none), for the days this change moved.
    public var previousDays: [String: String]
    public var undoneAt: Date?

    public init(id: String = ULID.make(), gymId: String, appliedAt: Date, before: Gym?, after: Gym,
                previousDefault: String? = nil, previousDays: [String: String] = [:], undoneAt: Date? = nil) {
        self.id = id; self.gymId = gymId; self.appliedAt = appliedAt; self.before = before; self.after = after
        self.previousDefault = previousDefault; self.previousDays = previousDays; self.undoneAt = undoneAt
    }

    /// What the change left on the days it moved: this gym, or nothing when it removed the gym.
    var dayAfter: String? { after.archivedAt == nil ? gymId : nil }

    /// What changed, in a sentence or two: "Added pull-up bar. Dumbbells now go to 70 lb (were 50)."
    public func summary(units: Units, catalog: Catalog = .shared) -> String {
        guard let before else { return "Added this gym." }
        func label(_ id: String) -> String {
            let l = catalog.vocab.equipment.first { $0.id == id }?.shortLabel ?? id.replacingOccurrences(of: "_", with: " ")
            return l.lowercased()
        }
        func list(_ ids: [String]) -> String {
            let names = ids.map(label)
            return names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
        let unit = units.load.rawValue
        var parts: [String] = []
        if after.archivedAt != nil, before.archivedAt == nil { return "Removed this gym." }
        if before.name != after.name { parts.append("Renamed from \(before.name).") }
        let added = after.items.filter { !before.items.contains($0) }
        let removed = before.items.filter { !after.items.contains($0) }
        if !added.isEmpty { parts.append("Added \(list(added)).") }
        if !removed.isEmpty { parts.append("Removed \(list(removed)).") }
        let top = { (w: AvailableWeights?) in w?.dumbbells?.available.max() }
        if let a = top(after.weights), let b = top(before.weights), a != b {
            parts.append("Dumbbells now go to \(TrainingMath.number(a)) \(unit) (were \(TrainingMath.number(b))).")
        } else if before.weights != after.weights {
            parts.append("Changed the weights.")
        }
        if before.temporaryFrom != after.temporaryFrom || before.temporaryUntil != after.temporaryUntil {
            parts.append(after.temporaryFrom == nil ? "No longer a trip gym." : "Set the trip dates.")
        }
        if previousDefault != nil { parts.append("Made it the default gym.") }
        if !previousDays.isEmpty, dayAfter != nil {
            let days = AppDatabase.weekdayOrder.filter { previousDays[$0] != nil }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            parts.append("Train here on \(days.joined(separator: ", ")).")
        }
        if before.notes != after.notes, parts.isEmpty { parts.append("Changed the notes.") }
        return parts.isEmpty ? "No visible change." : parts.joined(separator: " ")
    }
}

extension AppDatabase {
    static let weekdayOrder = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    /// The change the gym's screen can offer to undo or redo: the latest assistant change,
    /// while the gym is as that change (or its undo) left it.
    public func undoableGymChange(gymId: String) throws -> GymChangeRecord? {
        try writer.read { db in
            guard let change = try GymChangeRecord.filter(Column("gym_id") == gymId).order(Column("applied_at").desc).fetchOne(db),
                  let gym = try Gym.fetchOne(db, key: gymId) ?? (change.before == nil ? change.after : nil)
            else { return nil }
            let expected = change.undoneAt == nil ? change.after : (change.before ?? change.after)
            return Self.sameContents(gym, expected) ? change : nil
        }
    }

    /// Assistant gym changes applied at or after `since`, not undone: for the toast after a sync.
    public func gymChanges(since: Date) throws -> [GymChangeRecord] {
        try writer.read { db in
            try GymChangeRecord.filter(Column("applied_at") >= since && Column("undone_at") == nil).order(Column("applied_at")).fetchAll(db)
        }
    }

    /// Puts the gym back as it was before the change (undo), or as the change left it (redo).
    public func setGymChangeUndone(_ undone: Bool, id: String, now: Date = .now) throws {
        try writer.write { db in
            guard var change = try GymChangeRecord.fetchOne(db, key: id) else { return }
            var settings = try AppDatabase.setting(db, .gymSettings, as: GymSettings.self)
            if undone {
                if var before = change.before {
                    before.updatedAt = now
                    try before.save(db)
                } else {
                    // The assistant made it: archive it rather than delete, so plans pointing at it still resolve.
                    var made = change.after
                    made.archivedAt = now
                    made.updatedAt = now
                    try made.save(db)
                }
                if var s = settings {
                    if let old = change.previousDefault, !old.isEmpty, s.default_gym_id == change.gymId { s.default_gym_id = old }
                    for (day, old) in change.previousDays where s.by_day[day] == change.dayAfter {
                        s.by_day[day] = old.isEmpty ? nil : old
                    }
                    if change.before == nil { s.by_day = s.by_day.filter { $0.value != change.gymId } }
                    settings = s
                }
                change.undoneAt = now
            } else {
                var after = change.after
                after.updatedAt = now
                try after.save(db)
                if var s = settings {
                    if change.previousDefault != nil { s.default_gym_id = change.gymId }
                    for day in change.previousDays.keys { s.by_day[day] = change.dayAfter }
                    settings = s
                }
                change.undoneAt = nil
            }
            if let settings { try AppDatabase.setSetting(db, .gymSettings, settings) }
            try change.update(db)
        }
    }

    /// Gyms compared without who changed them or when.
    static func sameContents(_ a: Gym, _ b: Gym) -> Bool {
        var a = a, b = b
        a.updatedAt = b.updatedAt; a.updatedBy = b.updatedBy
        return a == b
    }
}
