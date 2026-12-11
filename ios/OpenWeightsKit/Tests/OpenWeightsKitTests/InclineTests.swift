import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Treadmill incline (#11): planned per segment, pre-filled, logged, exported and summarized.
struct InclineTests {
    func session(_ modality: String, indoor: Bool?, _ segments: [Segment]) -> SessionPlan {
        SessionPlan(ref: "A", name: "Walk", estimated_minutes: 30,
                    blocks: [Block(type: "cardio", modality: modality, indoor: indoor, segments: segments)])
    }

    @Test func planInclineFillsTheDraftAndIsLoggedOnATreadmill() throws {
        let db = try AppDatabase.inMemory()
        let w = Workouts(db: db, timeZone: TimeZone(identifier: "UTC")!)
        let plan = session("walk", indoor: true, [Segment(kind: "steady", duration_s: 1800, target: CardioTarget(zone: 2), incline_pct: 12)])
        var draft = try w.draft(plan: nil, session: plan, gym: nil)
        #expect(draft.cardio[0].incline == 12 && draft.cardio[0].inclineVaries == nil)
        #expect(draft.cardio[0].plan == "30 min Z2 · 12% incline")
        draft.cardio[0].done = true
        let id = try w.finish(draft, sessionRpe: nil)
        let log = try #require(try db.writer.read { try CardioLog.filter(Column("session_id") == id).fetchOne($0) })
        #expect(log.inclinePct == 12)

        // It reaches the assistant: the snapshot and the full history.
        let snap = try SnapshotBuilder(appVersion: "test").build(db, now: .now, timeZone: TimeZone(identifier: "UTC")!)
        #expect(snap.recent_sessions?.first?.cardio?.first?.incline_pct == 12)
        let doc = try HistoryDoc.build(db, now: .now, timeZone: TimeZone(identifier: "UTC")!)
        #expect(doc.workouts.first?.cardio.first?.incline_pct == 12)
    }

    @Test func outdoorsThereIsNoIncline() throws {
        var c = WorkoutDraft.CardioItem(modality: "run", indoor: false)
        c.incline = 3
        #expect(c.loggedIncline == nil)
        c.indoor = true
        #expect(c.loggedIncline == 3)
        c.incline = 55
        #expect(c.loggedIncline == 40)
        #expect(WorkoutDraft.CardioItem(modality: "bike", indoor: true).onTreadmill == false)
    }

    @Test func differentInclinesAverageByTime() throws {
        let segments = [Segment(kind: "warmup", duration_s: 300, incline_pct: 0),
                        Segment(kind: "repeat", times: 4, segments: [Segment(kind: "work", duration_s: 120, incline_pct: 15),
                                                                     Segment(kind: "recover", duration_s: 60, incline_pct: 3)])]
        let (avg, varies) = try #require(CardioPlanText.incline(segments))
        #expect(varies)
        #expect(avg == 8) // (0·300 + 15·480 + 3·240) / 1020 = 7.76 → 8
        #expect(CardioPlanText.incline([Segment(kind: "steady", duration_s: 60)]) == nil)
    }

    @Test func importsAndEditsCarryIt() throws {
        let db = try AppDatabase.inMemory()
        let h = HistoryImport(source: "fitbod", sessions: [
            .init(external_id: "x:1", started_at: "2026-12-01T12:00:00Z",
                  cardio: [.init(modality: "walk", indoor: true, duration_s: 1800, incline_pct: 10)]),
        ])
        try db.writer.write { try h.apply($0, timeZone: .gmt, now: .now) }
        #expect(try db.writer.read { try CardioLog.fetchOne($0)?.inclinePct } == 10)
        let exported = try db.writer.read { try DataExport.history($0) }
        #expect(exported.sessions.first?.cardio?.first?.incline_pct == 10)
    }
}
