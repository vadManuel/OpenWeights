import Foundation
import Testing
@testable import OpenWeightsKit

struct CryptoTests {
    struct Vector: Codable {
        var token: String
        var account_id_hex: String
        var kind: String
        var record_id: String
        var plaintext: [String: JSONValue]
        var envelope: Envelope
    }

    static func fixture(_ name: String) throws -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try Data(contentsOf: url)
    }

    @Test func opensEnvelopeSealedByTheServer() throws {
        let v = try JSONDecoder().decode(Vector.self, from: Self.fixture("ts-vector"))
        let token = try #require(AccountToken(v.token))
        #expect(token.accountIdHex == v.account_id_hex)
        let opened = try token.open([String: JSONValue].self, v.envelope, kind: v.kind, recordId: v.record_id)
        #expect(opened == v.plaintext)
        // Bound to its record: another id or kind fails.
        #expect(throws: (any Error).self) { try token.open(v.envelope, kind: v.kind, recordId: "other") }
        #expect(throws: (any Error).self) { try token.open(v.envelope, kind: "plan", recordId: v.record_id) }
    }

    @Test func roundTripsAndRejectsOtherAccounts() throws {
        let a = AccountToken.generate(), b = AccountToken.generate()
        #expect(a.string.count == 64)
        let env = try a.seal(["x": 1], kind: "plan", recordId: "p1")
        #expect(try a.open([String: Int].self, env, kind: "plan", recordId: "p1") == ["x": 1])
        #expect(throws: (any Error).self) { try b.open(env, kind: "plan", recordId: "p1") }
        #expect(AccountToken("short") == nil)
        #expect(AccountToken(String(repeating: "!", count: 64)) == nil)
    }

    @Test func connectorURL() throws {
        let t = AccountToken.generate()
        let url = t.connectorURL(server: URL(string: "https://openweights.example")!)
        #expect(url.absoluteString == "https://openweights.example/mcp/\(t.string)")
    }

    /// Writes a Swift-sealed vector for the server's tests. Run with OPENWEIGHTS_WRITE_VECTOR=<path>.
    @Test func writeSwiftVectorWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["OPENWEIGHTS_WRITE_VECTOR"] else { return }
        let token = AccountToken.generate()
        let plaintext: [String: JSONValue] = ["hello": .string("from swift"), "n": .number(42), "nested": .object(["units": .string("kg")])]
        let env = try token.seal(plaintext, kind: "snapshot", recordId: "vector-2")
        let v = Vector(token: token.string, account_id_hex: token.accountIdHex, kind: "snapshot", record_id: "vector-2", plaintext: plaintext, envelope: env)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(v).write(to: URL(fileURLWithPath: path))
    }
}

struct CatalogTests {
    @Test func loadsBundledCatalog() {
        let c = Catalog.shared
        #expect(c.exercises.count > 800)
        #expect(c.exercise("barbell_back_squat")?.name == "Barbell Back Squat")
        #expect(c.presets.contains { $0.id == "hotel_gym" })
        let owned = c.owned(["adjustable_dumbbells", "cable_machine"])
        #expect(owned.contains("dumbbells") && owned.contains("lat_pulldown"))
        let goblet = c.exercise("goblet_squat")!
        #expect(c.canDo(equipment: goblet.equipment, alternatives: goblet.equipment_alternatives, owned: c.owned(["dumbbells"])))
    }
}

struct BundledCatalogTests {
    /// The bundled copies must match catalog/ at the repo root (build_catalog.py writes both).
    @Test func matchesRepoCatalog() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "catalog")
        for name in ["exercises", "vocab", "gym-presets"] {
            let bundled = try Data(contentsOf: Catalog.resourceBundle.url(forResource: name, withExtension: "json", subdirectory: "CatalogData")!)
            let source = try Data(contentsOf: repo.appending(path: "\(name).json"))
            #expect(bundled == source, "\(name).json is out of date: run catalog/scripts/build_catalog.py")
        }
    }
}
