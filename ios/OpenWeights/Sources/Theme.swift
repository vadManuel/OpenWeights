import SwiftUI
import UIKit

/// Chalk and ink, no accent hue (owner, Dec 12: violet out, pure black and white). Light mode
/// is the gym whiteboard, dark mode rubber floor and cast iron. The main action and "now" are
/// solid ink (light) or solid chalk (dark); colour keeps one meaning each: green = done,
/// yellow = a personal best, red = errors and deleting, and real competition colours only on
/// drawn plates. Every colour adapts to light and dark mode.
enum Palette {
    /// Screen background: light and dark rubber floor (the flecks are drawn by `RubberFloor`).
    static let ground = dynamic(light: 0xE9EAE7, dark: 0x1A1B1D)
    /// Cards and panels: white / cast iron.
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x2A2D31)
    /// Rows and tiles inside a card; the current set.
    static let raised = dynamic(light: 0xECEDEA, dark: 0x33363B)
    /// Input wells, idle buttons.
    static let well = dynamic(light: 0xE4E6E2, dark: 0x3A3D42)
    static let hairline = dynamic(light: 0xC3C7C2, dark: 0x3A3D42)
    /// Edges of inputs and buttons you tap: at least 3:1 against the card.
    static let stroke = dynamic(light: 0x7A8086, dark: 0x737980)

    static let text = dynamic(light: 0x17191C, dark: 0xECEEEA)
    /// Secondary text: at least 4.5:1 on every surface above.
    static let secondary = dynamic(light: 0x5A6067, dark: 0xA9AEB3)
    /// Captions and column labels: at least 4.5:1 on ground, surface and raised.
    static let tertiary = dynamic(light: 0x5F656C, dark: 0x9EA4AA)

    /// The fill for the main action and "now": solid ink / solid chalk, so no hue competes with
    /// the plates. Text on it is `onAccent`. "Now" next to other ink uses shape (a filled disc,
    /// a thicker edge), never colour alone.
    static let accent = dynamic(light: 0x17191C, dark: 0xECEEEA)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x17191C)
    /// The accent as text or an icon on a surface.
    static let accentText = dynamic(light: 0x17191C, dark: 0xECEEEA)
    /// Done: ticks, trained days. Text on it is `onDone`.
    static let done = dynamic(light: 0x1B7A47, dark: 0x4CC082)
    static let onDone = dynamic(light: 0xFFFFFF, dark: 0x0E0F10)
    /// A personal best, always as a fill with ink text on it.
    static let best = Color(hex: 0xF2C230)
    static let onBest = Color(hex: 0x17191C)
    /// Chart bars and dots that aren't the highlight: 3:1+ against cards in both modes.
    static let chartMark = dynamic(light: 0x7D838D, dark: 0x7A818C)
    static let danger = dynamic(light: 0xC4321F, dark: 0xFF8A7A)
    /// Warnings read as errors: there is no amber, it would look like a yellow plate.
    static let warning = danger

    /// Equipment drawings. Plates in competition colours (the blue deeper in light mode so it
    /// never reads as the accent); everything else is iron.
    static let plateRed = dynamic(light: 0xC8323A, dark: 0xE5525A)
    static let plateBlue = dynamic(light: 0x142B70, dark: 0x2B4FB0)
    static let plateYellow = dynamic(light: 0xE3B21C, dark: 0xEBC03A)
    static let plateGreen = dynamic(light: 0x4CB97A, dark: 0x7FD9A3)
    static let plateWhite = dynamic(light: 0xFFFFFF, dark: 0xF2F2EE)
    static let steel = dynamic(light: 0x7A8086, dark: 0x9AA0A6)
    static let iron = dynamic(light: 0x2E3136, dark: 0xC9CDD2)
    static let onIron = dynamic(light: 0xF3F4F1, dark: 0x1A1B1D)
    /// The edge around light plates and the bar, so they hold their shape on any ground.
    static let edge = dynamic(light: 0x5A6067, dark: 0x0E0F10)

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

    /// Screen background for scrolling screens: the rubber floor.
    func screenBackground() -> some View {
        self.background { RubberFloor().ignoresSafeArea() }
    }
}

/// A small label above a group ("This week", "Equipment"): sentence case, no tracking.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.prefix(1).uppercased() + text.dropFirst().lowercased())
            .font(.subheadline.weight(.semibold))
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

/// The one big accent button per screen: solid, never glass.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 56
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Palette.onAccent)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Palette.accent.opacity(enabled ? 1 : 0.4), in: Capsule())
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
            .foregroundStyle(configuration.isOn ? Palette.onAccent : Palette.text)
            .background(configuration.isOn ? Palette.accent : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(configuration.isOn ? Palette.accent : Palette.stroke) }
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
            .foregroundStyle(prominent ? Palette.onAccent : Palette.secondary)
            .background(prominent ? Palette.accent : Palette.raised, in: Capsule())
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

// MARK: Type

extension Font {
    /// Loads, reps and clocks: SF Pro Expanded, heavy, like the numbers stamped on plates.
    static func stamped(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight).width(.expanded)
    }
}

/// A square-ended tag ("Today", "Set 2 of 4"), like a strip of gym tape.
struct TapeTag: View {
    enum Kind { case accent, ink, best, done, outline }
    let text: String
    var kind: Kind = .accent
    init(_ text: String, _ kind: Kind = .accent) { self.text = text; self.kind = kind }
    var body: some View {
        Text(text)
            .font(.footnote.weight(.bold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(fg)
            .background(bg, in: RoundedRectangle(cornerRadius: 2))
            .overlay { if kind == .outline { RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.text, lineWidth: 1.5) } }
    }
    var fg: Color { switch kind { case .accent: Palette.onAccent; case .ink: Palette.ground; case .best: Palette.onBest; case .done: Palette.onDone; case .outline: Palette.text } }
    var bg: Color { switch kind { case .accent: Palette.accent; case .ink: Palette.text; case .best: Palette.best; case .done: Palette.done; case .outline: .clear } }
}


// MARK: Rubber floor

/// The gym's rubber floor behind every screen (owner, Dec 12): flecked rubber with a seam
/// between tiles, dark or light with the system. It's drawn pinned to the screen, so a band
/// behind bottom buttons lines up with the floor around it. Increase Contrast shows it plain.
struct RubberFloor: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast == .increased {
            Palette.ground
        } else {
            GeometryReader { geo in
                let tile = RubberFloorTile.size
                let origin = geo.frame(in: .global).origin
                let dx = origin.x.truncatingRemainder(dividingBy: tile.width)
                let dy = origin.y.truncatingRemainder(dividingBy: tile.height)
                Image(uiImage: RubberFloorTile.image(dark: scheme == .dark))
                    .resizable(resizingMode: .tile)
                    .frame(width: geo.size.width + tile.width, height: geo.size.height + tile.height)
                    .offset(x: -dx, y: -dy)
            }
            .background(Palette.ground)
            .clipped()
            .accessibilityHidden(true)
        }
    }
}

/// One tile of floor, drawn once per appearance and kept.
@MainActor
enum RubberFloorTile {
    static let size = CGSize(width: 390, height: 460)
    private static var cache: [Bool: UIImage] = [:]

    static func image(dark: Bool) -> UIImage {
        if let hit = cache[dark] { return hit }
        let base = UIColor(hex: dark ? 0x1A1B1D : 0xE9EAE7)
        // Flecks: colour, opacity. A few blue ones, like real gym rubber.
        let flecks: [(UInt32, CGFloat)] = dark
            ? [(0x34383D, 0.9), (0x42464C, 0.6), (0x0F1011, 0.9), (0x50555B, 0.35), (0x2B4FB0, 0.3)]
            : [(0xBFC3C6, 0.9), (0xA9AEB2, 0.7), (0xFFFFFF, 0.9), (0x8E949A, 0.45), (0x7D93C9, 0.35)]
        let radii: [CGFloat] = [0.7, 0.9, 1.1, 1.4, 1.8]
        var rng = SeededRandom(seed: 7)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            base.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let count = Int(size.width * size.height * 0.0046)
            for _ in 0..<count {
                let x = rng.next() * size.width, y = rng.next() * size.height
                let (hex, alpha) = flecks[Int(rng.next() * CGFloat(flecks.count)) % flecks.count]
                let r = radii[Int(rng.next() * CGFloat(radii.count)) % radii.count]
                UIColor(hex: hex).withAlphaComponent(alpha).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
            // The seam between two rubber tiles.
            UIColor(hex: dark ? 0x0F1011 : 0xC9CDD0).withAlphaComponent(dark ? 0.8 : 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 2))
            UIColor(hex: dark ? 0x3A3E44 : 0xFFFFFF).withAlphaComponent(dark ? 0.5 : 0.8).setFill()
            ctx.fill(CGRect(x: 0, y: 2, width: size.width, height: 1))
        }
        cache[dark] = image
        return image
    }
}

/// Small seeded random numbers, so the floor is the same on every launch.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> CGFloat {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return CGFloat(z >> 11) / CGFloat(1 << 53)
    }
}
