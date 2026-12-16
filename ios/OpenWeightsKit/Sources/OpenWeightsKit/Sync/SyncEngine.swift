import Foundation
import GRDB

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        return (data, response as! HTTPURLResponse)
    }
}

/// Talks to the server: pull what the assistant saved, apply it, upload a fresh snapshot,
/// then acknowledge. Uploading before acking means a gym change is never missing from
/// the server's view (server/README.md → Outbox payloads).
public actor SyncEngine {
    public struct Report: Sendable, Equatable {
        public var applied: Int
        public var snapshotId: String
        public var snapshotBytes: Int
    }

    let db: AppDatabase
    let http: HTTPTransport
    let builder: SnapshotBuilder
    let timeZone: TimeZone
    let clock: @Sendable () -> Date

    public init(db: AppDatabase, http: HTTPTransport = URLSession.shared, builder: SnapshotBuilder,
                timeZone: TimeZone = .current, clock: @escaping @Sendable () -> Date = { .now }) {
        self.db = db; self.http = http; self.builder = builder; self.timeZone = timeZone; self.clock = clock
    }

    /// The account, created on first use. The token never leaves the device except in
    /// requests to `server` and in the connector URL the user copies.
    public func account(server: URL) throws -> AccountSettings {
        if var a = try db.setting(.account, as: AccountSettings.self) {
            // Until the first successful sync, the server can still be changed.
            if a.lastSyncAt == nil, a.server != server { a.server = server; try db.setSetting(.account, a) }
            return a
        }
        let a = AccountSettings(token: AccountToken.generate().string, server: server)
        try db.setSetting(.account, a)
        return a
    }

    public func sync() async throws -> Report {
        guard var settings = try db.setting(.account, as: AccountSettings.self),
              let token = AccountToken(settings.token) else { throw OpenWeightsError.server(status: 0, body: "no account") }

        // 1. Pull and apply.
        let outbox: OutboxResponse = try await request(settings, token, "GET", "api/outbox")
        var items: [InboxItem] = []
        for raw in outbox.items {
            if let item = try? decode(raw, token) { items.append(item) }
        }
        let handled = try InboxApplier().apply(items, source: "outbox", to: db, now: clock())

        // 2. Upload a snapshot that includes what was just applied.
        let snapshot = try builder.build(db, now: clock(), timeZone: timeZone)
        let envelope = try token.seal(snapshot, kind: "snapshot", recordId: snapshot.snapshot_id)
        let upload = SnapshotUpload(snapshot_id: snapshot.snapshot_id, schema_version: snapshot.schema_version,
                                    as_of: snapshot.as_of, envelope: envelope)
        let body = try JSONEncoder.stable.encode(upload)
        let _: OK = try await request(settings, token, "PUT", "api/snapshot", body: body)

        // 3. Acknowledge.
        if !handled.isEmpty {
            let _: OK = try await request(settings, token, "POST", "api/outbox/ack", body: try JSONEncoder.stable.encode(["ids": handled]))
        }
        // 4. The full history, for the assistant to manage workouts, when it changed. After the
        // ack, so the server never replays an item the phone already applied on top of it.
        let now = clock()
        try await db.writer.write { try WorkoutTrash.purge($0, now: now) }
        let doc = try HistoryDoc.build(db, now: clock(), timeZone: timeZone)
        var digestDoc = doc
        digestDoc.as_of = ""
        let digest = AccountToken.sha256Hex(try JSONEncoder.stable.encode(digestDoc))
        if digest != settings.lastHistoryDigest {
            let sealed = try token.seal(doc, kind: "history_doc", recordId: "history")
            struct Upload: Encodable { var as_of: String; var envelope: Envelope }
            do {
                let _: OK = try await request(settings, token, "PUT", "api/history", body: try JSONEncoder.stable.encode(Upload(as_of: doc.as_of, envelope: sealed)))
                settings.lastHistoryDigest = digest
            } catch OpenWeightsError.server(let status, _) where status == 404 || status == 413 {
                // A server without history support (older, self-hosted) or a history over its
                // size limit: the assistant sees less, but the rest still syncs.
            }
        }

        settings.lastUploadedSnapshotId = snapshot.snapshot_id
        settings.lastSyncAt = clock()
        try db.setSetting(.account, settings)
        return Report(applied: items.count, snapshotId: snapshot.snapshot_id, snapshotBytes: body.count)
    }

    /// Deletes everything the server holds for this account. Local data is untouched.
    public func deleteServerData() async throws {
        guard let settings = try db.setting(.account, as: AccountSettings.self), let token = AccountToken(settings.token) else { return }
        let _: OK = try await request(settings, token, "DELETE", "api/account")
    }

    /// Lock-screen clock pushes (#3): the server sends `body`'s sealed cards to the Live
    /// Activity when its clocks run out. `body` is the request as server/src/live.ts reads it.
    public func scheduleLive(_ body: Data) async throws {
        guard let settings = try db.setting(.account, as: AccountSettings.self), let token = AccountToken(settings.token) else { return }
        let _: OK = try await request(settings, token, "PUT", "api/live", body: body)
    }

    /// Nothing to push any more: the app is back, or the workout is over.
    public func cancelLive() async throws {
        guard let settings = try db.setting(.account, as: AccountSettings.self), let token = AccountToken(settings.token) else { return }
        let _: OK = try await request(settings, token, "DELETE", "api/live")
    }

    // MARK: wire

    struct OutboxResponse: Decodable {
        struct Item: Decodable { var id: String; var kind: String; var envelope: Envelope }
        var items: [Item]
    }

    struct SnapshotUpload: Encodable {
        var snapshot_id: String; var schema_version: String; var as_of: String; var envelope: Envelope
    }

    struct OK: Decodable {}

    func decode(_ raw: OutboxResponse.Item, _ token: AccountToken) throws -> InboxItem? {
        let payload = try token.open(JSONValue.self, raw.envelope, kind: raw.kind, recordId: raw.id)
        switch raw.kind {
        case "plan": return .init(id: raw.id, kind: .plan(id: raw.id, payload: payload))
        case "program": return .init(id: raw.id, kind: .program(id: raw.id, payload: payload))
        case "gym":
            struct G: Decodable { var gym_id: String; var created: Bool; var change: GymChange }
            let g = try token.open(G.self, raw.envelope, kind: raw.kind, recordId: raw.id)
            return .init(id: raw.id, kind: .gym(gymId: g.gym_id, created: g.created, change: g.change))
        case "cancel":
            guard case .string(let planId) = payload["plan_id"] ?? .null else { return nil }
            return .init(id: raw.id, kind: .cancel(planId: planId))
        case "history":
            struct H: Decodable { var history: HistoryImport }
            let h = try token.open(H.self, raw.envelope, kind: raw.kind, recordId: raw.id)
            return .init(id: raw.id, kind: .history(id: raw.id, payload: h.history))
        case "workout_delete", "workout_restore":
            struct W: Decodable { var session_ids: [String] }
            let w = try token.open(W.self, raw.envelope, kind: raw.kind, recordId: raw.id)
            return .init(id: raw.id, kind: raw.kind == "workout_delete" ? .workoutDelete(sessionIds: w.session_ids) : .workoutRestore(sessionIds: w.session_ids))
        case "workout_update":
            struct W: Decodable { var session_id: String; var changes: WorkoutChanges }
            let w = try token.open(W.self, raw.envelope, kind: raw.kind, recordId: raw.id)
            return .init(id: raw.id, kind: .workoutUpdate(sessionId: w.session_id, changes: w.changes))
        case "settings":
            return .init(id: raw.id, kind: .settings(try token.open(SettingsChange.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "constraint":
            return .init(id: raw.id, kind: .constraint(try token.open(ConstraintChange.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "note":
            return .init(id: raw.id, kind: .note(try token.open(NoteChange.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "body_metrics":
            return .init(id: raw.id, kind: .bodyMetrics(try token.open(BodyMetricsChange.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "body_metrics_delete":
            return .init(id: raw.id, kind: .bodyMetricsDelete(try token.open(BodyMetricsDelete.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "body_metrics_update":
            return .init(id: raw.id, kind: .bodyMetricsUpdate(try token.open(BodyMetricsUpdate.self, raw.envelope, kind: raw.kind, recordId: raw.id)))
        case "program_response":
            struct P: Decodable { var program_id: String; var action: String }
            let p = try token.open(P.self, raw.envelope, kind: raw.kind, recordId: raw.id)
            return .init(id: raw.id, kind: .programResponse(programId: p.program_id, accept: p.action == "accept"))
        default:
            return nil // from a newer server: leave it for a newer app
        }
    }

    func request<T: Decodable>(_ s: AccountSettings, _ token: AccountToken, _ method: String, _ path: String,
                               body: Data? = nil) async throws -> T {
        var req = URLRequest(url: s.server.appending(path: path))
        req.httpMethod = method
        req.setValue("Bearer \(token.string)", forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await http.send(req)
        guard (200..<300).contains(response.statusCode) else {
            throw OpenWeightsError.server(status: response.statusCode, body: String(decoding: data.prefix(500), as: UTF8.self))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
