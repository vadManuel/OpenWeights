import Foundation
import OpenWeightsKit

/// What the Today screen derives from the model: the next session, the week, labels.
extension AppModel {
    /// Every session that can be started from Today: this week's program sessions that
    /// aren't done, then sessions from plans in the inbox.
    var startables: [Startable] {
        let program = thisWeek.filter { !programDone.contains($0.id) }
            .map { Startable(plan: nil, entry: $0, session: $0.session) }
        return program + openPlanSessions
    }

    /// Sessions of plans from the assistant that aren't logged yet.
    var openPlanSessions: [Startable] {
        inbox.flatMap { p in
            (p.workoutPlan?.sessions ?? []).filter { !planSessionsDone.contains("\(p.id):\($0.ref)") }
                .map { Startable(plan: p, entry: nil, session: $0) }
        }
    }

    /// The one session to put first: today's (a workout before a stretch), else the next one
    /// coming up, else the newest plan.
    var upNext: Startable? {
        let all = startables
        let todays = all.filter { $0.session.date == today || $0.entry?.date == today }
        let datedToday = todays.first { !$0.session.isStretch } ?? todays.first
        if let datedToday { return datedToday }
        let upcoming = all.filter { ($0.entry?.date ?? $0.session.date ?? today) >= today }
            .sorted { ($0.entry?.date ?? $0.session.date ?? today) < ($1.entry?.date ?? $1.session.date ?? today) }
        return upcoming.first ?? all.first
    }

    func upNextLabel(_ s: Startable) -> String {
        let date = s.entry?.date ?? s.session.date
        let when = date.map { relativeDay($0) } ?? "Up next"
        if let e = s.entry, let schedule {
            return [when, "week \(e.week) of \(schedule.weeks)", e.phase.isEmpty ? nil : e.phase.lowercased()]
                .compactMap { $0 }.joined(separator: ", ")
        }
        return "\(when), from your assistant"
    }

    /// "Tomorrow, 50 min, Work gym"
    func when(_ session: SessionPlan) -> String {
        [session.date.map { relativeDay($0) }, "\(session.estimated_minutes) min", gymFor(session: session)?.name]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// "Today", "Tomorrow", "Yesterday" or "Fri, Dec 12".
    func relativeDay(_ day: String) -> String {
        if day == today { return "Today" }
        if day == calendar.adding(days: 1, to: today) { return "Tomorrow" }
        if day == calendar.adding(days: -1, to: today) { return "Yesterday" }
        guard let d = calendar.date(day) else { return day }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    struct WeekDay: Identifiable {
        enum State { case done, planned, rest }
        var day: String
        var letter: String
        var isToday: Bool
        var state: State
        var id: String { day }
        var accessibilityLabel: String {
            let s = switch state { case .done: "trained"; case .planned: "planned"; case .rest: "rest" }
            return "\(isToday ? "Today, " : "")\(day), \(s)"
        }
    }

    /// Monday to Sunday of this week: trained, planned, or rest.
    var weekDays: [WeekDay] {
        let monday = calendar.weekStart(today)
        // Workouts only: a stretch-only day isn't a trained day.
        let stretchIds = (try? db.writer.read { try Stretching.sessionIds($0, among: history.map(\.id)) }) ?? []
        let trained = Set(history.filter { !stretchIds.contains($0.id) }.map(\.localDate))
        var planned = Set(thisWeek.filter { !programDone.contains($0.id) }.map(\.date))
        for p in inbox { for s in p.workoutPlan?.sessions ?? [] { if let d = s.date { planned.insert(d) } } }
        let letters = ["M", "T", "W", "T", "F", "S", "S"]
        return (0..<7).map { i in
            let day = calendar.adding(days: i, to: monday)
            let state: WeekDay.State = trained.contains(day) ? .done : planned.contains(day) ? .planned : .rest
            return WeekDay(day: day, letter: letters[i], isToday: day == today, state: state)
        }
    }

    /// Stretch sessions dated today other than `except` (Today's Also today).
    func stretchesToday(except: Startable?) -> [Startable] {
        startables.filter { ($0.session.date == today || $0.entry?.date == today) && $0.session.isStretch && $0.id != except?.id }
    }

    /// The assistant's stretch sessions not done yet (the Stretch sheet's From your plan).
    var plannedStretches: [Startable] { startables.filter { $0.session.isStretch } }

    /// A ready routine (or any stretch session) started from the Stretch sheet.
    func startStretch(_ session: SessionPlan) {
        do {
            showingList = false
            activeWorkout = try workouts.draft(plan: nil, session: session, gym: todaysGym)
            workoutOpen = true
        } catch { message = "Couldn't start: \(error.localizedDescription)" }
    }

    func start(_ s: Startable, gym: Gym?) {
        if let e = s.entry { start(entry: e, gym: gym) }
        else if let p = s.plan { start(plan: p, session: s.session, gym: gym) }
    }
}

extension SessionPlan {
    /// Today's one line: "About 55 min, 6 exercises", "About 40 min, 4 exercises + cardio".
    var glance: String {
        if isStretch { let n = Stretching.stretchCount(self); return "About \(estimated_minutes) min, \(n) \(n == 1 ? "stretch" : "stretches")" }
        let main = blocks.filter { $0.phase != "warmup" && $0.phase != "cooldown" }
        let n = main.reduce(0) { $0 + ($1.exercises?.count ?? 0) }
        let cardio = main.contains { $0.exercises == nil && $0.modality != nil }
        var parts = ["About \(estimated_minutes) min"]
        if n > 0 { parts.append("\(n) \(n == 1 ? "exercise" : "exercises")" + (cardio ? " + cardio" : "")) }
        return parts.joined(separator: ", ")
    }

    func hasRound(_ phase: String) -> Bool { blocks.contains { $0.phase == phase } }

    /// One line per exercise or cardio block in the workout itself (not the optional
    /// rounds), with its dose: "4 × 5 @ RPE 8".
    var lines: [(name: String, dose: String)] { lines(phase: nil) }

    /// Lines for one part: "warmup", "cooldown", or nil for the workout.
    func lines(phase: String?) -> [(name: String, dose: String)] {
        blocks.filter { (($0.phase == "warmup" || $0.phase == "cooldown") ? $0.phase : nil) == phase }
            .flatMap { block -> [(name: String, dose: String)] in
                if let exercises = block.exercises {
                    let rounds = block.type == "circuit" ? max(1, block.rounds ?? 1) : 1
                    return exercises.map { (ExerciseName.plain($0.name), (rounds > 1 ? "\(rounds) rounds · " : "") + Self.dose($0.sets)) }
                }
                guard let m = block.modality else { return [] }
                let minutes = block.segments.flatMap { CardioPlanText.seconds($0) }.map { "\($0 / 60) min" } ?? ""
                return [(CardioSection.label(m), minutes)]
            }
    }

    static func dose(_ groups: [SetGroup]) -> String {
        let total = groups.reduce(0) { $0 + $1.count }
        let working = groups.filter { $0.kind == nil || $0.kind == "working" }
        guard groups.count == 1 || working.count == 1, let g = working.first ?? groups.first else { return "\(total) sets" }
        var s = "\(g.count) × "
        if let r = g.reps { s += r.label } else if let t = g.time_s { s += "\(t)s" } else { s += "1" }
        if let rpe = g.intensity.rpe { s += " @ RPE \(TrainingMath.number(rpe))" }
        return s
    }
}
