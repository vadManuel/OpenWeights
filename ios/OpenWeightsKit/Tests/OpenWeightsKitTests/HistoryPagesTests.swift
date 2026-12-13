import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// History a page at a time: every workout once, in order, and search reaches unloaded ones.
struct HistoryPagesTests {
    let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)

    /// `count` daily workouts back from Dec 2026; every 10th is a run, the rest bench press.
    func seed(_ db: AppDatabase, count: Int) throws {
        try db.writer.write { db in
            let end = ISO8601DateFormatter().date(from: "2026-12-12T18:00:00Z")!
            for i in 0..<count {
                let start = end.addingTimeInterval(-Double(i) * 86_400)
                let run = i % 10 == 9
                let s = WorkoutSession(id: String(format: "s%04d", i), startedAt: start, endedAt: start.addingTimeInterval(3600),
                                       localDate: cal.day(start), name: run ? nil : "Push \(i)", source: run ? "healthkit" : "app")
                try s.insert(db)
                if !run {
                    let e = SessionExercise(sessionId: s.id, position: 0, exerciseId: "barbell_bench_press")
                    try e.insert(db)
                    for p in 0..<3 { try SetLog(sessionExerciseId: e.id, position: p, loadKg: 80, reps: 5).insert(db) }
                }
            }
        }
    }

    func all(_ db: AppDatabase, matching q: String = "") throws -> [HistoryPages.Page] {
        try db.writer.read { db in
            var pages = [try HistoryPages.page(db, matching: q, calendar: cal)]
            while let next = pages.last?.next { pages.append(try HistoryPages.page(db, after: next, matching: q, calendar: cal)) }
            return pages
        }
    }

    @Test func pagesCoverEveryWorkoutOnceNewestFirst() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, count: 130)
        let pages = try all(db)
        #expect(pages.map(\.sessions.count) == [60, 60, 10])
        let ids = pages.flatMap(\.sessions).map(\.id)
        #expect(ids == (0..<130).map { String(format: "s%04d", $0) })
        #expect(pages.last?.next == nil)
    }

    @Test func workoutsStartingTogetherAreNeitherSkippedNorRepeated() throws {
        let db = try AppDatabase.inMemory()
        let t = ISO8601DateFormatter().date(from: "2026-12-01T18:00:00Z")!
        try db.writer.write { db in
            for i in 0..<5 { try WorkoutSession(id: "t\(i)", startedAt: t, localDate: "2026-12-01").insert(db) }
        }
        let ids = try db.writer.read { db in
            var out: [String] = [], cursor: HistoryPages.Cursor?
            repeat {
                let p = try HistoryPages.page(db, after: cursor, limit: 2, calendar: cal)
                out += p.sessions.map(\.id); cursor = p.next
            } while cursor != nil
            return out
        }
        #expect(ids == ["t4", "t3", "t2", "t1", "t0"])
    }

    @Test func searchFindsWorkoutsPastTheFirstPage() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, count: 200)
        // By name: "Push 150" is far past the first page.
        #expect(try all(db, matching: "push 150").flatMap(\.sessions).map(\.id) == ["s0150"])
        // By the name History shows for an unnamed Health workout.
        #expect(try all(db, matching: "imported").flatMap(\.sessions).count == 20)
        // By an exercise in it.
        #expect(try all(db, matching: "bench").flatMap(\.sessions).count == 180)
        // A % is a character, not a wildcard.
        #expect(try all(db, matching: "%").flatMap(\.sessions).isEmpty)
    }

    @Test func searchReadsDates() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, count: 200)   // daily back from Saturday, Dec 12, 2026
        let ids = { (q: String) in try self.all(db, matching: q).flatMap(\.sessions).map(\.id) }
        #expect(try ids("dec 12") == ["s0000"])
        #expect(try ids("December 10th") == ["s0002"])
        #expect(try ids("2026-12-10") == ["s0002"])
        #expect(try ids("12/10") == ["s0002"])
        #expect(try ids("12/10/2026") == ["s0002"])
        #expect(try ids("saturday").count == 29)
        #expect(try ids("sat").first == "s0000")
        // Words and a date together: Push workouts on the 12th (the run that day isn't one).
        #expect(try ids("push dec 12") == ["s0000"])
        // A number in a name still finds the name.
        #expect(try ids("push 15").contains("s0015"))
        #expect(try ids("2025").isEmpty)
    }

    @Test func eachPageCarriesItsRowsStatsAndWeeks() throws {
        let db = try AppDatabase.inMemory()
        try seed(db, count: 70)
        let pages = try all(db)
        let second = pages[1]
        #expect(second.stats["s0060"]?.sets == 3)
        #expect(second.stats["s0000"] == nil) // only this page's rows
        #expect(pages[0].weekStarts["s0000"] == "2026-12-07") // Saturday Dec 12 → Monday Dec 7
    }
}
