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
        // The all-time best (the "Best" mark during rest) skips warm-ups: 82.5 × 5 wins.
        #expect(try Workouts(db: db).bestE1rmKg("barbell_bench_press") == TrainingMath.e1rm(load: 82.5, reps: 5, rpe: nil))
        #expect(try Workouts(db: db).bestE1rmKg("barbell_back_squat") == nil)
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

    @Test func customExercisesNothingUsesAreRemoved() throws {
        let db = try AppDatabase.inMemory()
        func ex(_ slug: String) -> String {
            #"{"id":"custom:\#(slug)","name":"\#(slug)","pattern":"other","measure":"reps","primary_muscles":["chest"],"equipment":[],"instructions":"x"}"#
        }
        func plan(_ id: String, _ slugs: [String], supersedes: String? = nil) throws -> InboxItem {
            let sup = supersedes.map { #","supersedes":["\#($0)"]"# } ?? ""
            let payload = try JSONDecoder().decode(JSONValue.self, from: Data(
                #"{"plan_id":"\#(id)","plan":{"new_exercises":[\#(slugs.map(ex).joined(separator: ","))]\#(sup)}}"#.utf8))
            return .init(id: "i-\(id)", kind: .plan(id: id, payload: payload))
        }
        // History uses custom:wrist_curl; plan p1 defines leg_swing and tibialis_raise.
        try InboxApplier().apply([try item(), try plan("p1", ["leg_swing", "tibialis_raise"])], source: "outbox", to: db)
        // A deleted workout that used one, and a constraint naming another.
        try db.writer.write { db in
            try CustomExercise(id: "custom:in_trash", name: "T", pattern: "other", measure: .reps, primaryMuscles: [], secondaryMuscles: [],
                               equipment: [], equipmentAlternatives: [], instructions: "", addedBy: "assistant", createdAt: .now).insert(db)
            try CustomExercise(id: "custom:avoided", name: "A", pattern: "other", measure: .reps, primaryMuscles: [], secondaryMuscles: [],
                               equipment: [], equipmentAlternatives: [], instructions: "", addedBy: "assistant", createdAt: .now).insert(db)
            let s = WorkoutSession(id: "s-trash", startedAt: .now, localDate: "2026-12-01", source: "app")
            try s.insert(db)
            try SessionExercise(sessionId: s.id, position: 0, exerciseId: "custom:in_trash").insert(db)
            try WorkoutTrash.delete(s.id, by: "user", db, now: .now)
            try ConstraintRecord(id: "c1", kind: "avoid_exercise", description: "", muscles: [], exerciseIds: ["custom:avoided"]).insert(db)
        }
        // p2 replaces p1 and uses only the leg swing.
        try InboxApplier().apply([try plan("p2", ["leg_swing"], supersedes: "p1")], source: "outbox", to: db)
        // A launch must not bring the replaced plan's exercise back.
        try InboxApplier.backfillCustomExercises(db.writer)
        let ids = try db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM custom_exercise ORDER BY id") }
        #expect(ids == ["custom:avoided", "custom:in_trash", "custom:leg_swing", "custom:wrist_curl"])
    }

    @Test func exportHasEverythingButTheSecretAndImportsBack() throws {
        let db = try AppDatabase.inMemory()
        try InboxApplier().apply([try item()], source: "outbox", to: db)
        try db.setSetting(.units, Units.imperial)
        try db.setSetting(.account, AccountSettings(token: "SECRET-TOKEN", server: URL(string: "https://x.example")!))
        try db.writer.write { try Gym(name: "Home garage", items: ["barbell"]).insert($0) }

        let data = try DataExport.json(db, appVersion: "test", deviceSettings: ["app_color": .string("pink")])
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("SECRET-TOKEN"))
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(root["format"] == .string("openweights-export"))
        #expect(root["settings"]?["units"]?["load"] == .string("lb"))
        #expect(root["settings"]?["app_color"] == .string("pink"))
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
