import SwiftUI
import WidgetKit

// The home and lock screen widgets' content (#14). Shared with the app only so a debug
// gallery can show them in the simulator; the widget itself is in Widgets/HomeWidgets.swift.

/// Widgets sit on a dark iron card in every mode: the app's dark tokens. Violet means "now",
/// green means done, as in the app.
let homeVolt = Color(red: 0xB3 / 255, green: 0x9D / 255, blue: 0xFF / 255) // accent text on dark
let homeDone = Color(red: 0x4C / 255, green: 0xC0 / 255, blue: 0x82 / 255)
let homeCard = Color(red: 0x2A / 255, green: 0x2D / 255, blue: 0x31 / 255)
let homeGrey = Color(red: 0xA9 / 255, green: 0xAE / 255, blue: 0xB3 / 255)
let homeMark = Color(red: 0x7A / 255, green: 0x81 / 255, blue: 0x8C / 255)
let homeLine = Color(red: 0x2A / 255, green: 0x2E / 255, blue: 0x35 / 255)

/// What to show for a summary on a given day: the summary is as of when the app last
/// wrote it, so days and the week are worked out again here.
struct HomeState {
    enum Kind { case notSetUp, inProgress, doneToday, training, rest, upNext, nothing }
    var kind: Kind
    var eyebrow: String
    var name: String
    var meta: String
    /// Medium: the session's details with the program week ("Week 2 of 6 · 50 min").
    var mediumMeta: String
    var gym: String?
    var since: Date?
    var week: [WidgetSummary.DayState]
    var todayIndex: Int
    var done: Int
    var target: Int?
    var streak: Int

    var targetMet: Bool { target.map { done >= $0 } ?? false }
    /// "2 of 4 this week", "4 of 4 · done", "3 this week".
    var countLine: String {
        guard let target else { return "\(done) this week" }
        return targetMet ? "\(done) of \(target) · done" : "\(done) of \(target) this week"
    }
    var streakLine: String? { streak > 1 ? "\(streak) weeks in a row" : nil }

    init(_ s: WidgetSummary?, now: Date, days: WidgetDays = WidgetDays()) {
        let today = days.day(now)
        let weekStart = days.weekStart(now)
        todayIndex = days.date(weekStart).flatMap { days.calendar.dateComponents([.day], from: $0, to: now).day } ?? 0
        guard let s else {
            kind = .notSetUp; eyebrow = "OpenWeights"; name = "Open the app"; meta = "to set up this widget"; mediumMeta = meta
            week = Array(repeating: .rest, count: 7); done = 0; streak = 0
            return
        }
        let sameWeek = s.weekStart == weekStart
        week = sameWeek && s.week.count == 7 ? s.week : Array(repeating: .rest, count: 7)
        let doneCount = week.filter { $0 == .done }.count
        let weekTarget = sameWeek ? s.target : nil
        done = doneCount
        target = weekTarget
        // A week passed with nothing logged since the app last looked: the streak broke.
        let weeksSince = days.date(s.weekStart).flatMap { from in days.date(weekStart).map { days.calendar.dateComponents([.day], from: from, to: $0).day ?? 0 } }.map { $0 / 7 } ?? 0
        streak = weeksSince == 0 || (weeksSince == 1 && s.week.contains(.done)) ? s.streak : 0
        gym = s.next?.gym

        let next = s.next.flatMap { n in (n.day ?? today) >= today ? n : nil }
        let minutes = next.map { "\($0.minutes) min" } ?? ""
        let details = next.map { n in n.detail.map { "\($0) · \(n.minutes) min" } ?? "\(n.minutes) min · \(n.exercises) \(n.exercises == 1 ? "exercise" : "exercises")" } ?? ""
        if let w = s.inProgress, let since = s.inProgressSince, now.timeIntervalSince(since) < 12 * 3600 {
            kind = .inProgress; eyebrow = "In progress"; name = w; meta = ""; mediumMeta = ""; self.since = since
        } else if s.lastWorkoutDay == today {
            kind = .doneToday; eyebrow = "Done today"
            name = next?.name ?? "Nice work"
            meta = next.map { n in ["Next", n.day.map { days.relative($0, now: now) }, minutes].compactMap { $0 }.joined(separator: " · ") } ?? "Nothing else planned"
            mediumMeta = meta
        } else if let n = next, n.day == today {
            kind = .training; eyebrow = "Today"; name = n.name
            meta = "\(minutes) · \(n.exercises) \(n.exercises == 1 ? "exercise" : "exercises")"; mediumMeta = details
        } else if let n = next, let day = n.day {
            kind = .rest; eyebrow = "Rest day, next up"; name = n.name
            meta = "\(days.relative(day, now: now)) · \(minutes)"; mediumMeta = meta
        } else if let n = next {
            kind = .upNext; eyebrow = "Up next"; name = n.name
            meta = "\(minutes) · \(n.exercises) \(n.exercises == 1 ? "exercise" : "exercises")"; mediumMeta = details
        } else {
            kind = .nothing; eyebrow = "Nothing planned"; name = "Ask your assistant"
            let met = weekTarget.map { doneCount >= $0 } ?? false
            meta = met ? "for next week’s plan" : "for this week’s plan"; mediumMeta = meta
        }
    }

    /// Lock screen, rectangular: first line.
    var lockHeading: String {
        switch kind {
        case .training: "Today"
        case .rest: meta.components(separatedBy: " · ").first ?? "Next"
        default: eyebrow
        }
    }

    /// Lock screen, one line.
    var inline: String {
        switch kind {
        case .training: "Today · \(name) · \(meta.components(separatedBy: " · ").first ?? "")"
        case .rest: "\(meta.components(separatedBy: " · ").first ?? "Next") · \(name)"
        case .doneToday: "Done · \(countLine)"
        case .inProgress: "In progress · \(name)"
        case .upNext: "Up next · \(name)"
        case .nothing: "Nothing planned"
        case .notSetUp: "Open OpenWeights"
        }
    }
}

/// Eyebrow, name (2 lines), meta: the top of the small and the left of the medium.
struct HomeHeading: View {
    let s: HomeState
    var medium = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if s.kind == .doneToday { Image(systemName: "checkmark").font(.caption2.weight(.heavy)) }
                Text(s.eyebrow).font(.caption.weight(.bold)).lineLimit(1)
            }
            .foregroundStyle([.rest, .nothing, .notSetUp].contains(s.kind) ? homeGrey : homeVolt)
            .widgetAccentable()
            Text(s.name).font(.title3.weight(.heavy)).foregroundStyle(.white).lineLimit(2).padding(.top, 1)
            if s.kind == .inProgress, let since = s.since {
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                    .font(.footnote).monospacedDigit().foregroundStyle(homeGrey)
            } else {
                Text(medium ? s.mediumMeta : s.meta).font(.footnote).foregroundStyle(homeGrey).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SmallHome: View {
    let s: HomeState
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeHeading(s: s)
            Spacer(minLength: 4)
            Text(s.kind == .inProgress ? "Resume ›" : s.kind == .notSetUp ? "" : s.targetMet ? (s.streakLine ?? s.countLine) : s.countLine)
                .font(.footnote.weight(.bold)).foregroundStyle(.white).lineLimit(1)
        }
    }
}

struct MediumHome: View {
    let s: HomeState
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HomeHeading(s: s, medium: true)
                Spacer(minLength: 4)
                Text(s.kind == .inProgress ? "Resume ›" : s.gym ?? "")
                    .font(.footnote.weight(s.kind == .inProgress ? .bold : .regular))
                    .foregroundStyle(s.kind == .inProgress ? .white : homeGrey).lineLimit(1)
            }
            Rectangle().fill(homeLine).frame(width: 1)
            VStack(alignment: .leading, spacing: 8) {
                Text("This week").font(.caption.weight(.semibold)).foregroundStyle(homeGrey)
                WeekDots(week: s.week, today: s.todayIndex)
                Spacer(minLength: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.target.map { s.targetMet ? "\(s.done) of \($0) · done" : "\(s.done) of \($0)" } ?? "\(s.done)")
                        .font(.headline.weight(.heavy)).monospacedDigit()
                        .foregroundStyle(s.targetMet ? homeDone : .white).widgetAccentable(s.targetMet)
                    Text(s.streakLine ?? "this week").font(.caption).foregroundStyle(homeGrey)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Monday to Sunday: done filled, planned a ring, rest a small dot; today's letter bold and
/// underlined. Shapes, not colours alone, so it reads tinted too.
struct WeekDots: View {
    let week: [WidgetSummary.DayState]
    let today: Int
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(["M", "T", "W", "T", "F", "S", "S"][i]).font(.system(size: 11, weight: i == today ? .heavy : .semibold))
                        .foregroundStyle(i == today ? .white : homeGrey)
                    Group {
                        switch week[safe: i] ?? .rest {
                        case .done: Circle().fill(homeDone).widgetAccentable()
                        case .planned: Circle().strokeBorder(homeVolt, lineWidth: 2).widgetAccentable()
                        case .rest: Circle().fill(homeMark).frame(width: 5, height: 5)
                        }
                    }
                    .frame(width: 13, height: 13)
                    Capsule().fill(i == today ? Color.white : .clear).frame(width: 9, height: 2)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(zip(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"], week)
            .map { "\($0) \($1 == .done ? "trained" : $1 == .planned ? "planned" : "rest")" }.joined(separator: ", "))
    }
}

struct RectangularHome: View {
    let s: HomeState
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(s.lockHeading, systemImage: s.kind == .doneToday ? "checkmark" : "dumbbell.fill")
                .font(.caption.weight(.heavy)).widgetAccentable()
            Text(s.name).font(.headline).lineLimit(1)
            Text(s.kind == .inProgress ? "Tap to resume" : [s.kind == .training || s.kind == .upNext ? s.meta.components(separatedBy: " · ").first : nil, s.countLine]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CircularHome: View {
    let s: HomeState
    var body: some View {
        if let target = s.target, target > 0 {
            Gauge(value: Double(min(s.done, target)), in: 0...Double(target)) {
                Text("Week")
            } currentValueLabel: {
                Text("\(s.done)/\(target)").monospacedDigit()
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .accessibilityLabel("\(s.done) of \(target) workouts this week")
        } else {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(s.streak)").font(.title2.weight(.heavy)).monospacedDigit()
                    Text("WKS").font(.system(size: 9, weight: .bold))
                }
            }
            .accessibilityLabel("\(s.streak) weeks in a row")
        }
    }
}

extension WidgetSummary {
    /// For the widget gallery.
    static let sample = WidgetSummary(
        next: .init(name: "Lower A", day: WidgetDays().day(.now), detail: "Week 2 of 6", minutes: 50, exercises: 6, gym: "Home garage"),
        inProgress: nil, inProgressSince: nil, lastWorkoutDay: nil, weekStart: WidgetDays().weekStart(.now),
        week: [.done, .done, .rest, .planned, .rest, .planned, .rest], target: 4, streak: 5, asOf: .now,
        grid: .init(program: "Strength Block", subtitle: "Week 3 of 8, accumulation", week: 3, weeks: 8,
                    firstMonday: WidgetDays().day(WidgetDays().calendar.date(byAdding: .day, value: -14, to: WidgetDays().date(WidgetDays().weekStart(.now)) ?? .now) ?? .now),
                    days: "ddrdrdr" + "drddmdr" + "ddp" + "prpr" + String(repeating: "pprprpr", count: 5),
                    done: 9, total: 32, missed: 1, next: "Upper B"))
}
