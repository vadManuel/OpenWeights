import Foundation
import GRDB

/// The on-device database: the source of truth for everything the user logs.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// The app's database file, in Application Support (backed up, never synced elsewhere).
    public static func onDisk(directory: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try AppDatabase(DatabasePool(path: directory.appending(path: "openweights.sqlite").path, configuration: config))
    }

    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try AppDatabase(DatabaseQueue(configuration: config))
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        #if DEBUG
        m.eraseDatabaseOnSchemaChange = true
        #endif

        m.registerMigration("v1") { db in
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .jsonText).notNull()
            }
            try db.create(table: "gym") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("items", .jsonText).notNull()
                t.column("weights", .jsonText)
                t.column("notes", .text)
                t.column("temporary_until", .text)
                t.column("updated_by", .text).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("archived_at", .datetime)
            }
            try db.create(table: "constraint_item") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("description", .text).notNull()
                t.column("muscles", .jsonText).notNull()
                t.column("exercise_ids", .jsonText).notNull()
                t.column("severity", .text)
                t.column("since", .text)
                t.column("until", .text)
            }
            try db.create(table: "custom_exercise") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("pattern", .text).notNull()
                t.column("measure", .text).notNull()
                t.column("primary_muscles", .jsonText).notNull()
                t.column("secondary_muscles", .jsonText).notNull()
                t.column("equipment", .jsonText).notNull()
                t.column("equipment_alternatives", .jsonText).notNull()
                t.column("instructions", .text).notNull()
                t.column("added_by", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(table: "session") { t in
                t.primaryKey("id", .text)
                t.column("started_at", .datetime).notNull()
                t.column("ended_at", .datetime)
                t.column("local_date", .text).notNull().indexed()
                t.column("name", .text)
                t.column("gym_id", .text)
                t.column("plan_id", .text)
                t.column("session_rpe", .double)
                t.column("notes", .text)
                t.column("source", .text).notNull()
                t.column("external_id", .text).unique()
            }
            try db.create(table: "session_exercise") { t in
                t.primaryKey("id", .text)
                t.column("session_id", .text).notNull().indexed().references("session", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("exercise_id", .text).notNull().indexed()
                t.column("substituted_for", .text)
                t.column("notes", .text)
            }
            try db.create(table: "set_log") { t in
                t.primaryKey("id", .text)
                t.column("session_exercise_id", .text).notNull().indexed().references("session_exercise", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("is_warmup", .boolean).notNull()
                t.column("load_kg", .double)
                t.column("reps", .integer)
                t.column("time_s", .integer)
                t.column("distance_m", .double)
                t.column("rpe", .double)
                t.column("completed_at", .datetime).notNull()
            }
            try db.create(table: "cardio_log") { t in
                t.primaryKey("id", .text)
                t.column("session_id", .text).notNull().indexed().references("session", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("modality", .text).notNull()
                t.column("indoor", .boolean)
                t.column("duration_s", .integer).notNull()
                t.column("distance_m", .double)
                t.column("avg_hr", .double)
                t.column("max_hr", .double)
                t.column("zone_minutes", .jsonText)
                t.column("elevation_gain_m", .double)
                t.column("avg_power_w", .double)
                t.column("rpe", .double)
                t.column("intervals", .text)
            }
            try db.create(table: "plan") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("source", .text).notNull()
                t.column("received_at", .datetime).notNull()
                t.column("status", .text).notNull().indexed()
                t.column("payload", .jsonText).notNull()
                t.column("completed_session_id", .text)
                t.column("completion_pct", .double)
                t.column("substitutions", .integer)
                t.column("feedback", .text)
            }
            try db.create(table: "note") { t in
                t.primaryKey("id", .text)
                t.column("date", .text).notNull().indexed()
                t.column("text", .text).notNull()
                t.column("tags", .jsonText).notNull()
            }
            try db.create(table: "body_metric") { t in
                t.primaryKey("id", .text)
                t.column("type", .text).notNull()
                t.column("date", .text).notNull()
                t.column("value", .double).notNull()
                t.column("source", .text).notNull()
                t.uniqueKey(["type", "date", "source"])
            }
            try db.create(table: "applied_item") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("applied_at", .datetime).notNull()
            }
        }
        m.registerMigration("v2: trip gyms") { db in
            try db.alter(table: "gym") { t in t.add(column: "temporary_from", .text) }
        }
        m.registerMigration("v3: paused time") { db in
            try db.alter(table: "session") { t in t.add(column: "paused_s", .integer) }
        }
        m.registerMigration("v4: recently deleted") { db in
            // Deleted workouts, and the version before an edit, kept 30 days to restore.
            // The whole session is stored as JSON so the live tables never hold deleted rows.
            try db.create(table: "session_trash") { t in
                t.primaryKey("id", .text)
                t.column("session_id", .text).notNull().indexed()
                t.column("reason", .text).notNull()          // deleted | edited
                t.column("deleted_at", .datetime).notNull()
                t.column("deleted_by", .text).notNull()      // user | assistant
                t.column("payload", .jsonText).notNull()
            }
        }
        m.registerMigration("v5: treadmill incline") { db in
            try db.alter(table: "cardio_log") { t in t.add(column: "incline_pct", .double) }
        }
        m.registerMigration("v6: exercise setup") { db in
            // Sled weight, pulley notch, attachment and seat note, per gym and exercise.
            try db.create(table: "exercise_setup") { t in
                t.column("gym_id", .text).notNull()
                t.column("exercise_id", .text).notNull()
                t.column("sled_kg", .double)
                t.column("pulley", .integer)
                t.column("attachment", .text)
                t.column("note", .text)
                t.column("updated_at", .datetime).notNull()
                t.primaryKey(["gym_id", "exercise_id"])
            }
        }
        m.registerMigration("v7: left out of trends, gym changes") { db in
            // A lift's workout the user left out of its trend, bests and suggested loads (a
            // typo, an off day). Its sets stay in the history.
            try db.create(table: "trend_exclusion") { t in
                t.column("session_id", .text).notNull()
                t.column("exercise_id", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.primaryKey(["session_id", "exercise_id"])
            }
            // A gym as it was before the assistant changed it, so the change can be undone.
            try db.create(table: "gym_change") { t in
                t.primaryKey("id", .text)
                t.column("gym_id", .text).notNull().indexed()
                t.column("applied_at", .datetime).notNull()
                t.column("before", .jsonText)                   // null: the assistant made the gym
                t.column("after", .jsonText).notNull()
                t.column("previous_default", .text)             // the default before, if this made it the default
                t.column("previous_days", .jsonText).notNull()  // weekday → gym id ("" for none) before, where it changed
                t.column("undone_at", .datetime)
            }
        }
        m.registerMigration("v8: apple health") { db in
            try db.alter(table: "session") { t in
                t.add(column: "health_id", .text)
                t.add(column: "health_source", .text)
            }
            try db.create(index: "session_on_health_id", on: "session", columns: ["health_id"])
            // Health workouts not to read again: deleted here (read from Health), or the copy
            // OpenWeights saved, removed from Health after its workout was deleted or changed.
            try db.create(table: "health_hidden") { t in
                t.primaryKey("id", .text)
                t.column("reason", .text).notNull()   // deleted | removed
                t.column("at", .datetime).notNull()
            }
        }
        m.registerMigration("v9: session start index") { db in
            // Matching Health workouts looks sessions up by start time, years of them at a time.
            try db.create(index: "session_on_started_at", on: "session", columns: ["started_at"])
        }
        // Foreign keys stay on (immediate) so deleting a session takes its cardio and sets with it:
        // with the default deferred checks, cascades don't run and the final check fails.
        m.registerMigration("v10: health workouts brought in twice", foreignKeyChecks: .immediate) { db in
            // Before the check at import, a ride saved by two apps came in twice.
            try HealthSync.removeDuplicates(db)
        }
        m.registerMigration("v11: resistance, climbing routes, two kinds of wall") { db in
            try db.alter(table: "cardio_log") { t in
                t.add(column: "resistance", .double)
                t.add(column: "climbs", .jsonText)
            }
            try db.alter(table: "gym") { t in t.add(column: "climbing", .jsonText) }
            // The one climbing wall became a bouldering wall and a rope wall: a gym that had it
            // gets both (untick the one it doesn't have).
            for row in try Row.fetchAll(db, sql: "SELECT id, items FROM gym") {
                let id: String = row["id"]
                guard let json: String = row["items"], var items = try? JSONDecoder().decode([String].self, from: Data(json.utf8)),
                      let k = items.firstIndex(of: "climbing_wall") else { continue }
                items.remove(at: k)
                let walls = ["bouldering_wall", "rope_wall"].filter { !items.contains($0) }
                items.insert(contentsOf: walls, at: min(k, items.count))
                let out = String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
                try db.execute(sql: "UPDATE gym SET items = ? WHERE id = ?", arguments: [out, id])
            }
        }
        m.registerMigration("v12: which machine, when a gym has two") { db in
            try db.alter(table: "exercise_setup") { t in t.add(column: "machine", .integer) }
        }
        m.registerMigration("v13: calories a watch measured") { db in
            try db.alter(table: "session") { t in
                t.add(column: "measured_kcal", .double)
                t.add(column: "measured_kcal_source", .text)
            }
        }
        return m
    }
}

// MARK: - Settings

extension AppDatabase {
    public func setting<T: Codable & Sendable>(_ key: SettingKey, as type: T.Type) throws -> T? {
        try writer.read { db in try Self.setting(db, key, as: type) }
    }

    public func setSetting<T: Codable & Sendable>(_ key: SettingKey, _ value: T) throws {
        try writer.write { db in try Self.setSetting(db, key, value) }
    }

    static func setting<T: Decodable>(_ db: Database, _ key: SettingKey, as: T.Type) throws -> T? {
        guard let json = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key.rawValue])
        else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// Saves a setting inside a write the caller already holds (an async write, off the main thread).
    public static func set<T: Encodable>(_ db: Database, _ key: SettingKey, _ value: T) throws { try setSetting(db, key, value) }

    static func setSetting<T: Encodable>(_ db: Database, _ key: SettingKey, _ value: T) throws {
        let json = String(decoding: try JSONEncoder.stable.encode(value), as: UTF8.self)
        try db.execute(sql: "INSERT OR REPLACE INTO setting (key, value) VALUES (?, ?)", arguments: [key.rawValue, json])
    }
}
