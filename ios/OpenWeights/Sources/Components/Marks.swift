import OpenWeightsKit
import SwiftUI

/// Done, planned and missed, by shape (no words): the same everywhere a day or a session shows
/// its state. Done is a cyan disc with a tick, today a thick cyan ring, planned a thin ink ring,
/// missed a dashed ring, a rest day a dot (inside the ring when it's today). A stretch-only day
/// is a small cyan dot, a planned stretch a small ring (inside today's ring on the day).
enum DayMark {
    case done, planned, missed, today, rest, restToday, stretched, stretchPlanned, stretchToday

    @MainActor @ViewBuilder func view(size: CGFloat = 28) -> some View {
        switch self {
        case .done:
            ZStack {
                Circle().fill(Palette.done)
                Image(systemName: "checkmark").font(.system(size: size * 0.42, weight: .heavy)).foregroundStyle(Palette.onDone)
            }
            .frame(width: size, height: size)
        case .planned: Circle().strokeBorder(Palette.text, lineWidth: 2).frame(width: size, height: size)
        case .missed: Circle().strokeBorder(Palette.secondary, style: StrokeStyle(lineWidth: 2, dash: [3, 3])).frame(width: size, height: size)
        case .today: Circle().strokeBorder(Palette.accent, lineWidth: max(3, size * 0.14)).frame(width: size, height: size)
        case .stretched:
            Circle().fill(Palette.accent).frame(width: 12, height: 12).frame(width: size, height: size)
        case .stretchPlanned, .stretchToday:
            ZStack {
                if self == .stretchToday { Circle().strokeBorder(Palette.accent, lineWidth: max(3, size * 0.14)) }
                Circle().strokeBorder(Palette.text, lineWidth: 2).frame(width: 14, height: 14)
            }
            .frame(width: size, height: size)
        case .rest, .restToday:
            ZStack {
                if self == .restToday { Circle().strokeBorder(Palette.accent, lineWidth: max(3, size * 0.14)) }
                Circle().fill(Palette.tertiary).frame(width: 5, height: 5)
            }
            .frame(width: size, height: size)
        }
    }
}

/// The cyan tick disc for done.
struct DoneMark: View {
    var size: CGFloat = 28
    var body: some View { DayMark.done.view(size: size).accessibilityHidden(true) }
}

/// The tick at the end of the chosen row in a list of choices (a day, a voice, a backup).
struct SelectedCheck: View {
    var body: some View {
        Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Palette.accentText)
            .accessibilityHidden(true)
    }
}

/// A settings row's icon and title in ink, so a Form's cyan tint stays on what you act on.
struct RowLabel: View {
    let title: String
    let icon: String
    init(_ title: String, systemImage: String) { self.title = title; self.icon = systemImage }
    var body: some View { Label(title, systemImage: icon).foregroundStyle(Palette.text) }
}

/// Segments of a run of steps: reached ones solid cyan, the rest outlined (onboarding's steps,
/// a program's weeks).
struct StepBar: View {
    let count: Int
    let filled: Int
    var height: CGFloat = 5
    var spacing: CGFloat = 4
    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<max(count, 1), id: \.self) { k in
                Capsule().fill(k < filled ? Palette.accent : .clear)
                    .overlay { if k >= filled { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) } }
                    .frame(height: height)
            }
        }
    }
}

/// "Mon" over "14": a day at the start of a row.
struct DateColumn: View {
    @Environment(AppModel.self) private var model
    let day: String
    var dim = false
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 44

    var body: some View {
        let date = model.calendar.date(day)
        let today = day == model.today
        VStack(alignment: .leading, spacing: 0) {
            Text(date?.formatted(.dateTime.weekday(.abbreviated)) ?? "").font(.caption.weight(.bold))
                .foregroundStyle(today ? Palette.accentText : Palette.secondary)
            Text(date?.formatted(.dateTime.day()) ?? "").font(.title3.weight(.bold)).monospacedDigit()
                .foregroundStyle(dim ? Palette.secondary : Palette.text)
        }
        .frame(width: width, alignment: .leading)
    }
}

/// A number over its label. One style for every stat in the app.
struct Stat: View {
    let value: String
    let label: String
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.stamped(min(size, 56))).monospacedDigit().foregroundStyle(Palette.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Stats side by side, stacked at the largest text sizes.
struct StatsRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout { content }
    }
}

/// "Today, week 1 of 8": what a screen is about, bold, then where in the program, grey.
struct StateLine: View {
    let lead: String
    var rest: String? = nil
    var color: Color = Palette.accentText
    var body: some View {
        (Text(lead).foregroundStyle(color) + Text(rest.map { ", \($0)" } ?? "").fontWeight(.medium).foregroundStyle(Palette.secondary))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A screen's big stamped title ("Strength B", "Rest", "Ask your assistant").
struct HeroTitle: View {
    let text: String
    var size: CGFloat = 52
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1
    init(_ text: String, size: CGFloat = 52) { self.text = text; self.size = size }
    var body: some View {
        Text(text).font(.stamped(size * scale)).foregroundStyle(Palette.text)
            .lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A glass bar floating over the content, holding the screen's main button.
struct GlassFooter<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content }
            .padding(10)
            .glassEffect(.regular, in: .rect(cornerRadius: 40))
            .padding(.horizontal, 14).padding(.bottom, 6)
    }
}

/// "Assistant" over its note: ink, with a glyph, never a color (blue is a plate). Long notes
/// show three lines and More.
struct AssistantNote: View {
    let text: String
    var expandable = false
    @State private var open = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "text.bubble").font(.body.weight(.semibold)).foregroundStyle(Palette.text).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Assistant").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                Text(text).font(.callout.weight(.medium)).foregroundStyle(Palette.text)
                    .lineLimit(open || type.isAccessibilitySize ? nil : 3)
                if expandable && !open && text.count > 110 {
                    Button("More") { withAnimation(.snappy) { open = true } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).underline()
                        .frame(minHeight: 44).padding(.vertical, -8)
                }
            }
            Spacer(minLength: 0)
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// On/off in chalk and ink: iOS's white knob vanishes on a chalk track. A tap on the row,
/// not a Button (a Button in a Form row adds height); 28 pt like iOS 26's switch.
struct ChalkToggleStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        let flip = { withAnimation(.snappy(duration: 0.2)) { configuration.isOn.toggle() } }
        return HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Palette.accent : Palette.well)
                Circle().fill(configuration.isOn ? Palette.onAccent : Palette.steel).padding(2.5)
            }
            .frame(width: 52, height: 28)
            .padding(.vertical, -3)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: flip)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isButton, .isToggle])
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAction { flip() }
    }
}

/// Two or three choices in a well, the chosen one solid ("lb, mi | kg, km").
struct SegmentSwitch<Value: Hashable>: View {
    let options: [(label: String, value: Value)]
    let selected: Value
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selected
                Button { pick(o.value) } label: {
                    Text(o.label).font(.subheadline.weight(on ? .bold : .semibold))
                        .foregroundStyle(on ? Palette.onAccent : Palette.text)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .background(on ? Palette.accent : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Palette.well, in: Capsule())
    }
}

/// The range of a progress screen, as a toolbar menu: "12 months".
struct RangeMenu: View {
    @Binding var range: ProgressRange
    var body: some View {
        Menu {
            Picker("Range", selection: $range) { ForEach(ProgressRange.allCases) { Text($0.label).tag($0) } }
        } label: { Text(range.label).font(.subheadline.weight(.semibold)) }
            .accessibilityLabel("Range: \(range.label)")
    }
}
