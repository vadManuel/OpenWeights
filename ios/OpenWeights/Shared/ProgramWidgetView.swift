import SwiftUI
import WidgetKit

/// The Training widget (#14). With a program: the program, the week you're in as days (small)
/// and the whole block as a grid of days (medium). Without one: this week (small), and the
/// next workout beside the last 8 weeks (medium). Done days are cyan discs with a tick, missed
/// ones dashed, today a thick cyan ring, planned ones a thin ring, as in the app. Follows light and dark; reads by shape when tinted.
struct ProgramWidgetView: View {
    @Environment(\.widgetFamily) private var envFamily
    let summary: WidgetSummary?
    let date: Date
    /// The app's widget gallery says which size to draw.
    var size: WidgetFamily? = nil

    var body: some View {
        if let s = summary, let g = s.grid, g.program == nil {
            switch size ?? envFamily {
            case .systemMedium: weekMedium(s, g)
            default: weekSmall(s, g)
            }
        } else if let g = summary?.grid {
            switch size ?? envFamily {
            case .systemMedium: medium(g)
            default: small(g)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("OpenWeights").font(.caption.weight(.bold)).foregroundStyle(WColor.secondary)
                Text("Open the app").font(.headline).foregroundStyle(WColor.text)
                Text("to set up this widget").font(.caption).foregroundStyle(WColor.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: No program: this week, and the next workout beside the last 8 weeks

    func weekCounts(_ s: WidgetSummary) -> (done: Int, of: Int) {
        let done = s.week.filter { $0 == .done }.count
        return (done, max(done, s.target ?? (done + s.week.filter { $0 == .planned }.count)))
    }

    func nextLine(_ s: WidgetSummary) -> String? {
        guard let next = s.next else { return nil }
        let day = next.day.map { WidgetDays().relative($0, now: date) }
        return next.name + (day.map { " " + ($0 == "Today" || $0 == "Tomorrow" ? $0.lowercased() : "on " + $0) } ?? "")
    }

    func weekSmall(_ s: WidgetSummary, _ g: WidgetSummary.Grid) -> some View {
        let c = weekCounts(s)
        return VStack(alignment: .leading, spacing: 2) {
            Text("This week").font(.caption.weight(.bold)).foregroundStyle(WColor.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(c.done)").font(.system(size: 36, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                if c.of > 0 { Text("of \(c.of)").font(.subheadline.weight(.bold)).foregroundStyle(WColor.secondary) }
            }
            Text(nextLine(s) ?? "Nothing planned").font(.caption.weight(.semibold)).foregroundStyle(WColor.text).lineLimit(2)
            Spacer(minLength: 0)
            WeekDays(grid: g, today: WidgetDays().day(date))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week: \(c.done) of \(c.of) workouts. " + (nextLine(s).map { "Next: \($0)" } ?? "Nothing planned"))
    }

    func weekMedium(_ s: WidgetSummary, _ g: WidgetSummary.Grid) -> some View {
        let c = weekCounts(s)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let next = s.next {
                    let day = next.day.map { WidgetDays().relative($0, now: date) } ?? "Up next"
                    WTag(text: day, ink: day != "Today")
                    Text(next.name).font(.system(size: 17, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                        .lineLimit(2).minimumScaleFactor(0.7)
                    Text("\(next.exercises) \(next.exercises == 1 ? "exercise" : "exercises"), \(next.minutes) min").font(.caption2.weight(.semibold))
                        .foregroundStyle(WColor.secondary).lineLimit(1)
                    if let lift = next.lifts?.first {
                        Text([lift.name, lift.load.map { $0.hasPrefix("pin") ? $0 : "\($0) × \(lift.reps ?? "")" }].compactMap { $0 }.joined(separator: ", "))
                            .font(.caption2.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1).padding(.top, 2)
                    }
                } else {
                    WTag(text: "Nothing planned", ink: true)
                    Text("Ask your assistant").font(.system(size: 16, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                        .lineLimit(2).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                Text("\(c.done) of \(c.of) this week").font(.caption2.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            DayGrid(grid: g, today: WidgetDays().day(date))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((nextLine(s).map { "Next: \($0). " } ?? "Nothing planned. ") + "\(c.done) of \(c.of) this week. Last 8 weeks: \(g.done) days trained.")
    }

    // MARK: Program, small: the week you're in, as its days

    func small(_ g: WidgetSummary.Grid) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            WTag(text: g.program == nil ? "Last 8 weeks" : "Program", ink: true)
            if let week = g.week, g.weeks != nil {
                Text("Week \(week)").font(.system(size: 24, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(g.subtitle.replacingOccurrences(of: "Week \(week) ", with: "")).font(.caption.weight(.semibold))
                    .foregroundStyle(WColor.secondary).lineLimit(2)
                WeekDays(grid: g, today: WidgetDays().day(date)).padding(.top, 6)
            } else {
                Text("\(g.done)").font(.system(size: 30, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                Text(g.subtitle).font(.caption.weight(.semibold)).foregroundStyle(WColor.secondary)
                WeekDays(grid: g, today: WidgetDays().day(date)).padding(.top, 6)
            }
            Spacer(minLength: 0)
            if let next = g.next {
                Text("Next: \(next)").font(.caption.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([g.program, g.subtitle, g.next.map { "Next: \($0)" }].compactMap { $0 }.joined(separator: ". "))
    }

    // MARK: Medium: the grid of days

    func medium(_ g: WidgetSummary.Grid) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                WTag(text: g.program == nil ? "Last 8 weeks" : "Program", ink: true)
                Text(g.program ?? "\(g.done) days").font(.system(size: 17, weight: .heavy).width(.expanded))
                    .foregroundStyle(WColor.text).lineLimit(2).minimumScaleFactor(0.7)
                Text(g.subtitle).font(.caption2.weight(.semibold)).foregroundStyle(WColor.secondary).lineLimit(2)
                Spacer(minLength: 0)
                if g.program != nil {
                    Text("\(g.done) of \(g.total) done" + (g.missed > 0 ? ", \(g.missed) missed" : ""))
                        .font(.caption2.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            DayGrid(grid: g, today: WidgetDays().day(date))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([g.program ?? "Last 8 weeks", g.subtitle, g.program != nil ? "\(g.done) of \(g.total) done, \(g.missed) missed" : nil,
                             g.next.map { "Next: \($0)" }].compactMap { $0 }.joined(separator: ". "))
    }
}

/// Seven days of the week now, Monday to Sunday: the same marks as the grid, with day letters.
struct WeekDays: View {
    let grid: WidgetSummary.Grid
    let today: String

    var body: some View {
        let days = WidgetDays()
        let chars = Array(grid.days)
        let first = days.date(grid.firstMonday) ?? .now
        let start = grid.weekStart.flatMap { days.date($0) } ?? days.date(days.weekStart(days.date(today) ?? .now)) ?? .now
        let offset = days.calendar.dateComponents([.day], from: first, to: start).day ?? 0
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                let date = days.calendar.date(byAdding: .day, value: i, to: start) ?? start
                let k = offset + i
                let isToday = days.day(date) == today
                VStack(spacing: 2) {
                    DayCell(state: k >= 0 && k < chars.count ? chars[k] : "r", isToday: isToday, size: 15)
                    Text(date.formatted(.dateTime.weekday(.narrow))).font(.system(size: 9, weight: isToday ? .heavy : .semibold))
                        .foregroundStyle(isToday ? WColor.accentText : WColor.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Columns of weeks, Monday at the top.
struct DayGrid: View {
    let grid: WidgetSummary.Grid
    let today: String

    var body: some View {
        let chars = Array(grid.days)
        let columns = max(1, (chars.count + 6) / 7)
        let days = WidgetDays()
        let start = days.date(grid.firstMonday) ?? .now
        let cell: CGFloat = columns > 10 ? 9 : columns > 8 ? 11 : 12
        HStack(spacing: 3) {
            ForEach(0..<columns, id: \.self) { c in
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { r in
                        let i = c * 7 + r
                        let day = days.day(days.calendar.date(byAdding: .day, value: i, to: start) ?? start)
                        DayCell(state: i < chars.count ? chars[i] : "r", isToday: day == today, size: cell)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct DayCell: View {
    let state: Character
    let isToday: Bool
    let size: CGFloat

    /// The app's day marks (DayMark), small: done = cyan disc with a tick, today = thick cyan
    /// ring, planned = thin ring, missed = dashed ring, rest = a dot.
    var body: some View {
        ZStack {
            switch state {
            case "d":
                Circle().fill(WColor.done).widgetAccentable()
                Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(WColor.onAccent)
            case "m": Circle().strokeBorder(WColor.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.5]))
            case "s":
                // Stretched, no workout: a small dot, as in the app.
                if isToday { Circle().strokeBorder(WColor.accent, lineWidth: max(2.5, size * 0.16)).widgetAccentable() }
                Circle().fill(WColor.accent).frame(width: size * 0.4, height: size * 0.4).widgetAccentable()
            case "p" where isToday: Circle().strokeBorder(WColor.accent, lineWidth: max(2.5, size * 0.16)).widgetAccentable()
            case "p": Circle().strokeBorder(WColor.text, lineWidth: 1.5)
            default:
                if isToday { Circle().strokeBorder(WColor.accent, lineWidth: max(2.5, size * 0.16)).widgetAccentable() }
                Circle().fill(WColor.stroke).frame(width: 3, height: 3)
            }
        }
        .frame(width: size, height: size)
    }
}

/// A square tag: "Program".
struct WTag: View {
    let text: String
    var ink = false
    var body: some View {
        Text(text).font(.caption2.weight(.bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(ink ? WColor.ground : WColor.onAccent)
            // Small text: on the deeper cyan (the text tone), where white reads well in light mode too.
            .background(ink ? WColor.text : WColor.accentText, in: RoundedRectangle(cornerRadius: 2))
    }
}

/// The app's colours, for the widget (which can't see the app's Palette). Light and dark.
enum WColor {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }
    static let ground = dynamic(0xF3F4F1, 0x1A1B1D)
    static let text = dynamic(0x17191C, 0xECEEEA)
    static let secondary = dynamic(0x5A6067, 0xA9AEB3)
    static let stroke = dynamic(0x7A8086, 0x737980)
    /// The accent, as in the app (cyan, or pink): today, done and Start. Read fresh for each
    /// widget render, so a change shows at the next reload.
    static var accent: Color { Accent.saved.color(.fill) }
    static var done: Color { accent }
    static var onAccent: Color { Accent.saved.color(.onFill) }
    /// The accent as small text (today's weekday letter).
    static var accentText: Color { Accent.saved.color(.text) }
    static let hairline = dynamic(0xC3C7C2, 0x3A3D42)
    static let iron = dynamic(0x2E3136, 0xC9CDD2)
    static let steel = dynamic(0x7A8086, 0x9AA0A6)
    static let edge = dynamic(0x5A6067, 0x737980)
    static let red = dynamic(0xC8323A, 0xE5525A)
    static let blue = dynamic(0x142B70, 0x2B4FB0)
    static let yellow = dynamic(0xE3B21C, 0xEBC03A)
    static let green = dynamic(0x4CB97A, 0x7FD9A3)
    static let white = dynamic(0xFFFFFF, 0xF2F2EE)
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
