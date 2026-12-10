import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

struct HistoryTests {
    static let json = """
    {"source":"fitbod","new_exercises":[{"id":"custom:wrist_curl","name":"Palms-Down Wrist Curl","pattern":"grip","measure":"load_reps",
      "primary_muscles":["forearms"],"equipment":["dumbbells"],"instructions":"Curl."}],
     "sessions":[
      {"external_id":"fitbod:2025-01-13T18:00:00Z","started_at":"2025-01-13T18:00:00Z","name":"Push",
       "exercises":[{"exercise_id":"barbell_bench_press","sets":[{"reps":10,"load_kg":20,"warmup":true},{"reps":5,"load_kg":80,"rpe":8}]},
                    {"exercise_id":"custom:wrist_curl","sets":[{"reps":30,"load_kg":4.5}]}],
       "cardio":[{"modality":"elliptical","duration_s":360,"distance_m":611.6}]},
      {"external_id":"fitbod:2025-01-15T18:00:00.000+00:00","started_at":"2025-01-15T18:00:00.000+00:00",
       "exercises":[{"exercise_id":"barbell_bench_press","sets":[{"reps":5,"load_kg":82.5}]}]}]}
    """

    func item(_ id: String = "h1") throws -> InboxItem {
        .init(id: id, kind: .history(id: id, payload: try JSONDecoder().decode(HistoryImport.self, from: Data(Self.json.utf8))))
    }

    @Test func importsPastWorkoutsOnceAndKeepsNewExercises() throws {
        let db = try AppDatabase.inMemory()
        try InboxApplier().apply([try item()], source: "outbox", to: db)
        let (sessions, warmups, custom, cardio) = try db.writer.read { db in
            (try WorkoutSession.order(Column("started_at")).fetchAll(db), try SetLog.filter(sql: "is_warmup = 1").fetchCount(db),
             try CustomExercise.fetchCount(db), try CardioLog.fetchAll(db))
        }
        #expect(sessions.count == 2 && sessions.allSatisfy { $0.source == "import" })
        #expect(sessions[0].name == "Push" && sessions[0].externalId == "fitbod:2025-01-13T18:00:00Z")
        #expect(warmups == 1 && custom == 1 && cardio.first?.durationS == 360)
        // Imported strength counts toward the estimate (the warm-up doesn't drive it).
        #expect(try Workouts(db: db).currentE1rmKg("barbell_bench_press") != nil)
        // The same sessions again, in a new item: nothing is added twice.
        try InboxApplier().apply([try item("h2")], source: "outbox", to: db)
        #expect(try db.writer.read { try WorkoutSession.fetchCount($0) } == 2)
    }

    @Test func plansKeepTheirNewExercisesToo() throws {
        let db = try AppDatabase.inMemory()
        let plan: JSONValue = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"plan_id":"p1","plan":{"new_exercises":[{"id":"custom:band_thing","name":"Band Thing","pattern":"other","measure":"reps",
          "primary_muscles":["chest"],"equipment":["resistance_bands"],"instructions":"Pull."}]}}
        """.utf8))
        try InboxApplier().apply([.init(id: "i1", kind: .plan(id: "p1", payload: plan))], source: "outbox", to: db)
        #expect(try db.writer.read { try CustomExercise.fetchOne($0, key: "custom:band_thing")?.name } == "Band Thing")
    }

    @Test func exportHasEverythingButTheSecretAndImportsBack() throws {
        let db = try AppDatabase.inMemory()
        try InboxApplier().apply([try item()], source: "outbox", to: db)
        try db.setSetting(.units, Units.imperial)
        try db.setSetting(.account, AccountSettings(token: "SECRET-TOKEN", server: URL(string: "https://x.example")!))
        try db.writer.write { try Gym(name: "Home garage", items: ["barbell"]).insert($0) }

        let data = try DataExport.json(db, appVersion: "test")
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("SECRET-TOKEN"))
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(root["format"] == .string("openweights-export"))
        #expect(root["settings"]?["units"]?["load"] == .string("lb"))
        if case .array(let gyms)? = root["tables"]?["gym"] { #expect(gyms.count == 1) } else { Issue.record("no gyms") }
        if case .array(let sets)? = root["tables"]?["set_log"] { #expect(sets.count == 4) } else { Issue.record("no sets") }

        // The history part is import_history's shape: it loads into a fresh phone as is.
        let history = try #require(root["history"]).decoded(HistoryImport.self)
        let fresh = try AppDatabase.inMemory()
        try InboxApplier().apply([.init(id: "x", kind: .history(id: "x", payload: history))], source: "outbox", to: fresh)
        #expect(try fresh.writer.read { try WorkoutSession.fetchCount($0) } == 2)
        #expect(try fresh.writer.read { try CustomExercise.fetchCount($0) } == 1)

        let csv = try DataExport.csv(db, units: .imperial, timeZone: TimeZone(identifier: "UTC")!)
        let lines = csv.split(separator: "\n")
        #expect(lines.first?.hasPrefix("Date,Workout,Gym,Exercise") == true)
        #expect(lines.count == 1 + 4 + 1) // header, 4 sets, 1 cardio
        #expect(lines.contains { $0.contains("Barbell Bench Press") && $0.contains(",yes,") && $0.contains("44.09") }) // 20 kg warm-up in lb
    }
}
