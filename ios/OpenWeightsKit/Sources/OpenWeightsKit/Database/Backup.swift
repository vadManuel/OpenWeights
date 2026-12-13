import Foundation
import GRDB

extension AppDatabase {
    /// Whether this app can open a database whose newest migration is `schema`.
    public static func knows(schema: String) -> Bool { schema.isEmpty || migrator.migrations.contains(schema) }
}

/// Whole-database backups: a copy of the SQLite file, so everything (history, gyms, plans,
/// programs, settings, the assistant connection) comes back exactly. Where the copy is
/// kept (iCloud) is the app's business.
public enum DatabaseBackup {
    public struct Summary: Codable, Sendable, Equatable {
        public var workouts: Int
        public var gyms: Int
        public var plans: Int
        /// The newest migration in the file: a backup from a newer app can't be opened here.
        public var schema: String
        public var lastWorkoutAt: Date?
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case newerApp
        case notABackup
        public var errorDescription: String? {
            switch self {
            case .newerApp: "This backup was made by a newer version of OpenWeights. Update the app, then restore."
            case .notABackup: "That file isn't an OpenWeights backup."
            }
        }
    }

    public static func summary(_ db: Database) throws -> Summary {
        Summary(workouts: try WorkoutSession.fetchCount(db),
                gyms: try Gym.filter(Column("archived_at") == nil).fetchCount(db),
                plans: try PlanRecord.fetchCount(db),
                schema: try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations").last ?? "",
                lastWorkoutAt: try Date.fetchOne(db, sql: "SELECT MAX(started_at) FROM session"))
    }

    public static func summary(_ app: AppDatabase) throws -> Summary {
        try app.writer.read { try summary($0) }
    }

    /// Writes a consistent copy of the database to `url` (replacing any file there).
    @discardableResult
    public static func write(_ app: AppDatabase, to url: URL) throws -> Summary {
        try? FileManager.default.removeItem(at: url)
        let copy = try DatabaseQueue(path: url.path)
        try app.writer.backup(to: copy)
        // The workout in progress belongs to this phone, not to the backup.
        try copy.write { db in
            try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [SettingKey.activeWorkout.rawValue])
            try Self.dropHealthData(db)
        }
        let s = try copy.read { try summary($0) }
        try copy.close()
        return s
    }

    /// Values read from Apple Health may not be stored in iCloud (App Store Review 5.1.3).
    /// They're read again after a restore. An import's times from Health are kept.
    static func dropHealthData(_ db: Database) throws {
        guard try db.tableExists("health_hidden") else { return }
        try db.execute(sql: "DELETE FROM session WHERE source = 'healthkit'")
        try db.execute(sql: "DELETE FROM body_metric WHERE source = 'healthkit'")
        try db.execute(sql: "DELETE FROM session_trash WHERE payload LIKE '%\"source\":\"healthkit\"%'")
        try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [SettingKey.healthRead.rawValue])
    }

    /// What a backup file holds, without changing anything.
    public static func inspect(_ url: URL) throws -> Summary {
        var config = Configuration()
        config.readonly = true
        let source: DatabaseQueue
        do { source = try DatabaseQueue(path: url.path, configuration: config) } catch { throw Failure.notABackup }
        defer { try? source.close() }
        return try source.read { db in
            guard try db.tableExists("grdb_migrations"), try db.tableExists("session") else { throw Failure.notABackup }
            let applied = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
            guard Set(applied).isSubset(of: AppDatabase.migrator.migrations) else { throw Failure.newerApp }
            return try summary(db)
        }
    }

    /// Replaces everything in `app` with the backup at `url`, then brings an older backup
    /// up to this app's schema. Throws before touching anything if the file can't be used.
    @discardableResult
    public static func restore(_ app: AppDatabase, from url: URL) throws -> Summary {
        _ = try inspect(url)
        let source = try DatabaseQueue(path: url.path)
        defer { try? source.close() }
        try source.backup(to: app.writer)
        try AppDatabase.migrator.migrate(app.writer)
        return try summary(app)
    }
}
