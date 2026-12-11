import SwiftUI
import UIKit

/// "Iron & Volt": graphite surfaces, one volt accent kept for the primary action and
/// done states, big tabular numbers. Every color adapts to light and dark mode.
enum Palette {
    /// Screen background.
    static let ground = dynamic(light: 0xF2F3F5, dark: 0x0B0C0E)
    /// Cards.
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x16181C)
    /// Rows and tiles inside a card; the current set.
    static let raised = dynamic(light: 0xF0F1F4, dark: 0x1F2228)
    /// Input wells, idle buttons.
    static let well = dynamic(light: 0xE6E8EC, dark: 0x2A2E35)
    static let hairline = dynamic(light: 0xDDE0E5, dark: 0x2A2E35)
    /// Edges of inputs and buttons you tap: at least 3:1 against the card.
    static let stroke = dynamic(light: 0x8A9099, dark: 0x646B76)

    static let text = dynamic(light: 0x0B0C0E, dark: 0xF4F5F6)
    /// Secondary text: at least 4.5:1 on every surface above.
    static let secondary = dynamic(light: 0x545A64, dark: 0xA3A9B3)
    /// Captions and column labels: at least 4.5:1 on ground, surface and raised.
    static let tertiary = dynamic(light: 0x60666F, dark: 0x8F96A1)

    /// The volt fill for primary buttons and done ticks. Text on it is `onVolt`.
    static let volt = Color(hex: 0xC8F25A)
    static let onVolt = Color(hex: 0x0B0C0E)
    /// Volt as text or an icon on a surface: darker in light mode so it stays readable.
    static let voltText = dynamic(light: 0x4A7300, dark: 0xC8F25A)
    /// Chart bars and dots that aren't the highlight: 3:1+ against cards in both modes.
    static let chartMark = dynamic(light: 0x7D838D, dark: 0x7A818C)
    static let danger = dynamic(light: 0xC4321F, dark: 0xFF8A7A)
    static let warning = dynamic(light: 0x9A5B00, dark: 0xFFB35C)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

// MARK: Building blocks

extension View {
    /// A rounded card on the screen background.
    func card(padding: CGFloat = 16, radius: CGFloat = 26) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Screen background for scrolling screens.
    func screenBackground() -> some View {
        self.background(Palette.ground.ignoresSafeArea())
    }
}

/// Small caps label above a group ("THIS WEEK", "EQUIPMENT").
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.footnote.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(Palette.tertiary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Section heading inside a scrolling screen.
struct SectionTitle: View {
    let text: String
    var trailing: AnyView?
    init(_ text: String, trailing: AnyView? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.title3.bold()).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, 4)
    }
}

/// The one big volt button per screen.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 56
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Palette.onVolt)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Palette.volt.opacity(enabled ? 1 : 0.4), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// Outlined secondary action.
struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 50
    var fill = false
    /// A brighter edge, to tell it from a quieter neighbour at a glance (Next interval).
    var emphasized = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .secondaryCapsule(height: height, fill: fill, emphasized: emphasized)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    /// The outlined capsule of secondary buttons, also for `Menu` labels so a menu button
    /// matches the buttons beside it (#8).
    func secondaryCapsule(height: CGFloat = 50, fill: Bool = false, emphasized: Bool = false, color: Color = Palette.text) -> some View {
        self.font(.body.weight(.semibold))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(fill ? Palette.well : .clear, in: Capsule())
            .overlay {
                if !fill { Capsule().strokeBorder(emphasized ? Palette.text : Palette.stroke, lineWidth: emphasized ? 1.5 : 1) }
            }
            .contentShape(Capsule())
    }
}

/// A selectable capsule (goals, equipment).
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                if configuration.isOn { Image(systemName: "checkmark").font(.footnote.weight(.bold)) }
                configuration.label
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .foregroundStyle(configuration.isOn ? Palette.onVolt : Palette.text)
            .background(configuration.isOn ? Palette.volt : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(configuration.isOn ? Palette.volt : Palette.hairline) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// A short status capsule ("Default", "From assistant").
struct Badge: View {
    let text: String
    var prominent = false
    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(prominent ? Palette.onVolt : Palette.secondary)
            .background(prominent ? Palette.volt : Palette.raised, in: Capsule())
    }
}

/// A number with a label under it.
struct StatTile: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.footnote).foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A flowing row of views that wraps to new lines (chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var r = rows[rows.count - 1]
            r.width += (r.indices.isEmpty ? 0 : spacing) + size.width
            r.height = max(r.height, size.height)
            r.indices.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }
}
