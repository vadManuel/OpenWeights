import Foundation
import GRDB
import OpenWeightsKit
import WidgetKit

/// Keeps the home and lock screen widgets in step with the app (#14).
extension AppModel {
    /// What the widgets show now: the next workout, this week, the streak.
    var widgetSummary: WidgetSummary {
        let next = upNext.map { s in
            WidgetSummary.Next(name: s.session.name, day: s.entry?.date ?? s.session.date,
                               detail: s.entry.flatMap { e in schedule.map { "Week \(e.week) of \($0.weeks)" } },
                               minutes: s.session.estimated_minutes, exercises: s.session.lines.count,
                               gym: gymFor(session: s.session)?.name, lifts: widgetLifts(s))
        }
        let week = weekDays.map { d -> WidgetSummary.DayState in
            switch d.state { case .done: .done; case .planned: .planned; case .rest: .rest }
        }
        let target = schedule != nil ? (thisWeek.isEmpty ? nil : thisWeek.count) : schedulePrefs.target_sessions_per_week
        let streak = (try? ProgressStats(db: db).consistency(.all, today: today).streak) ?? 0
        return WidgetSummary(next: next, inProgress: activeWorkout?.name,
                             inProgressSince: activeWorkout?.startedAt, lastWorkoutDay: history.first?.localDate,
                             weekStart: calendar.weekStart(today), week: week, target: target, streak: streak, asOf: .now,
                             grid: widgetGrid(next: upNext?.session.name))
    }

    /// The first three lifts of a session as the gym will load them (the same draft Today uses).
    func widgetLifts(_ s: Startable) -> [WidgetSummary.Lift]? {
        guard let draft = try? workouts.draft(plan: s.plan, session: s.session, gym: gymFor(session: s.session)) else { return nil }
        let unit = units.load.rawValue, kg = units.load == .kg
        let lifts = draft.items.filter { $0.phase == nil }.prefix(3).map { it -> WidgetSummary.Lift in
            let set = it.sets.first { $0.kind == nil || $0.kind == "working" || $0.kind == "top" } ?? it.sets.first
            let reps = set?.targetReps?.label ?? set?.targetTimeS.map { "\($0)s" }
            let dose = "\(it.sets.count) × " + (reps ?? "1")
            let load = set?.suggestedLoad
            var lift = WidgetSummary.Lift(name: ExerciseName.plain(it.name), dose: dose, load: load.map { TrainingMath.number(abs($0)) },
                                          reps: reps, unit: unit, kind: "none", kg: kg)
            switch it.implement {
            case let .barbell(_, _)? where load != nil:
                lift.kind = "bar"; lift.plates = LoadResolver.platesPerSide(load: load!, implement: it.implement!)
            case .plateLoaded? where load != nil:
                lift.kind = "horn"; lift.plates = LoadResolver.platesPerSide(load: load!, implement: it.implement!)
            case .dumbbells?: lift.kind = "dumbbells"
            case .kettlebells?: lift.kind = "kettlebell"
            case let .bells(m)?:
                lift.kind = "kettlebell"; lift.load = load.map { TrainingMath.number(m.onStack($0)) }; lift.unit = m.unit
            case .stack?: lift.kind = "stack"; lift.load = load.map { "pin " + TrainingMath.number($0) }
            case let .machine(m)?:
                lift.kind = "stack"
                lift.load = load.map { l in "pin " + TrainingMath.number(m.setting(for: l)?.pin ?? m.onStack(l)) + (m.unit == unit ? "" : " \(m.unit)") }
            default: break
            }
            if it.measure == .bodyweight { lift.kind = "none"; lift.load = load.flatMap { $0 > 0 ? "+" + TrainingMath.number($0) : nil } }
            return lift
        }
        let cardio = draft.cardio.filter { $0.phase == nil }.prefix(max(0, 3 - lifts.count)).map { c in
            WidgetSummary.Lift(name: CardioSection.label(c.modality), dose: c.plan ?? "", load: nil, reps: nil, unit: unit, kind: "cardio", kg: kg)
        }
        return Array(lifts) + cardio
    }

    /// The Program widget's grid: the program's calendar weeks (or the last 8 weeks without
    /// one), one letter a day: d done (a workout was logged), m missed, p planned, s stretched
    /// (only stretching), r rest.
    func widgetGrid(next: String?) -> WidgetSummary.Grid? {
        let thisMonday = calendar.weekStart(today)
        let first: String, last: String
        if let s = schedule, let a = s.entries.first?.date, let b = s.lastDate {
            first = calendar.weekStart(a); last = calendar.adding(days: 6, to: calendar.weekStart(b))
        } else {
            first = calendar.adding(days: -49, to: thisMonday); last = calendar.adding(days: 6, to: thisMonday)
        }
        // A day with a workout is d; a day with only stretching is s (a small dot, not a workout).
        var logged = Set<String>(), stretched = Set<String>()
        try? db.writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, local_date FROM session WHERE local_date >= ? AND local_date <= ?", arguments: [first, last])
            let stretchIds = try Stretching.sessionIds(db, among: rows.map { $0["id"] })
            for r in rows { if stretchIds.contains(r["id"]) { stretched.insert(r["local_date"]) } else { logged.insert(r["local_date"]) } }
        }
        let open = Dictionary(grouping: (schedule?.entries ?? []).filter { !programDone.contains($0.id) }, by: \.date)
        var days = "", day = first
        while day <= last {
            days += logged.contains(day) ? "d" : open[day] != nil ? (day < today ? "m" : "p") : stretched.contains(day) ? "s" : "r"
            day = calendar.adding(days: 1, to: day)
        }
        guard let s = schedule, let program = activeProgram?.programPlan else {
            return .init(program: nil, subtitle: "days trained in 8 weeks", week: nil, weeks: nil, firstMonday: first,
                         days: days, done: logged.count, total: 0, missed: 0, next: next)
        }
        let start = s.entries.first?.date ?? today
        let week = today >= start ? (s.week(containing: today) ?? 1) : nil
        let phase = s.entries.first { $0.week == (week ?? 1) }?.phase ?? ""
        let subtitle = week.map { ["Week \($0) of \(s.weeks)", phase.isEmpty ? nil : phase.lowercased()].compactMap { $0 }.joined(separator: ", ") }
            ?? "Starts \(relativeDay(start) == "Tomorrow" ? "tomorrow" : relativeDay(start))"
        let missed = s.entries.filter { !programDone.contains($0.id) && $0.date < today }.count
        // The small widget's seven days are this calendar week, Monday to Sunday, even when the
        // program's weeks run Friday to Thursday (owner, Dec 12): the week you're in.
        return .init(program: program.name, subtitle: subtitle, week: week, weeks: s.weeks, firstMonday: first, days: days,
                     done: s.entries.filter { programDone.contains($0.id) }.count, total: s.entries.count, missed: missed, next: next,
                     weekStart: nil)
    }

    /// Saves the summary for the widgets and asks them to redraw, when it changed.
    func publishWidgets() {
        let s = widgetSummary
        var old = WidgetSummary.load()
        old?.asOf = s.asOf
        guard old != s else { return }
        s.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
