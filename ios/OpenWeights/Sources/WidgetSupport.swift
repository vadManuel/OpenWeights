import Foundation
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
                               gym: gymFor(session: s.session)?.name)
        }
        let week = weekDays.map { d -> WidgetSummary.DayState in
            switch d.state { case .done: .done; case .planned: .planned; case .rest: .rest }
        }
        let target = schedule != nil ? (thisWeek.isEmpty ? nil : thisWeek.count) : schedulePrefs.target_sessions_per_week
        let streak = (try? ProgressStats(db: db).consistency(.all, today: today).streak) ?? 0
        return WidgetSummary(next: next, inProgress: activeWorkout?.name,
                             inProgressSince: activeWorkout?.startedAt, lastWorkoutDay: history.first?.localDate,
                             weekStart: calendar.weekStart(today), week: week, target: target, streak: streak, asOf: .now)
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
