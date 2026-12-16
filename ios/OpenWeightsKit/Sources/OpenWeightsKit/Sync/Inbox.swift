import Compression
import Foundation
import GRDB

/// A gym change from the assistant (docs/plan-schema.md → Gyms). Mirrors `GymChange` in
/// server/src/plan.ts, and `apply` mirrors server/src/gyms.ts so both sides agree.
public struct GymChange: Codable, Sendable, Equatable {
    public var id: String?
    public var preset: String?
    public var name: String?
    public var items: [String]?
    public var add_items: [String]?
    public var remove_items: [String]?
    public var weights: AvailableWeights?
    public var notes: String?
    public var temporary_from: String?
    public var temporary_until: String?
    public var make_default: Bool?
    public var set_days: [String]?
    public var archive: Bool?
    public init() {}
}

/// Everything the assistant can send the phone, via the outbox or an import link.
public struct InboxItem: Sendable {
    public enum Kind: Sendable {
        case plan(id: String, payload: JSONValue)
        case program(id: String, payload: JSONValue)
        case gym(gymId: String, created: Bool, change: GymChange)
        case cancel(planId: String)
        case history(id: String, payload: HistoryImport)
        case workoutDelete(sessionIds: [String])
        case workoutUpdate(sessionId: String, changes: WorkoutChanges)
        case workoutRestore(sessionIds: [String])
        case settings(SettingsChange)
        case constraint(ConstraintChange)
        case note(NoteChange)
        case bodyMetrics(BodyMetricsChange)
        case bodyMetricsDelete(BodyMetricsDelete)
        case bodyMetricsUpdate(BodyMetricsUpdate)
        case programResponse(programId: String, accept: Bool)
    }
    public var id: String // outbox item id, or a generated one for imports
    public var kind: Kind
    public init(id: String, kind: Kind) { self.id = id; self.kind = kind }
}

public enum InboxError: Error, Equatable {
    case gym(String)
    case badImportLink
}

public struct InboxApplier: Sendable {
    public var catalog: Catalog = .shared
    public init() {}

    /// Applies items in order inside one transaction. Already-applied ids are skipped.
    /// Returns the ids handled (applied now or before), which are safe to acknowledge.
    @discardableResult
    public func apply(_ items: [InboxItem], source: String, to db: AppDatabase, now: Date = .now) throws -> [String] {
        try db.writer.write { db in
            var handled: [String] = []
            for item in items {
                if try AppliedItem.exists(db, key: item.id) { handled.append(item.id); continue }
                try apply(item, source: source, db, now: now)
                try AppliedItem(id: item.id, kind: "\(item.kind)".components(separatedBy: "(").first ?? "item", appliedAt: now).insert(db)
                handled.append(item.id)
            }
            // A replaced or cancelled plan can leave its custom exercises unused.
            if !items.isEmpty { try CustomExercise.pruneUnused(db) }
            return handled
        }
    }

    /// Saves the custom exercises of live plans and programs received before the app kept them
    /// (they showed as "custom:…" ids), then drops the ones nothing uses any more. Idempotent:
    /// existing ids are left alone. Replaced, finished and cancelled plans don't bring theirs back.
    public static func backfillCustomExercises(_ writer: any DatabaseWriter, now: Date = .now) throws {
        try writer.write { db in
            for plan in try PlanRecord.filter(CustomExercise.livePlanStatuses.contains(Column("status"))).fetchAll(db) {
                let key = plan.kind == "program" ? "program" : "plan"
                let list = plan.payload[key]?["new_exercises"].flatMap { try? $0.decoded([NewExercise].self) } ?? []
                if !list.isEmpty { try NewExercise.save(list, db, now: now) }
            }
            try CustomExercise.pruneUnused(db)
        }
    }

    func apply(_ item: InboxItem, source: String, _ db: Database, now: Date) throws {
        switch item.kind {
        case let .plan(id, payload):
            try PlanRecord(id: id, kind: "plan", source: source, receivedAt: now, status: "inbox", payload: payload).save(db)
            try NewExercise.save(payload["plan"]?["new_exercises"].flatMap { try? $0.decoded([NewExercise].self) } ?? [], db, now: now)
            if case .array(let ids) = payload["plan"]?["supersedes"] ?? .null {
                for case .string(let old) in ids {
                    try db.execute(sql: "UPDATE plan SET status = 'replaced' WHERE id = ? AND status IN ('inbox', 'scheduled')", arguments: [old])
                }
            }
        case let .program(id, payload):
            // Programs from now on run in Monday-to-Sunday weeks (ProgramPlan.calendar_weeks).
            var payload = payload
            if case .object(var root) = payload, case .object(var program)? = root["program"] {
                program["calendar_weeks"] = .bool(true)
                root["program"] = .object(program)
                payload = .object(root)
            }
            try PlanRecord(id: id, kind: "program", source: source, receivedAt: now, status: "inbox", payload: payload).save(db)
            try NewExercise.save(payload["program"]?["new_exercises"].flatMap { try? $0.decoded([NewExercise].self) } ?? [], db, now: now)
        case let .gym(gymId, created, change):
            try applyGym(change, gymId: gymId, created: created, db, now: now)
        case let .cancel(planId):
            try db.execute(sql: "UPDATE plan SET status = 'cancelled' WHERE id = ? AND status IN ('inbox', 'scheduled')", arguments: [planId])
        case let .history(_, history):
            try history.apply(db, timeZone: .current, now: now)
        case let .workoutDelete(ids): try applyWorkoutDelete(ids, db, now: now)
        case let .workoutUpdate(id, changes): try applyWorkoutUpdate(id, changes, db, now: now)
        case let .workoutRestore(ids): try applyWorkoutRestore(ids, db, now: now)
        case let .settings(change): try applySettings(change, db)
        case let .constraint(change): try applyConstraint(change, db)
        case let .note(change): try applyNote(change, db)
        case let .bodyMetrics(change): try applyBodyMetrics(change, db)
        case let .bodyMetricsDelete(change): try applyBodyMetricsDelete(change, db)
        case let .bodyMetricsUpdate(change): try applyBodyMetricsUpdate(change, db)
        case let .programResponse(id, accept): try applyProgramResponse(id, accept: accept, db)
        }
    }

    func applyGym(_ change: GymChange, gymId: String, created: Bool, _ db: Database, now: Date) throws {
        let units = try AppDatabase.setting(db, .units, as: Units.self) ?? .metric
        var settings = try AppDatabase.setting(db, .gymSettings, as: GymSettings.self)
        var gym: Gym
        let before = try Gym.fetchOne(db, key: gymId)
        let settingsBefore = settings
        if let existing = before {
            gym = existing
            if let name = change.name { gym.name = name }
        } else {
            guard created, let name = change.name else { throw InboxError.gym("unknown gym \(gymId)") }
            gym = Gym(id: gymId, name: name, items: [])
            if let preset = change.preset {
                guard let p = catalog.presets.first(where: { $0.id == preset }) else { throw InboxError.gym("unknown preset \(preset)") }
                gym.items = p.items
                gym.notes = p.notes
                gym.weights = p.default_weights?[units.load.rawValue]
            }
        }
        if let items = change.items { gym.items = Array(NSOrderedSet(array: items)) as! [String] }
        if let add = change.add_items { gym.items += add.filter { !gym.items.contains($0) } }
        if let remove = change.remove_items { gym.items.removeAll { remove.contains($0) } }
        if let w = change.weights { gym.weights = Self.merge(gym.weights, w) }
        if let notes = change.notes { gym.notes = notes }
        if let from = change.temporary_from { gym.temporaryFrom = from }
        if let until = change.temporary_until { gym.temporaryUntil = until }
        gym.updatedBy = "assistant"
        gym.updatedAt = now

        if settings == nil { settings = GymSettings(default_gym_id: gym.id, by_day: [:]) }
        if change.make_default == true { settings!.default_gym_id = gym.id }
        for day in change.set_days ?? [] { settings!.by_day[day] = gym.id }
        if change.archive == true {
            guard settings!.default_gym_id != gym.id else { throw InboxError.gym("can't archive the default gym") }
            gym.archivedAt = now
            settings!.by_day = settings!.by_day.filter { $0.value != gym.id }
        }
        try gym.save(db)
        try AppDatabase.setSetting(db, .gymSettings, settings!)

        // Keep what it was, so the user can undo it.
        var days: [String: String] = [:]
        for (day, id) in settingsBefore?.by_day ?? [:] where settings!.by_day[day] != id { days[day] = id }
        for (day, id) in settings!.by_day where id == gym.id && settingsBefore?.by_day[day] != id { days[day] = settingsBefore?.by_day[day] ?? "" }
        let oldDefault = settingsBefore?.default_gym_id
        try GymChangeRecord(gymId: gym.id, appliedAt: now, before: before, after: gym,
                            previousDefault: oldDefault != settings!.default_gym_id ? (oldDefault ?? "") : nil,
                            previousDays: days).insert(db)
    }

    static func merge(_ a: AvailableWeights?, _ b: AvailableWeights) -> AvailableWeights {
        var out = a ?? AvailableWeights()
        if let v = b.dumbbells { out.dumbbells = v }
        if let v = b.kettlebells { out.kettlebells = v }
        if let v = b.barbell { out.barbell = v }
        if let v = b.plates { out.plates = v }
        if let v = b.machine_step { out.machine_step = v }
        if let v = b.machine_max { out.machine_max = v }
        if let v = b.ez_bar { out.ez_bar = v }
        if let v = b.trap_bar { out.trap_bar = v }
        if let v = b.smith_bar { out.smith_bar = v }
        if let v = b.machines { out.machines = (out.machines ?? [:]).merging(v) { $1 } }
        return out
    }
}

// MARK: - Import links

/// `https://<domain>/import#v1.<base64url(deflate-raw(JSON))>`, made by `prepare_import`.
public enum ImportLink {
    public struct Payload: Decodable, Sendable {
        public var created_at: String?
        public var gyms: [GymChange]?
        public var plan: JSONValue?
        public var program: JSONValue?
    }

    public static func decode(_ url: URL) throws -> Payload {
        guard let fragment = url.fragment, fragment.hasPrefix("v1."),
              let compressed = Base64URL.decode(String(fragment.dropFirst(3))),
              let json = inflate(compressed)
        else { throw InboxError.badImportLink }
        return try JSONDecoder().decode(Payload.self, from: json)
    }

    /// Turns a decoded link into inbox items. "new:" gym ids become real ids, and plan
    /// sessions that referred to them are rewritten to match.
    public static func items(_ p: Payload, now: Date = .now) -> [InboxItem] {
        var items: [InboxItem] = []
        var idMap: [String: String] = [:]
        for change in p.gyms ?? [] {
            var c = change
            let isNew = c.id == nil || c.id!.hasPrefix("new:")
            let gymId = isNew ? ULID.make(now) : c.id!
            if let old = c.id, isNew { idMap[old] = gymId }
            c.id = isNew ? nil : gymId
            items.append(.init(id: ULID.make(now), kind: .gym(gymId: gymId, created: isNew, change: c)))
        }
        if var plan = p.plan {
            plan = rewriteGymIds(plan, idMap)
            let id = ULID.make(now)
            items.append(.init(id: ULID.make(now), kind: .plan(id: id, payload: .object(["plan_id": .string(id), "plan": plan]))))
        }
        if var program = p.program {
            program = rewriteGymIds(program, idMap)
            let id = ULID.make(now)
            items.append(.init(id: ULID.make(now), kind: .program(id: id, payload: .object(["program_id": .string(id), "program": program]))))
        }
        return items
    }

    static func rewriteGymIds(_ v: JSONValue, _ map: [String: String]) -> JSONValue {
        switch v {
        case .object(var o):
            if case .string(let id) = o["gym_id"] ?? .null, let new = map[id] { o["gym_id"] = .string(new) }
            return .object(o.mapValues { rewriteGymIds($0, map) })
        case .array(let a): return .array(a.map { rewriteGymIds($0, map) })
        default: return v
        }
    }

    /// Raw DEFLATE (RFC 1951), which is what Apple's COMPRESSION_ZLIB decodes.
    static func inflate(_ data: Data, limit: Int = 1 << 20) -> Data? {
        var out = Data(count: limit)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, limit,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < limit else { return nil }
        return out.prefix(n)
    }
}

extension CustomExercise {
    /// Plan states that can still become a workout.
    static let livePlanStatuses = ["inbox", "scheduled", "active"]

    /// Deletes the custom exercises nothing uses any more: no live plan or program, no workout
    /// in history or Recently deleted, no constraint and not the workout in progress. They'd
    /// otherwise stay in the snapshot and come up in the assistant's exercise search.
    @discardableResult
    public static func pruneUnused(_ db: Database) throws -> [String] {
        let ids = try String.fetchAll(db, sql: "SELECT id FROM custom_exercise")
        guard !ids.isEmpty else { return [] }
        let logged = Set(try String.fetchAll(db, sql: """
            SELECT exercise_id FROM session_exercise WHERE exercise_id LIKE 'custom:%'
            UNION SELECT substituted_for FROM session_exercise WHERE substituted_for LIKE 'custom:%'
            """))
        let live = livePlanStatuses.map { "'\($0)'" }.joined(separator: ", ")
        // Ids are custom:[a-z0-9_]+, so a quoted match in the stored JSON is exact.
        let documents = try String.fetchAll(db, sql: """
            SELECT payload FROM plan WHERE status IN (\(live))
            UNION ALL SELECT payload FROM session_trash
            UNION ALL SELECT exercise_ids FROM constraint_item
            UNION ALL SELECT value FROM setting WHERE key = ?
            """, arguments: [SettingKey.activeWorkout.rawValue])
        let unused = ids.filter { id in !logged.contains(id) && !documents.contains { $0.contains("\"\(id)\"") } }
        for id in unused { try CustomExercise.deleteOne(db, key: id) }
        return unused
    }
}
