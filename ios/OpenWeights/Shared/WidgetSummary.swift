import Foundation

/// What the home and lock screen widgets show (#14), written by the app into the shared
/// App Group whenever its data changes. Days are local YYYY-MM-DD, so the widget can tell
/// "Today" from "Tomorrow" and roll over to a new week without the app.
struct WidgetSummary: Codable, Equatable {
    static let appGroup = "group.app.openweights.ios"
    static let key = "widget_summary"

    struct Next: Codable, Equatable {
        var name: String
        /// The day it's planned for, if it has one.
        var day: String?
        /// "Week 2 of 6" for a program session.
        var detail: String?
        var minutes: Int
        var exercises: Int
        var gym: String?
        /// The first lifts, with what to load: the Next up and Lock Screen widgets.
        var lifts: [Lift]? = nil
    }

    struct Lift: Codable, Equatable {
        var name: String
        /// "4 × 5"
        var dose: String
        /// "280", "40", "pin 130"; nil when there's no load.
        var load: String?
        var reps: String?
        var unit: String
        /// bar, horn, dumbbells, kettlebell, stack, cardio, none
        var kind: String
        /// Plates on each side, for a bar or a horn.
        var plates: [Double]? = nil
        var kg: Bool = false
    }

    enum DayState: String, Codable { case done, planned, rest }

    var next: Next?
    /// The workout running now, if any, and when it started.
    var inProgress: String?
    var inProgressSince: Date?
    /// The day of the latest logged workout.
    var lastWorkoutDay: String?
    /// Monday of the week `week` describes.
    var weekStart: String
    /// Monday to Sunday.
    var week: [DayState]
    /// Workouts planned this week (the program's, else the weekly target), if there is one.
    var target: Int?
    /// Weeks in a row with a workout, as of `asOf`.
    var streak: Int
    var asOf: Date
    /// The program as a grid of days (or the last 8 weeks without one): the Program widget.
    var grid: Grid? = nil

    struct Grid: Codable, Equatable {
        /// The program's name, or nil for "Last 8 weeks".
        var program: String?
        /// "Week 3 of 8, accumulation" or "Starts Friday".
        var subtitle: String
        /// The program week now and how many, for the small widget's bar.
        var week: Int?
        var weeks: Int?
        /// Monday of the first column.
        var firstMonday: String
        /// One letter per day from `firstMonday`, column by column: d done, m missed,
        /// p planned, r rest.
        var days: String
        var done: Int
        var total: Int
        var missed: Int
        /// The next session's name.
        var next: String?
        /// The first day of the small widget's seven days; nil (always, since Dec 12): this
        /// calendar week, Monday to Sunday. Kept so older saved summaries still decode.
        var weekStart: String? = nil
    }

    static func load() -> WidgetSummary? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSummary.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.key)
    }
}

/// Local days as YYYY-MM-DD, Monday-first weeks: the same conventions as the app's calendar.
struct WidgetDays {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.firstWeekday = 2
        return c
    }()

    func day(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func date(_ day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    func weekStart(_ date: Date) -> String {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
        let back = (weekday + 5) % 7
        return day(calendar.date(byAdding: .day, value: -back, to: date) ?? date)
    }

    /// "Today", "Tomorrow", or "Thu".
    func relative(_ day: String, now: Date) -> String {
        if day == self.day(now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), day == self.day(tomorrow) { return "Tomorrow" }
        return date(day)?.formatted(.dateTime.weekday(.abbreviated)) ?? day
    }

    /// The next midnight, when "Today" and the week can change.
    func nextMidnight(after now: Date) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 5), matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
    }
}

extension WidgetSummary {
    /// For the widget gallery.
    static let sample = WidgetSummary(
        next: .init(name: "Lower A", day: WidgetDays().day(.now), detail: "Week 2 of 6", minutes: 50, exercises: 6, gym: "Home garage",
                    lifts: [.init(name: "Back squat", dose: "4 × 5", load: "280", reps: "5", unit: "lb", kind: "bar", plates: [45, 45, 25, 2.5]),
                            .init(name: "Romanian deadlift", dose: "3 × 8", load: "185", reps: "8", unit: "lb", kind: "bar", plates: [45, 25]),
                            .init(name: "Lat pulldown", dose: "3 × 10", load: "pin 130", reps: "10", unit: "lb", kind: "stack")]),
        inProgress: nil, inProgressSince: nil, lastWorkoutDay: nil, weekStart: WidgetDays().weekStart(.now),
        week: [.done, .done, .rest, .planned, .rest, .planned, .rest], target: 4, streak: 5, asOf: .now,
        grid: .init(program: "Strength Block", subtitle: "Week 3 of 8, accumulation", week: 3, weeks: 8,
                    firstMonday: WidgetDays().day(WidgetDays().calendar.date(byAdding: .day, value: -14, to: WidgetDays().date(WidgetDays().weekStart(.now)) ?? .now) ?? .now),
                    days: "ddrdrdr" + "drddmdr" + "ddp" + "prpr" + String(repeating: "pprprpr", count: 5),
                    done: 9, total: 32, missed: 1, next: "Upper B"))
}
