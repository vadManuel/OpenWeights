import SwiftUI
import WidgetKit

/// The Program widget (#14): the whole block as a grid of days, one column per week. Done
/// days are green, missed ones dashed, today a violet ring, planned ones outlined. Without a
/// program it shows the last 8 weeks. Follows light and dark; reads by shape when tinted.
struct ProgramWidgetView: View {
    @Environment(\.widgetFamily) private var envFamily
    let summary: WidgetSummary?
    let date: Date
    /// The app's widget gallery says which size to draw.
    var size: WidgetFamily? = nil

    var body: some View {
        if let g = summary?.grid {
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

    // MARK: Small: the week you're in, as a bar of weeks

    func small(_ g: WidgetSummary.Grid) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            WTag(text: g.program == nil ? "Last 8 weeks" : "Program", ink: true)
            if let week = g.week, let weeks = g.weeks {
                Text("Week \(week)").font(.system(size: 24, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(g.subtitle.replacingOccurrences(of: "Week \(week) ", with: "")).font(.caption.weight(.semibold))
                    .foregroundStyle(WColor.secondary).lineLimit(2)
                HStack(spacing: 3) {
                    ForEach(1...max(1, weeks), id: \.self) { w in
                        Capsule().fill(w < week ? WColor.text : w == week ? WColor.accent : .clear)
                            .overlay { if w > week { Capsule().strokeBorder(WColor.stroke, lineWidth: 1.5) } }
                            .frame(height: 6)
                            .widgetAccentable(w == week)
                    }
                }
                .padding(.top, 4)
            } else {
                Text("\(g.done)").font(.system(size: 30, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                Text(g.subtitle).font(.caption.weight(.semibold)).foregroundStyle(WColor.secondary)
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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        ZStack {
            switch state {
            case "d": shape.fill(WColor.done).widgetAccentable()
            case "m": shape.strokeBorder(WColor.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.5]))
            case "p": shape.strokeBorder(WColor.stroke, lineWidth: 1.5)
            default: Circle().fill(WColor.stroke).frame(width: 3, height: 3)
            }
            if isToday { shape.strokeBorder(WColor.accent, lineWidth: 2.5).widgetAccentable() }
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
            .foregroundStyle(ink ? WColor.ground : .white)
            .background(ink ? WColor.text : WColor.accent, in: RoundedRectangle(cornerRadius: 2))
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
    static let accent = dynamic(0x6E36D9, 0xA68AF5)
    static let done = dynamic(0x1B7A47, 0x4CC082)
    static let onAccent = dynamic(0xFFFFFF, 0x17191C)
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
