import Foundation
import Testing
@testable import OpenWeightsKit

/// The whole loop against a real server (`npm run dev` in server/). Skipped unless
/// OPENWEIGHTS_LIVE_SERVER is set, e.g. OPENWEIGHTS_LIVE_SERVER=http://127.0.0.1:8787 swift test.
///
/// Phone syncs → an "assistant" saves a plan and a gym over MCP → phone pulls them →
/// logs the workout → syncs → the assistant sees the completed plan.
struct LiveServerTests {
    static let server = ProcessInfo.processInfo.environment["OPENWEIGHTS_LIVE_SERVER"].flatMap(URL.init(string:))

    /// Minimal MCP client: stateless JSON-RPC over Streamable HTTP, JSON responses.
    struct Assistant {
        let url: URL
        func call(_ tool: String, _ args: [String: Any]) async throws -> (isError: Bool, json: [String: Any]?, text: String) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args],
            ])
            let (data, _) = try await URLSession.shared.data(for: req)
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let result = body["result"] as! [String: Any]
            let text = ((result["content"] as! [[String: Any]])[0]["text"] as! String)
            let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            return (result["isError"] as? Bool ?? false, json, text)
        }
    }

    @Test(.enabled(if: server != nil)) func fullLoop() async throws {
        let f = try Fixture()
        let engine = SyncEngine(db: f.db, builder: SnapshotBuilder(appVersion: "live-test"), timeZone: Fixture.tz)
        let account = try await engine.account(server: Self.server!)
        let assistant = Assistant(url: AccountToken(account.token)!.connectorURL(server: Self.server!))

        // 1. Phone syncs its history.
        let first = try await engine.sync()
        #expect(first.snapshotBytes > 1000)

        // 2. Assistant reads it, adds a hotel gym, and saves a plan there.
        let ctx = try await assistant.call("get_training_context", ["sections": [String]()])
        #expect(ctx.isError == false, "\(ctx.text)")
        let snapshotId = ctx.json?["snapshot_id"] as! String
        let gym = try await assistant.call("save_gym", ["name": "Hotel", "preset": "hotel_gym", "temporary_until": "2099-01-01"])
        #expect(gym.isError == false, "\(gym.text)")
        let hotelId = gym.json?["gym_id"] as! String
        let plan = try await assistant.call("save_workout_plan", [
            "based_on_snapshot_id": snapshotId,
            "rationale": "Hotel upper day while traveling.",
            "sessions": [[
                "ref": "A", "name": "Hotel Upper", "gym_id": hotelId, "estimated_minutes": 40,
                "encouragement": "Hotel gym, same habits. Forty minutes is plenty to keep the streak alive.",
                "blocks": [
                    ["type": "straight", "exercises": [[
                        "exercise_id": "incline_dumbbell_press", "name": "Incline DB Press",
                        "sets": [["count": 3, "reps": [8, 10], "intensity": ["rpe": 8]]],
                    ]]],
                ],
            ]],
        ])
        #expect(plan.isError == false, "\(plan.text)")
        let planId = plan.json?["plan_id"] as! String

        // 3. Phone pulls both.
        let second = try await engine.sync()
        #expect(second.applied == 2)
        let record = try #require(try await f.db.writer.read { try PlanRecord.fetchOne($0, key: planId) })
        let session = try #require(record.workoutPlan?.sessions.first)
        let hotel = try #require(try Workouts(db: f.db).gym(hotelId))
        #expect(hotel.name == "Hotel")

        // 4. Phone logs the workout; loads come from the user's incline press history.
        let workouts = Workouts(db: f.db, timeZone: Fixture.tz)
        var draft = try workouts.draft(plan: record, session: session, gym: hotel)
        #expect(draft.items.first?.sets.first?.suggestedLoad != nil)
        for i in draft.items[0].sets.indices { draft.items[0].sets[i].done = true; draft.items[0].sets[i].rpe = 8 }
        try workouts.finish(draft, sessionRpe: 7)
        _ = try await engine.sync()

        // 5. Assistant sees it.
        let after = try await assistant.call("list_plans", [:])
        let recent = after.json?["recent"] as? [[String: Any]] ?? []
        #expect(recent.contains { $0["plan_id"] as? String == planId && $0["status"] as? String == "completed" }, "\(after.text)")
        let pending = after.json?["pending"] as? [Any] ?? []
        #expect(pending.isEmpty)

        try await engine.deleteServerData()
    }
}
