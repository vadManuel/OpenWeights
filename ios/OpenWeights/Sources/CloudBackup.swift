import CloudKit
import Foundation
import Observation
import OpenWeightsKit
import UIKit

/// Whole-database backups in the user's private iCloud (CloudKit private database).
///
/// Each backup is a `Backup` record holding the SQLite copy as an asset. Records are found
/// by name through one `BackupIndex` record, so nothing depends on CloudKit query indexes.
/// Kept: the 7 newest, plus the one with the most workouts, so starting fresh on a new
/// phone can never push the real history out.
@MainActor @Observable
final class CloudBackup {
    struct Entry: Codable, Identifiable, Equatable {
        var id: String // record name
        var date: Date
        var device: String
        var appVersion: String
        var bytes: Int
        var summary: DatabaseBackup.Summary
    }

    enum Status: Equatable {
        /// This build has no iCloud entitlement.
        case unavailable
        case unknown, signedOut, never, backingUp, restoring
        case done(Date)
        case failed(String)
    }

    static let containerId = "iCloud.app.openweights.ios"
    /// Touching CloudKit without the entitlement crashes, so a build without it says so here.
    static let configured = (Bundle.main.object(forInfoDictionaryKey: "OpenWeightsCloudBackup") as? String) != "NO"
    static let keep = 7

    private(set) var status: Status = .unknown
    private(set) var latest: Entry?
    var enabled = UserDefaults.standard.object(forKey: "backup.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "backup.enabled") }
    }

    @ObservationIgnored private var running = false
    @ObservationIgnored private lazy var container = CKContainer(identifier: Self.containerId)
    private var database: CKDatabase { container.privateCloudDatabase }
    private let indexID = CKRecord.ID(recordName: "backup-index")

    /// This install, so two phones backing up the same day don't overwrite each other.
    private var installId: String {
        if let id = UserDefaults.standard.string(forKey: "backup.installId") { return id }
        let id = UUID().uuidString.prefix(8).lowercased()
        UserDefaults.standard.set(String(id), forKey: "backup.installId")
        return String(id)
    }

    var lastBackupAt: Date? {
        get { UserDefaults.standard.object(forKey: "backup.last") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "backup.last") }
    }

    // MARK: Status

    func refresh() async {
        guard Self.configured else { status = .unavailable; return }
        guard await available() else { status = .signedOut; return }
        do {
            let entries = try await list()
            latest = entries.first
            if case .backingUp = status { return }
            if let d = lastBackupAt ?? entries.first?.date { status = .done(d) } else { status = .never }
        } catch {
            status = .failed(Self.describe(error))
        }
    }

    func available() async -> Bool {
        guard Self.configured else { return false }
        return (try? await container.accountStatus()) == .available
    }

    // MARK: Backup

    /// Backs up unless one ran within `ifOlderThan` (nil: always). Never throws: the status says.
    func backUp(_ app: AppDatabase, ifOlderThan age: TimeInterval? = nil, beforeRestore: Bool = false, manual: Bool = false) async {
        guard Self.configured, enabled || beforeRestore || manual, !running else { return }
        if let age, let last = lastBackupAt, Date.now.timeIntervalSince(last) < age { return }
        running = true
        defer { running = false }
        guard await available() else { status = .signedOut; return }
        status = .backingUp
        // Finish the upload if the app goes to the background meanwhile.
        let bg = UIApplication.shared.beginBackgroundTask(withName: "backup")
        defer { UIApplication.shared.endBackgroundTask(bg) }
        let url = FileManager.default.temporaryDirectory.appending(path: "openweights-backup-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let summary = try DatabaseBackup.write(app, to: url)
            let now = Date.now
            let day = LocalCalendar(timeZone: .current).day(now)
            let name = beforeRestore ? "backup-\(installId)-\(day)-before-restore-\(Int(now.timeIntervalSince1970))" : "backup-\(installId)-\(day)"
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let entry = Entry(id: name, date: now, device: UIDevice.current.name, appVersion: Self.appVersion, bytes: bytes, summary: summary)
            let record = CKRecord(recordType: "Backup", recordID: CKRecord.ID(recordName: name))
            record["createdAt"] = now
            record["file"] = CKAsset(fileURL: url)
            record["meta"] = try String(decoding: JSONEncoder().encode(entry), as: UTF8.self)
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            try await updateIndex { entries in
                entries.removeAll { $0.id == name }
                entries.insert(entry, at: 0)
            }
            lastBackupAt = now
            latest = entry
            status = .done(now)
        } catch {
            status = .failed(Self.describe(error))
        }
    }

    // MARK: Restore

    func list() async throws -> [Entry] {
        guard Self.configured else { return [] }
        return try await index().sorted { $0.date > $1.date }
    }

    /// Downloads a backup and replaces the app's data with it.
    func restore(_ entry: Entry, into app: AppDatabase) async throws -> DatabaseBackup.Summary {
        status = .restoring
        defer { status = lastBackupAt.map { .done($0) } ?? .never }
        let record = try await database.record(for: CKRecord.ID(recordName: entry.id))
        guard let url = (record["file"] as? CKAsset)?.fileURL else { throw DatabaseBackup.Failure.notABackup }
        return try DatabaseBackup.restore(app, from: url)
    }

    // MARK: Index

    private func index() async throws -> [Entry] {
        do {
            let record = try await database.record(for: indexID)
            guard let text = record["entries"] as? String else { return [] }
            return try JSONDecoder().decode([Entry].self, from: Data(text.utf8))
        } catch let e as CKError where e.code == .unknownItem {
            return []
        }
    }

    /// Edits the index and deletes backups that fall out of it.
    private func updateIndex(_ change: (inout [Entry]) -> Void) async throws {
        var record: CKRecord
        do { record = try await database.record(for: indexID) } catch let e as CKError where e.code == .unknownItem {
            record = CKRecord(recordType: "BackupIndex", recordID: indexID)
        }
        var entries = (record["entries"] as? String).flatMap { try? JSONDecoder().decode([Entry].self, from: Data($0.utf8)) } ?? []
        change(&entries)
        entries.sort { $0.date > $1.date }
        var kept = Array(entries.prefix(Self.keep))
        if let largest = entries.max(by: { $0.summary.workouts < $1.summary.workouts }), !kept.contains(largest) { kept.append(largest) }
        let dropped = entries.filter { !kept.contains($0) }.map { CKRecord.ID(recordName: $0.id) }
        record["entries"] = String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)
        _ = try await database.modifyRecords(saving: [record], deleting: dropped, savePolicy: .allKeys)
    }

    // MARK: Helpers

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    static func describe(_ error: Error) -> String {
        if let ck = error as? CKError {
            switch ck.code {
            case .quotaExceeded: return "iCloud storage is full. Free up space, then try again."
            case .notAuthenticated: return "Sign in to iCloud to back up."
            case .networkUnavailable, .networkFailure: return "No connection. It'll try again later."
            default: break
            }
        }
        return error.localizedDescription
    }
}
