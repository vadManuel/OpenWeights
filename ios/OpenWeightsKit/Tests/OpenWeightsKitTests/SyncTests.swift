import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// A stand-in for the server: serves an outbox sealed with the account's key and records
/// every request, decrypting uploaded snapshots like the real server would.
final class FakeServer: HTTPTransport, @unchecked Sendable {
    var outbox: [(id: String, kind: String, payload: [String: JSONValue])] = []
    var log: [String] = []
    var uploaded: [Snapshot] = []
    var histories: [HistoryDoc] = []
    /// Answer 404 to the history upload, like a server without it.
    var noHistory = false
    var acked: [String] = []
    let token: AccountToken

    init(token: AccountToken) { self.token = token }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        let route = "\(request.httpMethod!) \(path)"
        log.append(route)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token.string)")
        func ok(_ body: Any) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        switch route {
        case "GET /api/outbox":
            let items = try outbox.map { item -> [String: Any] in
                let env = try token.seal(item.payload, kind: item.kind, recordId: item.id)
                return ["id": item.id, "kind": item.kind, "envelope": ["v": env.v, "nonce": env.nonce, "ciphertext": env.ciphertext]]
            }
            return ok(["items": items])
        case "PUT /api/snapshot":
            struct U: Decodable { var snapshot_id: String; var envelope: Envelope }
            let u = try JSONDecoder().decode(U.self, from: request.httpBody!)
            uploaded.append(try token.open(Snapshot.self, u.envelope, kind: "snapshot", recordId: u.snapshot_id))
            return ok(["ok": true])
        case "PUT /api/history" where !noHistory:
            struct U: Decodable { var as_of: String; var envelope: Envelope }
            let u = try JSONDecoder().decode(U.self, from: request.httpBody!)
            histories.append(try token.open(HistoryDoc.self, u.envelope, kind: "history_doc", recordId: "history"))
            return ok(["ok": true])
        case "POST /api/outbox/ack":
            let ids = try JSONDecoder().decode([String: [String]].self, from: request.httpBody!)["ids"]!
            acked += ids
            outbox.removeAll { ids.contains($0.id) }
            return ok(["ok": true, "deleted": ids.count])
        default:
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
    }
}

struct SyncTests {
    func setup() async throws -> (Fixture, SyncEngine, FakeServer) {
        let f = try Fixture()
        let probe = SyncEngine(db: f.db, builder: SnapshotBuilder(appVersion: "test"), timeZone: Fixture.tz, clock: { Fixture.now })
        let account = try await probe.account(server: URL(string: "https://openweights.example")!)
        let server = FakeServer(token: AccountToken(account.token)!)
        let engine = SyncEngine(db: f.db, http: server, builder: SnapshotBuilder(appVersion: "test"), timeZone: Fixture.tz, clock: { Fixture.now })
        return (f, engine, server)
    }

    @Test func createsAnAccountOnce() async throws {
        let (f, engine, _) = try await setup()
        let a1 = try await engine.account(server: URL(string: "https://other.example")!)
        let a2 = try f.db.setting(.account, as: AccountSettings.self)
        #expect(a1 == a2)
        #expect(a1.server.absoluteString == "https://other.example") // not synced yet: server can change
        _ = try await engine.sync()
        let a3 = try await engine.account(server: URL(string: "https://third.example")!)
        #expect(a3.server.absoluteString == "https://other.example") // after the first sync it's fixed
    }

    @Test func pullsAppliesUploadsThenAcks() async throws {
        let (f, engine, server) = try await setup()
        server.outbox = [
            ("g1", "gym", ["change_id": .string("g1"), "created": .bool(true), "gym_id": .string("gym_hotel"),
                           "change": .object(["name": .string("Hotel"), "preset": .string("hotel_gym"),
                                              "weights": .object(["dumbbells": .object(["min": .number(5), "max": .number(40), "step": .number(5)])])])]),
            ("g2", "gym", ["change_id": .string("g2"), "created": .bool(false), "gym_id": .string("gym_home"),
                           "change": .object(["id": .string("gym_home"), "add_items": .array([.string("dip_station")])])]),
            ("p1", "plan", ["plan_id": .string("p1"), "plan": .object(["rationale": .string("x"), "sessions": .array([.object(["name": .string("Hotel Upper")])])])]),
            ("c1", "cancel", ["plan_id": .string("p_old")]),
            ("x1", "future_kind", ["anything": .bool(true)]),
        ]
        try await f.db.writer.write { db in
            try PlanRecord(id: "p_old", kind: "plan", source: "outbox", receivedAt: Fixture.now, status: "inbox", payload: .object([:])).insert(db)
        }

        let report = try await engine.sync()
        #expect(server.log == ["GET /api/outbox", "PUT /api/snapshot", "POST /api/outbox/ack", "PUT /api/history"])
        #expect(server.histories.count == 1)
        // Nothing changed: the history isn't sent again.
        server.log = []
        _ = try await engine.sync()
        #expect(!server.log.contains("PUT /api/history"))
        #expect(report.applied == 4)
        #expect(Set(server.acked) == ["g1", "g2", "p1", "c1"]) // unknown kinds stay for a newer app
        #expect(server.outbox.map(\.id) == ["x1"])

        let snap = try #require(server.uploaded.first)
        let hotel = try #require(snap.gyms.gyms.first { $0.id == "gym_hotel" })
        #expect(hotel.items.contains("treadmill")) // from the preset
        #expect(hotel.weights?.dumbbells == .range(min: 5, max: 40, step: 5)) // override
        #expect(hotel.updated_by == "assistant")
        #expect(snap.gyms.gyms.first { $0.id == "gym_home" }?.items.contains("dip_station") == true)

        let plans = try await f.db.writer.read { try PlanRecord.fetchAll($0) }
        #expect(plans.first { $0.id == "p1" }?.status == "inbox")
        #expect(plans.first { $0.id == "p_old" }?.status == "cancelled")
        #expect(snap.plan_outcomes.contains { $0.plan_id == "p1" && $0.name == "Hotel Upper" && $0.status == "delivered" }, "\(snap.plan_outcomes)")
    }

    @Test func redeliveredItemsAreNotAppliedTwice() async throws {
        let (f, engine, server) = try await setup()
        let item: (String, String, [String: JSONValue]) = ("g1", "gym", ["created": .bool(false), "gym_id": .string("gym_home"),
                                                                          "change": .object(["add_items": .array([.string("rings")]), "name": .string("Garage")])])
        server.outbox = [item]
        _ = try await engine.sync()
        // The ack was lost; the server sends it again after the user renamed the gym.
        try await f.db.writer.write { db in
            var g = try Gym.fetchOne(db, key: "gym_home")!
            g.name = "My garage"
            try g.update(db)
        }
        server.outbox = [item]
        _ = try await engine.sync()
        let gym = try await f.db.writer.read { try Gym.fetchOne($0, key: "gym_home")! }
        #expect(gym.name == "My garage")
        #expect(server.acked == ["g1", "g1"])
    }

    @Test func surfacesServerErrors() async throws {
        let f = try Fixture()
        let engine = SyncEngine(db: f.db, http: FakeServer(token: .generate()), builder: SnapshotBuilder(appVersion: "t"))
        await #expect(throws: OpenWeightsError.self) { try await engine.sync() } // no account yet
    }
}

struct ImportLinkTests {
    struct Vector: Decodable { var url: URL }

    @Test func decodesALinkMadeByTheServer() throws {
        let data = try CryptoTests.fixture("import-vector")
        let v = try JSONDecoder().decode(Vector.self, from: data)
        let payload = try ImportLink.decode(v.url)
        #expect(payload.gyms?.first?.id == "new:hotel")
        #expect(payload.plan?["sessions"] != nil)

        let items = ImportLink.items(payload, now: Fixture.now)
        guard case let .gym(gymId, created, _) = items[0].kind, case let .plan(_, planPayload) = items[1].kind else {
            Issue.record("unexpected items"); return
        }
        #expect(created)
        #expect(!gymId.hasPrefix("new:"))
        guard case .array(let sessions) = planPayload["plan"]?["sessions"] ?? .null else { Issue.record("no sessions"); return }
        #expect(sessions.first?["gym_id"] == .string(gymId)) // rewritten to the real id

        let f = try Fixture()
        try InboxApplier().apply(items, source: "import", to: f.db, now: Fixture.now)
        let gym = try f.db.writer.read { try Gym.fetchOne($0, key: gymId) }
        #expect(gym?.name == "Hotel")
        #expect(gym?.temporaryUntil == "2026-12-14")
        #expect(gym?.weights?.dumbbells == .range(min: 5, max: 50, step: 5)) // hotel preset, lb
    }

    @Test func rejectsBadLinks() {
        #expect(throws: InboxError.badImportLink) { try ImportLink.decode(URL(string: "https://x/import#v2.abc")!) }
        #expect(throws: InboxError.badImportLink) { try ImportLink.decode(URL(string: "https://x/import#v1.!!!")!) }
        #expect(throws: InboxError.badImportLink) { try ImportLink.decode(URL(string: "https://x/import")!) }
    }
}

extension SyncTests {
    @Test func aServerWithoutHistoryStillSyncs() async throws {
        let (_, engine, server) = try await setup()
        server.noHistory = true
        _ = try await engine.sync()
        #expect(server.log.contains("PUT /api/snapshot") && server.uploaded.count == 1)
    }
}
