import SwiftUI
import WidgetKit

/// Next up (#14): the next session and what you'll load first, the plates drawn. Medium adds
/// the first three lifts and Start. Follows light and dark.
struct NextUpWidgetView: View {
    @Environment(\.widgetFamily) private var envFamily
    let summary: WidgetSummary?
    let date: Date
    var size: WidgetFamily? = nil

    var body: some View {
        if let s = summary, let running = s.inProgress {
            VStack(alignment: .leading, spacing: 4) {
                WTag(text: "In progress")
                Text(running).font(.system(size: 20, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text).lineLimit(2).minimumScaleFactor(0.7)
                if let since = s.inProgressSince {
                    Text(since, style: .timer).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(WColor.secondary)
                }
                Spacer(minLength: 0)
                Link(destination: URL(string: "openweights://start")!) { WButton(text: "Resume") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let s = summary, let next = s.next {
            switch size ?? envFamily {
            case .systemMedium: medium(next)
            default: small(next)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                WTag(text: "Nothing planned", ink: true)
                Text("Ask your assistant").font(.system(size: 17, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                    .lineLimit(2).minimumScaleFactor(0.7)
                Text(summary == nil ? "Open the app to set this up" : "for this week's plan").font(.caption).foregroundStyle(WColor.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    func dayTag(_ next: WidgetSummary.Next) -> some View {
        let label = next.day.map { WidgetDays().relative($0, now: date) } ?? "Up next"
        return WTag(text: label, ink: label != "Today")
    }

    func head(_ next: WidgetSummary.Next) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            dayTag(next)
            Text(next.name).font(.system(size: 19, weight: .heavy).width(.expanded)).foregroundStyle(WColor.text)
                .lineLimit(2).minimumScaleFactor(0.6)
            Text("\(next.exercises) \(next.exercises == 1 ? "exercise" : "exercises"), \(next.minutes) min").font(.caption.weight(.semibold))
                .foregroundStyle(WColor.secondary).lineLimit(1)
        }
    }

    func small(_ next: WidgetSummary.Next) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            head(next)
            Spacer(minLength: 4)
            if let lift = next.lifts?.first {
                Text(lift.name).font(.caption.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1)
                HStack(alignment: .bottom) {
                    Text(lift.load ?? lift.dose).font(.system(size: lift.load == nil ? 18 : 24, weight: .heavy).width(.expanded))
                        .foregroundStyle(WColor.text).lineLimit(1).minimumScaleFactor(0.5)
                    Spacer(minLength: 4)
                    WEquipment(lift: lift, scale: 0.3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(next))
    }

    func medium(_ next: WidgetSummary.Next) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                head(next)
                Spacer(minLength: 4)
                Link(destination: URL(string: "openweights://start")!) { WButton(text: "Start") }
                    .accessibilityLabel("Start \(next.name)")
            }
            .frame(width: 118, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            VStack(spacing: 0) {
                ForEach(Array((next.lifts ?? []).prefix(3).enumerated()), id: \.offset) { _, lift in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(lift.name).font(.caption.weight(.bold)).foregroundStyle(WColor.text).lineLimit(1)
                            Text([lift.dose, lift.load].compactMap { $0 }.joined(separator: ", ")).font(.caption2.weight(.semibold))
                                .monospacedDigit().foregroundStyle(WColor.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        WEquipment(lift: lift, scale: 0.26)
                    }
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .top) { Rectangle().fill(WColor.hairline).frame(height: 1) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(next))
        }
    }

    func spoken(_ next: WidgetSummary.Next) -> String {
        let lifts = (next.lifts ?? []).map { l in [l.name, l.dose, l.load.map { $0.hasPrefix("pin") ? $0 : "\($0) \(l.unit)" }].compactMap { $0 }.joined(separator: ", ") }
        return ([next.day.map { WidgetDays().relative($0, now: date) } ?? "Up next", next.name] + lifts).joined(separator: ". ")
    }
}

/// The week as a ring on the Lock Screen: workouts done of the week's plan or target.
struct LockWeekView: View {
    let summary: WidgetSummary?

    var body: some View {
        let week = summary?.week ?? []
        let done = week.filter { $0 == .done }.count
        let total = max(done, summary?.target ?? (done + week.filter { $0 == .planned }.count), 1)
        Gauge(value: Double(done), in: 0...Double(total)) {
            Text("Week")
        } currentValueLabel: {
            VStack(spacing: -2) {
                Text("\(done)").font(.system(size: 20, weight: .heavy).width(.expanded))
                Text("of \(total)").font(.system(size: 9, weight: .bold))
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
        .accessibilityLabel("\(done) of \(total) workouts this week")
    }
}

/// The next lift on the Lock Screen: what to load, without unlocking.
struct LockNextView: View {
    let summary: WidgetSummary?
    let date: Date

    var body: some View {
        if let next = summary?.next {
            let lift = next.lifts?.first
            let day = next.day.map { WidgetDays().relative($0, now: date) } ?? "Next"
            VStack(alignment: .leading, spacing: 0) {
                Text("\(day): \(next.name)").font(.system(size: 13, weight: .bold)).lineLimit(1).widgetAccentable()
                if let lift {
                    Text(lift.load.map { l in l.hasPrefix("pin") ? l.capitalized : "\(l) × \(lift.reps ?? "")" } ?? lift.dose)
                        .font(.system(size: 20, weight: .heavy).width(.expanded)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(lift.name + (next.exercises > 1 ? ", then \(next.exercises - 1) more" : ""))
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                } else {
                    Text("\(next.exercises) \(next.exercises == 1 ? "exercise" : "exercises"), \(next.minutes) min").font(.system(size: 13, weight: .semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading) {
                Text("Nothing planned").font(.system(size: 14, weight: .bold))
                Text("Ask your assistant").font(.system(size: 12, weight: .semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WButton: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.bold)).foregroundStyle(WColor.onAccent)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(WColor.accent, in: Capsule())
            .widgetAccentable()
    }
}

// MARK: Drawings (the widget can't use the app's; these follow the same rules)

/// What a lift loads: plates on a bar or horn, a dumbbell, a kettlebell, a stack.
struct WEquipment: View {
    let lift: WidgetSummary.Lift
    var scale: CGFloat = 0.3

    var body: some View {
        Group {
            switch lift.kind {
            case "bar", "horn": WBar(plates: lift.plates ?? [], kg: lift.kg, horn: lift.kind == "horn", scale: scale)
            case "dumbbells":
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 3).fill(WColor.iron).frame(width: 34 * scale, height: 62 * scale)
                    Rectangle().fill(WColor.steel).frame(width: 40 * scale, height: 14 * scale)
                    RoundedRectangle(cornerRadius: 3).fill(WColor.iron).frame(width: 34 * scale, height: 62 * scale)
                }
            case "kettlebell":
                ZStack {
                    Circle().stroke(WColor.iron, lineWidth: 12 * scale).frame(width: 70 * scale).offset(y: -28 * scale)
                    Circle().fill(WColor.iron).frame(width: 100 * scale).offset(y: 14 * scale)
                }
                .frame(width: 110 * scale, height: 130 * scale)
            case "stack":
                HStack(spacing: 3 * scale * 3) {
                    VStack(spacing: 2) {
                        ForEach(0..<5, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 1).strokeBorder(WColor.stroke, lineWidth: 0.8).frame(width: 150 * scale, height: 6)
                        }
                    }
                    Circle().fill(WColor.iron).frame(width: 7, height: 7)
                }
            default: EmptyView()
            }
        }
        .accessibilityHidden(true)
    }
}

/// One end of a bar (or a plate-loaded horn) with its plates in competition colours.
struct WBar: View {
    let plates: [Double]
    let kg: Bool
    var horn = false
    var scale: CGFloat = 0.3
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 1) {
            if horn {
                RoundedRectangle(cornerRadius: 2).fill(WColor.iron).frame(width: 30 * scale, height: 50 * scale)
            } else {
                Capsule().fill(WColor.steel).frame(width: 60 * scale, height: 10 * scale)
            }
            RoundedRectangle(cornerRadius: 1).fill(WColor.steel).frame(width: 7 * scale, height: 26 * scale)
            ForEach(Array(plates.enumerated()), id: \.offset) { _, p in
                let (h, w, color) = WPlate.look(p, kg: kg)
                RoundedRectangle(cornerRadius: 2 * scale * 3)
                    .fill(color)
                    .overlay { RoundedRectangle(cornerRadius: 2 * scale * 3).strokeBorder(WColor.edge, lineWidth: 1) }
                    .frame(width: w * scale, height: 130 * h * scale)
                    .widgetAccentable()
            }
            RoundedRectangle(cornerRadius: 1).fill(WColor.steel).frame(width: 16 * scale, height: 14 * scale)
        }
    }
}

/// Competition plate colours and sizes (the app's PlateStyle).
enum WPlate {
    static func look(_ w: Double, kg: Bool) -> (CGFloat, CGFloat, Color) {
        let lb = kg ? w * 2.2046 : w
        let size: (CGFloat, CGFloat) = lb >= 50 ? (1, 22) : lb >= 40 ? (1, 20) : lb >= 30 ? (1, 18) : lb >= 20 ? (1, 16) : lb >= 9 ? (0.8, 13) : lb >= 4.5 ? (0.55, 10) : (0.42, 8)
        let color: Color = kg
            ? (w >= 25 ? WColor.red : w >= 20 ? WColor.blue : w >= 15 ? WColor.yellow : w >= 10 ? WColor.green : w >= 5 ? WColor.white : WColor.steel)
            : (w >= 55 ? WColor.red : w >= 45 ? WColor.blue : w >= 35 ? WColor.yellow : w >= 25 ? WColor.green : w >= 10 ? WColor.white : WColor.steel)
        return (size.0, size.1, color)
    }
}
