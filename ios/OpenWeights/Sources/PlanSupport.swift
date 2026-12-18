import Foundation
import GRDB
import OpenWeightsKit

/// What the Plan tab and the program's weeks show for each day: what was logged, and
/// what's planned that isn't done.
extension AppModel {
    struct PlanDay: Identifiable {
        struct Open: Identifiable {
            var startable: Startable
            var isNew: Bool
            var id: String { startable.id }
        }
        enum Mark {
            case done, planned, missed, rest, stretched, stretchPlanned
            var spoken: String {
                switch self {
                case .done: "done"; case .planned: "planned"; case .missed: "missed"; case .rest: "rest"
                case .stretched: "stretched"; case .stretchPlanned: "stretch planned"
                }
            }
        }

        var day: String
        var done: [WorkoutSession]
        var open: [Open]
        /// Logged sessions that were stretch sessions (not workouts).
        var stretchIds: Set<String> = []
        var id: String { day }

        /// Workouts only (stretch sessions aren't workout days).
        var doneWorkouts: [WorkoutSession] { done.filter { !stretchIds.contains($0.id) } }
        var openWorkouts: [Open] { open.filter { !$0.startable.session.isStretch } }

        /// A workout's mark wins; a stretch-only day gets its own small mark, and a stretch
        /// that wasn't done is never missed.
        func mark(today: String) -> Mark {
            if !doneWorkouts.isEmpty { return .done }
            if !openWorkouts.isEmpty { return day < today ? .missed : .planned }
            if !done.isEmpty { return .stretched }
            if !open.isEmpty { return .stretchPlanned }
            return .rest
        }
    }

    /// Seven days from a Monday: sessions logged on each, and program and plan sessions
    /// dated that day that aren't done yet.
    func planDays(from monday: String, newSince: Date = .distantFuture) -> [PlanDay] {
        let entries = (schedule?.entries ?? []).filter { !programDone.contains($0.id) }
        let plans = openPlanSessions
        let sunday = calendar.adding(days: 6, to: monday)
        // From the database, not `history` (the newest 100): older weeks keep what was done.
        let logged = (try? db.writer.read { db in
            try WorkoutSession.filter(Column("local_date") >= monday && Column("local_date") <= sunday).order(Column("started_at")).fetchAll(db)
        }) ?? []
        let stretchIds = (try? db.writer.read { try Stretching.sessionIds($0, among: logged.map(\.id)) }) ?? []
        return (0..<7).map { i in
            let day = calendar.adding(days: i, to: monday)
            let done = logged.filter { $0.localDate == day }
            var open = entries.filter { $0.date == day }.map { PlanDay.Open(startable: Startable(plan: nil, entry: $0, session: $0.session), isNew: false) }
            open += plans.filter { $0.session.date == day }.map { s in
                PlanDay.Open(startable: s, isNew: (s.plan?.receivedAt).map { $0 > newSince } ?? false)
            }
            // A stretch not done by its day just goes: it's never missed.
            if day < today { open.removeAll { $0.startable.session.isStretch } }
            return PlanDay(day: day, done: done, open: open, stretchIds: stretchIds)
        }
    }

    /// "52 min · 18 sets" or "33 min · 2.0 mi" for logged sessions, by id.
    func sessionStatLines(_ sessions: [WorkoutSession]) -> [String: String] {
        guard !sessions.isEmpty else { return [:] }
        let ids = sessions.map(\.id)
        let marks = databaseQuestionMarks(count: ids.count)
        var sets: [String: Int] = [:], meters: [String: Double] = [:], stretches: [String: Int] = [:]
        try? db.writer.read { db in
            for id in try Stretching.sessionIds(db, among: ids) {
                stretches[id] = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT exercise_id) FROM session_exercise WHERE session_id = ?", arguments: [id])
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT e.session_id AS id, COUNT(l.id) AS n FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id
                WHERE e.session_id IN (\(marks)) GROUP BY e.session_id
                """, arguments: StatementArguments(ids)) { sets[r["id"]] = r["n"] }
            for r in try Row.fetchAll(db, sql: "SELECT session_id AS id, SUM(distance_m) AS d FROM cardio_log WHERE session_id IN (\(marks)) GROUP BY session_id",
                                      arguments: StatementArguments(ids)) { meters[r["id"]] = r["d"] ?? 0 }
        }
        let km = units.distance == .km
        return Dictionary(uniqueKeysWithValues: sessions.map { s in
            var parts: [String] = []
            if let end = s.endedAt {
                let m = max(1, Int((end.timeIntervalSince(s.startedAt) - Double(s.pausedS ?? 0)) / 60))
                parts.append("\(m) min")
            }
            if let n = stretches[s.id] { parts.append("\(n) \(n == 1 ? "stretch" : "stretches")") }
            else if let n = sets[s.id], n > 0 { parts.append("\(n) \(n == 1 ? "set" : "sets")") }
            if let d = meters[s.id], d > 0 { parts.append("\(TrainingMath.number(d / (km ? 1000 : 1609.344), places: 1)) \(km ? "km" : "mi")") }
            return (s.id, parts.joined(separator: " · "))
        })
    }
}

// MARK: Moving a workout to another day

extension AppModel {
    /// The day a planned workout is on now (nil: a plan session with no day).
    func day(of s: Startable) -> String? { s.entry?.date ?? s.session.date }

    /// Moves a planned workout to another day: the program's entry, or the plan's session.
    func move(_ s: Startable, to day: String) {
        let from = self.day(of: s)
        do {
            if let e = s.entry, let program = activeProgram {
                try programs.move(planId: program.id, ref: e.id, to: day)
            } else if let plan = s.plan {
                try programs.move(planId: plan.id, ref: s.session.ref, to: day)
            } else { return }
        } catch {
            message = "Couldn't move it: \(error.localizedDescription)"
            return
        }
        reload()
        let words = relativeDay(day)
        message = "\(s.session.name) moved to \(["Today", "Tomorrow"].contains(words) ? words.lowercased() : words)"
        // Undo puts it back on the day it was on.
        if let from {
            undo = { [weak self] in
                guard let self else { return }
                var back = s
                back.entry?.date = day
                back.session.date = day
                self.move(back, to: from)
                self.undo = nil
            }
        }
    }

    /// Days a workout can move to: today and the 13 after, each with what's planned on it.
    func moveChoices(for s: Startable) -> [(day: String, planned: [String], trained: Bool)] {
        let monday = calendar.weekStart(today)
        let weeks = planDays(from: monday) + planDays(from: calendar.adding(days: 7, to: monday)) + planDays(from: calendar.adding(days: 14, to: monday))
        return (0..<14).map { i in
            let day = calendar.adding(days: i, to: today)
            let d = weeks.first { $0.day == day }
            let planned = (d?.open ?? []).filter { $0.startable.id != s.id }.map(\.startable.session.name)
            return (day, planned, !(d?.done.isEmpty ?? true))
        }
    }
}
