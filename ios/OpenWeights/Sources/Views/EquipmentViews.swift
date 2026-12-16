import OpenWeightsKit
import SwiftUI

// Equipment you can see: the barbell with its plates, the dumbbell pair, the kettlebell, the
// machine's weight stack with the pin. Plates are drawn in competition colours (the only
// colour they carry); everything else is iron, so nothing competes with them.

/// Competition plate colours: lb (55 red, 45 blue, 35 yellow, 25 green, 10 white) and kg
/// (25 red, 20 blue, 15 yellow, 10 green, 5 white); smaller change plates are steel.
enum PlateStyle {
    enum Hue { case red, blue, yellow, green, white, steel }

    static func hue(_ w: Double, kg: Bool) -> Hue {
        if kg {
            return w >= 25 ? .red : w >= 20 ? .blue : w >= 15 ? .yellow : w >= 10 ? .green : w >= 5 ? .white : .steel
        }
        return w >= 55 ? .red : w >= 45 ? .blue : w >= 35 ? .yellow : w >= 25 ? .green : w >= 10 ? .white : .steel
    }

    static func color(_ hue: Hue) -> Color {
        switch hue {
        case .red: Palette.plateRed
        case .blue: Palette.plateBlue
        case .yellow: Palette.plateYellow
        case .green: Palette.plateGreen
        case .white: Palette.plateWhite
        case .steel: Palette.steel
        }
    }

    /// White numerals on blue, and on red in light mode; ink on the rest.
    static func numeral(_ hue: Hue, scheme: ColorScheme) -> Color {
        hue == .blue || (hue == .red && scheme == .light) ? .white : Color(hex: 0x17191C)
    }

    /// Every plate's thickness on screen, at scale 1: the same for all, so the numbers fit.
    static let width: CGFloat = 22

    /// Diameter as a share of a full plate; thickness in points at scale 1 (no longer drawn).
    static func size(_ weight: Double, kg: Bool) -> (height: CGFloat, width: CGFloat) {
        let lb = kg ? weight * 2.2046 : weight
        switch lb {
        case 50...: return (1, 22)
        case 40..<50: return (1, 20)
        case 30..<40: return (1, 18)
        case 20..<30: return (1, 16)
        case 9..<20: return (0.8, 13)
        case 4.5..<9: return (0.55, 10)
        default: return (0.42, 8)
        }
    }
}

struct PlateView: View {
    @Environment(\.colorScheme) private var scheme
    let weight: Double
    let kg: Bool
    var scale: CGFloat = 1
    var marked = false

    var body: some View {
        let h = PlateStyle.size(weight, kg: kg).height
        let w = PlateStyle.width // every plate the same width, so every number fits
        let hue = PlateStyle.hue(weight, kg: kg)
        let light = hue == .white || hue == .steel
        RoundedRectangle(cornerRadius: 3 * scale)
            .fill(PlateStyle.color(hue))
            // Dark mode: a grey edge, so deep plates (the blue) hold their shape on rubber.
            .overlay { RoundedRectangle(cornerRadius: 3 * scale).strokeBorder(light ? Palette.edge : scheme == .dark ? Palette.stroke : Color.black.opacity(0.55), lineWidth: 1.5) }
            .frame(width: w * scale, height: 130 * h * scale)
            .overlay {
                if scale >= 0.6 {
                    Text(TrainingMath.number(weight))
                        .font(.stamped(scale >= 1 ? 15 : 11 * scale, weight: .black))
                        .foregroundStyle(PlateStyle.numeral(hue, scheme: scheme))
                        .fixedSize().rotationEffect(.degrees(-90))
                }
            }
            .padding(marked ? 3 : 0)
            .overlay { if marked { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.accent, lineWidth: 3) } }
    }
}

/// One end of a bar: the shaft (its shape says which bar), the sleeve with its plates, inside
/// out. A plate-loaded machine draws its horn instead of a shaft.
struct BarbellView: View {
    let plates: [Double]
    let kg: Bool
    var scale: CGFloat = 1
    var marked: Set<Int> = []
    /// "barbell", "ez_bar", "trap_bar", "smith_machine" or "horn".
    var kind = "barbell"

    var body: some View {
        HStack(spacing: 2 * scale) {
            shaft
            RoundedRectangle(cornerRadius: 2).fill(Palette.steel).overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.edge, lineWidth: 1) }
                .frame(width: 8 * scale, height: 28 * scale)
            ForEach(Array(plates.enumerated()), id: \.offset) { i, p in
                PlateView(weight: p, kg: kg, scale: scale, marked: marked.contains(i))
            }
            RoundedRectangle(cornerRadius: 2).fill(Palette.steel).overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.edge, lineWidth: 1) }
                .frame(width: 18 * scale, height: 16 * scale)
        }
        .accessibilityElement()
        .accessibilityLabel(plates.isEmpty ? "Nothing loaded" : "Each side: " + plates.map { TrainingMath.number($0) }.joined(separator: ", ") + (kg ? " kilograms" : " pounds"))
    }

    @ViewBuilder var shaft: some View {
        switch kind {
        case "ez_bar":
            BarShape.ez.stroke(Palette.steel, style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round, lineJoin: .round))
                .frame(width: 70 * scale, height: 24 * scale)
        case "trap_bar":
            BarShape.trap.stroke(Palette.steel, style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round, lineJoin: .round))
                .frame(width: 70 * scale, height: 44 * scale)
        case "smith_machine":
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.steel).overlay { Capsule().strokeBorder(Palette.edge, lineWidth: 1) }
                    .frame(width: 70 * scale, height: 12 * scale)
                // The machine's rail and the hook that locks the bar.
                RoundedRectangle(cornerRadius: 3).fill(Palette.iron).frame(width: 8 * scale, height: 120 * scale).offset(x: 22 * scale)
                RoundedRectangle(cornerRadius: 2).fill(Palette.iron).frame(width: 18 * scale, height: 8 * scale).offset(x: 17 * scale, y: -14 * scale)
            }
            .frame(width: 70 * scale, height: 120 * scale)
        case "horn":
            RoundedRectangle(cornerRadius: 6 * scale).fill(Palette.iron).frame(width: 40 * scale, height: 60 * scale)
        default:
            Capsule().fill(Palette.steel).overlay { Capsule().strokeBorder(Palette.edge, lineWidth: 1) }
                .frame(width: 70 * scale, height: 12 * scale)
        }
    }
}

/// Bar shapes drawn as lines: the EZ bar's bends, the trap bar's hexagon end.
enum BarShape: Shape {
    case ez, trap
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        switch self {
        case .ez:
            p.move(to: CGPoint(x: 0, y: h / 2))
            for (x, y) in [(0.23, 0.5), (0.34, 0.15), (0.49, 0.85), (0.63, 0.15), (0.74, 0.5), (1.0, 0.5)] {
                p.addLine(to: CGPoint(x: w * x, y: h * y))
            }
        case .trap:
            p.move(to: CGPoint(x: w, y: h * 0.1))
            p.addLine(to: CGPoint(x: w * 0.3, y: h * 0.1))
            p.addLine(to: CGPoint(x: w * 0.08, y: h * 0.5))
            p.addLine(to: CGPoint(x: w * 0.3, y: h * 0.9))
            p.addLine(to: CGPoint(x: w, y: h * 0.9))
            p.move(to: CGPoint(x: w * 0.57, y: h * 0.1))
            p.addLine(to: CGPoint(x: w * 0.57, y: h * 0.9))
        }
        return p
    }
}

/// A dip belt with a plate hanging from its chain, for weighted bodyweight sets.
struct BeltView: View {
    let weight: Double
    let kg: Bool
    var scale: CGFloat = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hue = PlateStyle.hue(weight, kg: kg)
        VStack(spacing: 0) {
            BeltStrap().stroke(Palette.iron, style: StrokeStyle(lineWidth: 10 * scale, lineCap: .round))
                .frame(width: 180 * scale, height: 46 * scale)
            Rectangle().fill(Palette.steel).frame(width: 5 * scale, height: 40 * scale)
            ZStack {
                Circle().fill(PlateStyle.color(hue)).overlay { Circle().strokeBorder(Palette.edge, lineWidth: 2) }
                Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 3).padding(14 * scale)
                Circle().fill(Palette.ground).overlay { Circle().strokeBorder(Palette.edge, lineWidth: 2) }.frame(width: 24 * scale, height: 24 * scale)
                Text(TrainingMath.number(weight)).font(.stamped(20 * scale, weight: .black))
                    .foregroundStyle(PlateStyle.numeral(hue, scheme: scheme)).offset(y: 30 * scale)
            }
            .frame(width: 110 * scale, height: 110 * scale)
            .offset(y: -40 * scale) // the chain runs through the hole
            .padding(.bottom, -40 * scale)
        }
        .accessibilityElement()
        .accessibilityLabel("Dip belt with \(TrainingMath.number(weight)) \(kg ? "kilograms" : "pounds")")
    }
}

struct BeltStrap: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 5, y: r.minY + 5))
        p.addQuadCurve(to: CGPoint(x: r.maxX - 5, y: r.minY + 5), control: CGPoint(x: r.midX, y: r.maxY + 20))
        return p
    }
}

/// A pair of dumbbells with the weight stamped on the heads.
struct DumbbellPairView: View {
    let weight: Double
    var unit = "lb"
    var scale: CGFloat = 1
    var pair = true

    var body: some View {
        VStack(spacing: 12 * scale) {
            one
            if pair { one }
        }
        .accessibilityElement()
        .accessibilityLabel("\(pair ? "A pair of" : "One") \(TrainingMath.number(weight)) \(unit) dumbbell\(pair ? "s" : "")")
    }

    var one: some View {
        HStack(spacing: 0) {
            head
            Capsule().fill(Palette.steel).frame(width: 40 * scale, height: 14 * scale)
            head
        }
    }

    var head: some View {
        RoundedRectangle(cornerRadius: 8 * scale).fill(Palette.iron)
            .frame(width: 34 * scale, height: 62 * scale)
            .overlay {
                if scale >= 0.5 {
                    Text(TrainingMath.number(weight)).font(.stamped(13 * scale, weight: .black))
                        .foregroundStyle(Palette.onIron).fixedSize().rotationEffect(.degrees(-90))
                }
            }
    }
}

/// A kettlebell: a round body with the handle's horns flaring into its shoulders.
struct KettlebellView: View {
    let label: String
    var scale: CGFloat = 1

    var body: some View {
        ZStack {
            KettlebellHandle().stroke(Palette.iron, style: StrokeStyle(lineWidth: 15 * scale, lineCap: .round))
            Circle().fill(Palette.iron).frame(width: 108 * scale, height: 108 * scale).offset(y: 21 * scale)
            if scale >= 0.4 {
                Text(label).font(.stamped(24 * scale, weight: .black)).foregroundStyle(Palette.onIron)
                    .offset(y: 26 * scale).lineLimit(1).minimumScaleFactor(0.5).frame(width: 90 * scale)
            }
        }
        .frame(width: 150 * scale, height: 170 * scale)
        .accessibilityElement()
        .accessibilityLabel("Kettlebell, \(label)")
    }
}

struct KettlebellHandle: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 150, sy = r.height / 170
        var p = Path()
        p.move(to: CGPoint(x: 40 * sx, y: 84 * sy))
        p.addCurve(to: CGPoint(x: 50 * sx, y: 18 * sy), control1: CGPoint(x: 26 * sx, y: 70 * sy), control2: CGPoint(x: 30 * sx, y: 26 * sy))
        p.addLine(to: CGPoint(x: 100 * sx, y: 18 * sy))
        p.addCurve(to: CGPoint(x: 110 * sx, y: 84 * sy), control1: CGPoint(x: 120 * sx, y: 26 * sy), control2: CGPoint(x: 124 * sx, y: 70 * sy))
        return p
    }
}

/// A machine's weight stack: lightest at the top, plates down to the pin are lifted.
struct WeightStackView: View {
    let pin: Double
    /// The pins drawn, lightest first: a window of the stack around the pin.
    let shown: [Double]
    var scale: CGFloat = 1

    /// An even stack: `rows` pins in steps of `step`, the pin near the bottom.
    init(pin: Double, step: Double, rows: Int = 12, scale: CGFloat = 1) {
        let start = max(step, pin - step * Double(rows - 4))
        self.pin = pin
        self.shown = (0..<rows).map { start + Double($0) * step }
        self.scale = scale
    }

    /// Any stack, even or not: its pins' own numbers, lightest first.
    init(pins: [Double], pin: Double, rows: Int = 12, scale: CGFloat = 1) {
        let sorted = pins.sorted()
        let at = sorted.lastIndex { $0 <= pin + 0.001 } ?? 0
        let first = max(0, min(at - (rows - 4), sorted.count - rows))
        self.pin = pin
        self.shown = Array(sorted.dropFirst(first).prefix(rows))
        self.scale = scale
    }

    var body: some View {
        VStack(spacing: 3 * scale) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, v in
                let on = abs(v - pin) < 0.001
                HStack(spacing: 6 * scale) {
                    Text(TrainingMath.number(v)).font(.stamped(13 * scale, weight: on ? .heavy : .semibold))
                        .foregroundStyle(on ? Palette.text : Palette.secondary).frame(width: 40 * scale, alignment: .trailing)
                    RoundedRectangle(cornerRadius: 3).fill(v <= pin + 0.001 ? Palette.iron : Palette.surface)
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.stroke, lineWidth: 1) }
                        .frame(height: 17 * scale)
                    HStack(spacing: 0) {
                        Rectangle().fill(on ? Palette.accent : .clear).frame(width: 18 * scale, height: 4 * scale)
                        Circle().fill(on ? Palette.accent : .clear).frame(width: 12 * scale, height: 12 * scale)
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Weight stack, pin at \(TrainingMath.number(pin))")
    }
}

/// A small stack for lists: a few plates and the pin.
struct MiniStackView: View {
    var body: some View {
        HStack(spacing: 4) {
            VStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5).fill(Palette.surface)
                        .overlay { RoundedRectangle(cornerRadius: 1.5).strokeBorder(Palette.stroke, lineWidth: 0.75) }
                        .frame(width: 52, height: 6)
                }
            }
            Circle().fill(Palette.iron).frame(width: 8, height: 8)
        }
        .accessibilityHidden(true)
    }
}

/// A treadmill at an incline.
struct InclineView: View {
    var scale: CGFloat = 1
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 110
            var ground = Path(); ground.move(to: CGPoint(x: 4 * s, y: 40 * s)); ground.addLine(to: CGPoint(x: 106 * s, y: 40 * s))
            ctx.stroke(ground, with: .color(Palette.stroke), lineWidth: 2)
            var belt = Path(); belt.move(to: CGPoint(x: 8 * s, y: 38 * s)); belt.addLine(to: CGPoint(x: 96 * s, y: 27 * s))
            ctx.stroke(belt, with: .color(Palette.iron), style: StrokeStyle(lineWidth: 7 * s, lineCap: .round))
            var post = Path(); post.move(to: CGPoint(x: 92 * s, y: 28 * s)); post.addLine(to: CGPoint(x: 98 * s, y: 4 * s)); post.addLine(to: CGPoint(x: 106 * s, y: 4 * s))
            ctx.stroke(post, with: .color(Palette.iron), style: StrokeStyle(lineWidth: 4 * s, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 110 * scale, height: 44 * scale)
        .accessibilityHidden(true)
    }
}

/// What a set's load is, physically: the drawing and the words that go with it.
struct LoadPicture {
    /// A kettlebell's unit is set only when it's marked in another unit than the user's.
    enum Kind { case barbell([Double], bar: String), dumbbells(Double, pair: Bool), kettlebell(Double, unit: String? = nil), stack(Double, step: Double),
                machine(Double, pins: [Double]), plateLoaded([Double], sled: Double?), belt(Double), none }

    var isStack: Bool { switch kind { case .stack, .machine: true; default: false } }
    var kind: Kind
    /// "Each side: 45, 45, 25, 2.5", "Pair of 40s", "Pin at 130".
    var words: String?

    init(implement: LoadResolver.Implement?, load: Double?, unit: String, barKind: String? = nil, bodyweight: Bool = false,
         oneDumbbell: Bool = false) {
        // Bodyweight plus a plate on a belt: draw the belt.
        if bodyweight {
            if let load, load > 0 { kind = .belt(load); words = nil } else { kind = .none; words = nil }
            return
        }
        guard let imp = implement, let load else { kind = .none; words = nil; return }
        switch imp {
        case let .barbell(bar, _):
            if let plates = LoadResolver.platesPerSide(load: load, implement: imp) {
                kind = .barbell(plates, bar: barKind ?? "barbell")
                // Say which bar is counted when it isn't the main one: trap and EZ bars and
                // Smith machines weigh differently.
                let name = ["ez_bar": "EZ bar", "trap_bar": "trap bar", "smith_machine": "Smith bar"][barKind ?? ""]
                let on = name.map { " (\(TrainingMath.number(bar))\u{00A0}\(unit) \($0))" } ?? ""
                words = (plates.isEmpty ? "Empty bar" : "Each side: " + plates.map { TrainingMath.number($0) }.joined(separator: ", ")) + on
            } else { kind = .none; words = nil }
        case let .plateLoaded(sled, _):
            if let plates = LoadResolver.platesPerSide(load: load, implement: imp) {
                kind = .plateLoaded(plates, sled: sled)
                words = plates.isEmpty ? "No plates" : "Each horn: " + plates.map { TrainingMath.number($0) }.joined(separator: ", ")
            } else { kind = .none; words = nil }
        case .dumbbells:
            kind = .dumbbells(load, pair: !oneDumbbell)
            words = oneDumbbell ? "One \(TrainingMath.number(load))" : "Pair of \(TrainingMath.number(load))s"
        case .kettlebells: kind = .kettlebell(load); words = "\(TrainingMath.number(load)) \(unit) kettlebell"
        case let .bells(m):
            // As printed on the bell: "16 kg kettlebell" in a pound gym.
            let bell = m.onStack(load)
            kind = .kettlebell(bell, unit: m.unit); words = "\(TrainingMath.number(bell)) \(m.unit) kettlebell"
        case let .stack(step, _): kind = .stack(load, step: step); words = "Pin at \(TrainingMath.number(load))"
        case let .machine(m):
            // In the stack's own numbers: "Pin at 45 + 2.5 kg" on a kilogram stack.
            let setting = m.setting(for: load)
            let pin = setting?.pin ?? m.onStack(load)
            kind = .machine(pin, pins: m.pins)
            let extra = (setting?.addons ?? []).map { " + " + TrainingMath.number($0) }.joined()
            words = "Pin at \(TrainingMath.number(pin))" + extra + (m.unit == unit ? "" : " \(m.unit)")
        case .free: kind = .none; words = nil
        }
    }
}

/// The drawing for a row in a list: small, no numbers on it.
struct EquipmentThumb: View {
    let picture: LoadPicture
    let kg: Bool
    var body: some View {
        switch picture.kind {
        case let .barbell(plates, bar): BarbellView(plates: plates, kg: kg, scale: 0.34, kind: bar == "smith_machine" ? "barbell" : bar)
        case let .plateLoaded(plates, _): BarbellView(plates: plates, kg: kg, scale: 0.34, kind: "horn")
        case let .belt(w): BeltView(weight: w, kg: kg, scale: 0.28)
        case let .dumbbells(w, pair): DumbbellPairView(weight: w, unit: kg ? "kg" : "lb", scale: 0.32, pair: pair)
        case let .kettlebell(w, u): KettlebellView(label: TrainingMath.number(w) + " " + (u ?? (kg ? "kg" : "lb")), scale: 0.28)
        case .stack, .machine: MiniStackView()
        case .none: EmptyView()
        }
    }
}

/// The drawing for a set on screen: large, with the numbers stamped on.
struct EquipmentHero: View {
    let picture: LoadPicture
    let kg: Bool
    let unit: String
    var marked: Set<Int> = []
    var body: some View {
        switch picture.kind {
        case let .barbell(plates, bar) where bar == "barbell" || bar == "smith_machine":
            EdgeBarView(plates: plates, kg: kg, unit: unit, marked: marked)
        case let .barbell(plates, bar): BarbellView(plates: plates, kg: kg, scale: 1.1, marked: marked, kind: bar)
        case let .plateLoaded(plates, _): EdgeBarView(plates: plates, kg: kg, unit: unit, machine: true)
        case let .belt(w): BeltView(weight: w, kg: kg, scale: 1.1)
        case let .dumbbells(w, pair): DumbbellSideView(weight: w, unit: unit, pair: pair)
        case let .kettlebell(w, u): KettlebellView(label: "\(TrainingMath.number(w)) \(u ?? unit)", scale: 1.1)
        case let .stack(pin, step): WeightStackView(pin: pin, step: step, rows: 9, scale: 0.9).frame(width: 190)
        case let .machine(pin, pins): WeightStackView(pins: pins, pin: pin, rows: 9, scale: 0.9).frame(width: 190)
        case .none: EmptyView()
        }
    }
}

/// A bar seen from the side, coming in from the screen's left edge, its plates centred on
/// the screen. A plate-loaded machine draws its frame at the edge and a short horn instead.
struct EdgeBarView: View {
    let plates: [Double]
    let kg: Bool
    let unit: String
    var machine = false
    var marked: Set<Int> = []
    private let scale: CGFloat = 1.1

    var body: some View {
        let pw = PlateStyle.width * scale, gap = 2 * scale
        let group = CGFloat(plates.count) * pw + CGFloat(max(0, plates.count - 1)) * gap
        let height = 130 * scale + 8
        GeometryReader { geo in
            let w = geo.size.width, mid = height / 2
            let x0 = (w - group) / 2
            ZStack(alignment: .topLeading) {
                if machine {
                    RoundedRectangle(cornerRadius: 8).fill(Palette.surface)
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.stroke, lineWidth: 1.5) }
                        .frame(width: max(0, x0 - 44), height: 100 * scale)
                        .offset(x: -8, y: mid - 50 * scale)
                    steel(width: group + 82, height: 16 * scale).offset(x: x0 - 52, y: mid - 8 * scale)
                } else {
                    steel(width: max(0, x0 - 8), height: 12 * scale).offset(x: -10, y: mid - 6 * scale)
                    steel(width: 22 * scale, height: 16 * scale).offset(x: x0 + group + 2, y: mid - 8 * scale)
                }
                steel(width: 8 * scale, height: 28 * scale).offset(x: x0 - 10 * scale, y: mid - 14 * scale)
                HStack(spacing: gap) {
                    ForEach(Array(plates.enumerated()), id: \.offset) { i, p in
                        PlateView(weight: p, kg: kg, scale: scale, marked: marked.contains(i))
                    }
                }
                .frame(width: group, height: height)
                .offset(x: x0)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(plates.isEmpty ? (machine ? "No plates" : "Empty bar")
                            : (machine ? "Each horn: " : "Each side: ") + plates.map { TrainingMath.number($0) }.joined(separator: ", ") + (kg ? " kilograms" : " pounds"))
    }

    func steel(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(Palette.steel)
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.edge, lineWidth: 1) }
            .frame(width: width, height: height)
    }
}

/// One dumbbell, side-on and centred: a knurled handle and an iron head each end with its
/// number running up it. "lb each" under the big number says it's a pair.
struct DumbbellSideView: View {
    let weight: Double
    var unit = "lb"
    var pair = true

    var body: some View {
        HStack(spacing: 0) {
            head
            collar
            Capsule().fill(Palette.steel).overlay { Capsule().strokeBorder(Palette.edge, lineWidth: 1) }
                .frame(width: 84, height: 16)
            collar
            head
        }
        .frame(height: 112)
        .accessibilityElement()
        .accessibilityLabel("\(pair ? "A pair of" : "One") \(TrainingMath.number(weight)) \(unit) dumbbell\(pair ? "s" : "")")
    }

    var collar: some View { RoundedRectangle(cornerRadius: 2).fill(Palette.steel).frame(width: 6, height: 30) }

    var head: some View {
        RoundedRectangle(cornerRadius: 9).fill(Palette.iron)
            .frame(width: 40, height: 104)
            .overlay {
                Text(TrainingMath.number(weight)).font(.stamped(19, weight: .black))
                    .foregroundStyle(Palette.onIron).fixedSize().rotationEffect(.degrees(-90))
            }
    }
}

// MARK: Gym things without a load: drawn the same way, for the gym editor and anywhere else.

/// A cable column (or two): the tower, the pulley at the top, the cable down to a handle.
struct CableColumnView: View {
    var stacks = 1
    var scale: CGFloat = 1
    var body: some View {
        HStack(spacing: 34 * scale) {
            ForEach(0..<max(1, min(2, stacks)), id: \.self) { i in column(mirrored: i == 1) }
        }
        .accessibilityHidden(true)
    }

    func column(mirrored: Bool) -> some View {
        Canvas { ctx, size in
            let s = size.width / 60
            let tower = Path(roundedRect: CGRect(x: 18 * s, y: 2 * s, width: 22 * s, height: 116 * s), cornerRadius: 4 * s)
            ctx.fill(tower, with: .color(Palette.surface))
            ctx.stroke(tower, with: .color(Palette.stroke), lineWidth: 1.5)
            for i in 0..<6 {
                let plate = Path(roundedRect: CGRect(x: 22 * s, y: (70 + Double(i) * 7.5) * s, width: 14 * s, height: 5 * s), cornerRadius: 1.5 * s)
                ctx.fill(plate, with: .color(Palette.iron))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 23 * s, y: 8 * s, width: 12 * s, height: 12 * s)), with: .color(Palette.steel))
            var cable = Path(); cable.move(to: CGPoint(x: 35 * s, y: 14 * s)); cable.addLine(to: CGPoint(x: 54 * s, y: 84 * s))
            ctx.stroke(cable, with: .color(Palette.steel), lineWidth: 1.5)
            ctx.fill(Path(roundedRect: CGRect(x: 48 * s, y: 84 * s, width: 12 * s, height: 5 * s), cornerRadius: 2 * s), with: .color(Palette.iron))
        }
        .frame(width: 60 * scale, height: 120 * scale)
        .scaleEffect(x: mirrored ? -1 : 1)
    }
}

/// A power rack: two uprights, the top bar, a barbell on the hooks.
struct RackView: View {
    var scale: CGFloat = 1
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 120
            for x in [22.0, 92.0] {
                ctx.fill(Path(roundedRect: CGRect(x: x * s, y: 4 * s, width: 7 * s, height: 76 * s), cornerRadius: 2 * s), with: .color(Palette.iron))
            }
            ctx.fill(Path(roundedRect: CGRect(x: 22 * s, y: 4 * s, width: 77 * s, height: 6 * s), cornerRadius: 2 * s), with: .color(Palette.iron))
            ctx.fill(Path(roundedRect: CGRect(x: 6 * s, y: 34 * s, width: 108 * s, height: 5 * s), cornerRadius: 2.5 * s), with: .color(Palette.steel))
            for x in [8.0, 104.0] {
                ctx.fill(Path(roundedRect: CGRect(x: x * s, y: 24 * s, width: 8 * s, height: 25 * s), cornerRadius: 2 * s), with: .color(Palette.plateBlue))
            }
        }
        .frame(width: 120 * scale, height: 84 * scale)
        .accessibilityHidden(true)
    }
}

/// A loop band.
struct BandLoopView: View {
    var scale: CGFloat = 1
    var body: some View {
        Ellipse().stroke(Palette.iron, lineWidth: 8 * scale)
            .frame(width: 96 * scale, height: 48 * scale)
            .padding(6 * scale)
            .accessibilityHidden(true)
    }
}

/// A truck tire on its side, for strongman gear.
struct TireView: View {
    var scale: CGFloat = 1
    var body: some View {
        ZStack {
            Ellipse().stroke(Palette.iron, lineWidth: 16 * scale).frame(width: 104 * scale, height: 46 * scale)
            Ellipse().stroke(Palette.stroke, lineWidth: 1.5).frame(width: 72 * scale, height: 22 * scale)
        }
        .padding(8 * scale)
        .accessibilityHidden(true)
    }
}

/// A climbing wall with holds: overhanging boulders on a mat, or a tall wall with a rope.
struct ClimbingWallView: View {
    var rope = false
    var scale: CGFloat = 1
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 160
            let holds: [(Double, Double, String)]
            if rope {
                let wall = Path(roundedRect: CGRect(x: 40 * s, y: 2 * s, width: 80 * s, height: 96 * s), cornerRadius: 3 * s)
                ctx.fill(wall, with: .color(Palette.surface)); ctx.stroke(wall, with: .color(Palette.stroke), lineWidth: 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: 77 * s, y: 5 * s, width: 6 * s, height: 6 * s)), with: .color(Palette.steel))
                var line = Path(); line.move(to: CGPoint(x: 80 * s, y: 8 * s)); line.addLine(to: CGPoint(x: 68 * s, y: 96 * s))
                ctx.stroke(line, with: .color(Palette.text), lineWidth: 2)
                holds = [(52, 22, "Yellow"), (104, 18, "Green"), (60, 48, "Blue"), (108, 58, "Purple"), (50, 78, "Red"), (96, 86, "Yellow")]
            } else {
                var wall = Path()
                wall.move(to: CGPoint(x: 14 * s, y: 92 * s)); wall.addLine(to: CGPoint(x: 36 * s, y: 4 * s))
                wall.addLine(to: CGPoint(x: 150 * s, y: 4 * s)); wall.addLine(to: CGPoint(x: 150 * s, y: 92 * s)); wall.closeSubpath()
                ctx.fill(wall, with: .color(Palette.surface)); ctx.stroke(wall, with: .color(Palette.stroke), lineWidth: 1.5)
                ctx.fill(Path(roundedRect: CGRect(x: 4 * s, y: 90 * s, width: 154 * s, height: 8 * s), cornerRadius: 3 * s), with: .color(Palette.raised))
                holds = [(56, 22, "Yellow"), (96, 16, "Green"), (132, 28, "Blue"), (66, 52, "Purple"), (116, 56, "Red"), (90, 78, "Green"), (46, 78, "Yellow")]
            }
            for (x, y, c) in holds {
                let r = CGRect(x: (x - 4.5) * s, y: (y - 4.5) * s, width: 9 * s, height: 9 * s)
                ctx.fill(Path(ellipseIn: r), with: .color(ClimbColors.swatch(c)))
                ctx.stroke(Path(ellipseIn: r), with: .color(Palette.edge), lineWidth: 1)
            }
        }
        .frame(width: 160 * scale, height: 100 * scale)
        .accessibilityHidden(true)
    }
}

/// The ranks on a bar: the bar comes in from the screen's edge, each rank held is a plate in
/// its color with its score stamped on, and the next rank is a dashed plate that fills from the
/// bottom as the score gets closer (after a workout, and anywhere the rank is shown).
struct RankBarView: View {
    /// Ranks on the bar, lightest first (no .bar).
    let held: [Score.Rank]
    /// The next rank's dashed place at the end of the plates, and how full it is (0–1).
    var next: Score.Rank?
    var fill: Double = 0
    /// The plate that just landed: outlined in chalk.
    var landed: Score.Rank? = nil
    var scale: CGFloat = 1
    /// A plate sliding on from the right: drawn in the place after `held`, this far right of it.
    var incoming: Score.Rank? = nil
    var incomingOffset: CGFloat = 0

    /// The sleeve holds every rank's plate, and no more: it doesn't run on empty.
    static let places = Score.Rank.allCases.count - 1

    var body: some View {
        let pw = 26 * scale, ph = 150 * scale, gap = 3 * scale
        GeometryReader { g in
            // From the right: a margin, the end cap, the sleeve, the collar; the shaft runs from
            // the collar to past the screen's left edge.
            let cap = 12 * scale
            let sleeveEnd = g.size.width - 38 * scale - cap
            let sleeveStart = sleeveEnd - CGFloat(Self.places) * (pw + gap) - 6 * scale
            let collar = sleeveStart - 10 * scale
            let x = { (i: Int) in sleeveStart + 3 * scale + CGFloat(i) * (pw + gap) }
            ZStack(alignment: .topLeading) {
                steel(Capsule(), width: collar + 8, height: 12 * scale, x: -8, mid: ph / 2)
                steel(RoundedRectangle(cornerRadius: 2), width: 10 * scale, height: 30 * scale, x: collar, mid: ph / 2)
                steel(RoundedRectangle(cornerRadius: 3), width: sleeveEnd - sleeveStart, height: 18 * scale, x: sleeveStart, mid: ph / 2)
                steel(RoundedRectangle(cornerRadius: 3), width: cap, height: 22 * scale, x: sleeveEnd, mid: ph / 2)
                ForEach(Array(held.enumerated()), id: \.element) { i, r in
                    RankSidePlate(rank: r, landed: r == landed, scale: scale)
                        .frame(width: pw, height: ph)
                        .offset(x: x(i))
                        .anchorPreference(key: RankSlots.self, value: .bounds) { [r: $0] }
                }
                if let next {
                    let color = RankPlate(rank: next).color
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 4 * scale).fill(Palette.text.opacity(0.03))
                        // Fills from the bottom, like a progress bar.
                        RoundedRectangle(cornerRadius: 3 * scale).fill(color.opacity(0.85))
                            .frame(height: max(0, (ph - 4) * min(1, max(0, fill)))).padding(2)
                        RoundedRectangle(cornerRadius: 4 * scale).strokeBorder(color, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
                    .frame(width: pw, height: ph)
                    .offset(x: x(held.count))
                    .anchorPreference(key: RankSlots.self, value: .bounds) { [next: $0] }
                    .transition(.opacity)
                }
                if let incoming {
                    RankSidePlate(rank: incoming, scale: scale)
                        .frame(width: pw, height: ph)
                        .offset(x: x(held.count) + incomingOffset)
                }
            }
        }
        .frame(height: ph)
        .accessibilityElement()
        .accessibilityLabel(held.last.map { "\($0.name)" } ?? "No rank yet")
        .accessibilityValue(next.map { "\(Int((fill * 100).rounded())) percent of the way to \($0.name)" } ?? "Top rank")
    }

    private func steel<S: Shape>(_ shape: S, width: CGFloat, height: CGFloat, x: CGFloat, mid: CGFloat) -> some View {
        shape.fill(Palette.steel).overlay { shape.stroke(Palette.edge, lineWidth: 1) }
            .frame(width: max(0, width), height: height)
            .offset(x: x, y: mid - height / 2)
    }

    static func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0))) }
}

/// Where each rank plate sits on the bar (and the next one's dashed place), for plates
/// carried onto it.
struct RankSlots: PreferenceKey {
    static let defaultValue: [Score.Rank: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Score.Rank: Anchor<CGRect>], nextValue: () -> [Score.Rank: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A rank plate seen side-on, as it sits on the bar: its number stamped up the edge.
struct RankSidePlate: View {
    let rank: Score.Rank
    var landed = false
    var scale: CGFloat = 1

    var body: some View {
        RoundedRectangle(cornerRadius: 4 * scale).fill(RankPlate(rank: rank).color)
            .overlay { RoundedRectangle(cornerRadius: 4 * scale).strokeBorder(landed ? Palette.text : Palette.edge, lineWidth: landed ? 3 : 1.5) }
            .overlay {
                if scale >= 0.6 {
                    Text(RankBarView.number(rank.threshold)).font(.stamped(13 * scale, weight: .black))
                        .foregroundStyle(rank == .blue || rank == .red ? Color.white : Color(hex: 0x17191C))
                        .fixedSize().rotationEffect(.degrees(-90))
                }
            }
    }
}

/// The plate a workout reached, shown big over everything: it grows in face-on (`appear`),
/// then spins about its upright axis while it shrinks and heads for `end` (`spin`), finishing
/// edge-on, where the side-on plate takes over and slides onto the bar.
struct BigRankPlate: View, Animatable {
    let rank: Score.Rank
    var appear: Double
    var spin: Double
    let center: CGPoint
    let end: CGPoint
    var diameter: CGFloat = 300

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { .init(appear, spin) }
        set { appear = newValue.first; spin = newValue.second }
    }

    var body: some View {
        let t = spin * spin // slow to start, fast away
        RankBumper(rank: rank, top: RankBarView.number(rank.threshold), diameter: diameter)
            .scaleEffect((0.6 + 0.4 * appear) * (1 - 0.7 * spin))
            .rotation3DEffect(.degrees(450 * spin), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .opacity(appear)
            .position(x: center.x + (end.x - center.x) * t, y: center.y + (end.y - center.y) * t)
    }
}

/// The wave a slammed plate sends out: rings from where it hit, each wider and further
/// left than the last, fading as they go (`t` 0–1).
struct ShoveWaves: View, Animatable {
    var t: Double
    let origin: CGPoint

    nonisolated var animatableData: Double { get { t } set { t = newValue } }

    var body: some View {
        Canvas { ctx, _ in
            guard t > 0, t < 1 else { return }
            for k in 0..<4 {
                // Each ring starts a little after the one before.
                let p = min(1, max(0, (t - Double(k) * 0.08) / (1 - Double(k) * 0.08)))
                guard p > 0 else { continue }
                let r = 20 + p * (110 + Double(k) * 70)
                let c = CGPoint(x: origin.x - p * (40 + Double(k) * 60), y: origin.y)
                let alpha = (1 - p) * (0.7 - Double(k) * 0.12)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(Palette.text.opacity(alpha)), lineWidth: 3 - Double(k) * 0.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A rank plate seen face-on, small (You, the Trends card): the bumper, no lettering.
struct RankDisc: View {
    let rank: Score.Rank
    var body: some View {
        GeometryReader { g in
            RankBumper(rank: rank, diameter: min(g.size.width, g.size.height))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Text along a circle, like the lettering on a bumper plate: over the top (reads left to
/// right) or under the bottom (upright). Each character is placed and turned on the arc.
struct CurvedText: View {
    let text: String
    /// Where the middle of the letters runs.
    let radius: CGFloat
    let size: CGFloat
    var weight: UIFont.Weight = .black
    var expanded = true
    var top = true
    var color: Color

    var body: some View {
        let ui = UIFont.systemFont(ofSize: size, weight: weight, width: expanded ? .expanded : .standard)
        let chars = text.map(String.init)
        let tracking = size * 0.06
        let widths = chars.map { ($0 as NSString).size(withAttributes: [.font: ui]).width + tracking }
        let span = widths.reduce(0, +) / radius
        ZStack {
            ForEach(Array(chars.enumerated()), id: \.offset) { i, ch in
                let along = widths[..<i].reduce(0, +) + widths[i] / 2
                let a = along / radius - span / 2
                Text(ch).font(Font(ui)).foregroundStyle(color).fixedSize()
                    .offset(y: top ? -radius : radius)
                    .rotationEffect(.radians(top ? a : -a))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A rank's bumper plate, face-on: its color, a groove, the steel hub, the score stamped over
/// the top and a line under the bottom. Not on the tree: a dashed outline (the next one in its
/// color, filling around the rim as you close in).
struct RankBumper: View {
    enum Look: Equatable { case on, next(Double), later }
    let rank: Score.Rank
    var look: Look = .on
    var top: String? = nil
    var bottom: String? = nil
    let diameter: CGFloat

    var body: some View {
        let r = diameter / 2
        let color = RankPlate(rank: rank).color
        let ink = rank == .blue || rank == .red ? Color.white : Color(hex: 0x17191C)
        ZStack {
            switch look {
            case .on:
                Circle().fill(color)
                Circle().strokeBorder(Color.black.opacity(0.28), lineWidth: 1.5)
                Circle().stroke(Color.black.opacity(0.16), lineWidth: 1.2).frame(width: r * 1.2, height: r * 1.2)
                Circle().fill(Color(hex: 0xB9BEC3)).overlay(Circle().strokeBorder(Palette.edge, lineWidth: 1)).frame(width: r * 0.5, height: r * 0.5)
                Circle().fill(Palette.ground).frame(width: r * 0.22, height: r * 0.22)
                if let top { CurvedText(text: top, radius: r * 0.77, size: r * 0.27, color: ink) }
                if let bottom { CurvedText(text: bottom, radius: r * 0.8, size: r * 0.2, weight: .bold, expanded: false, top: false, color: ink.opacity(0.85)) }
            case .next(let fill):
                Circle().inset(by: 2).stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 5]))
                if fill > 0 {
                    Circle().inset(by: 2).trim(from: 0, to: min(1, fill)).stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                if let top { CurvedText(text: top, radius: r * 0.77, size: r * 0.27, color: color) }
                if let bottom { CurvedText(text: bottom, radius: r * 0.8, size: r * 0.2, weight: .semibold, expanded: false, top: false, color: Palette.secondary) }
            case .later:
                Circle().inset(by: 2).stroke(Palette.stroke.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 5]))
                if let top { CurvedText(text: top, radius: r * 0.77, size: r * 0.27, color: Palette.stroke) }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// The plate tree: a post on an A-frame base, three pairs of horns, a rank plate on each horn
/// that's on the tree, lightest at the bottom like a real tree is loaded.
struct PlateTree: View {
    let score: Score
    /// "Jul 2026" for a plate's day.
    let month: (String) -> String

    static let size = CGSize(width: 326, height: 384)

    var body: some View {
        let w = Self.size.width, h = Self.size.height, r: CGFloat = 52, cx = w / 2
        let tiers: [CGFloat] = [310, 196, 82]
        let slots = tiers.flatMap { ty in [(-1.0, ty), (1.0, ty)] }
        let next = score.held.next
        GeometryReader { g in
            let s = min(1, g.size.width / w)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let steel = GraphicsContext.Shading.color(Palette.steel)
                    var base = Path()
                    base.move(to: CGPoint(x: cx - 96, y: h - 6)); base.addLine(to: CGPoint(x: cx - 10, y: h - 30))
                    base.move(to: CGPoint(x: cx + 96, y: h - 6)); base.addLine(to: CGPoint(x: cx + 10, y: h - 30))
                    ctx.stroke(base, with: steel, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    let post = Path(roundedRect: CGRect(x: cx - 7, y: 18, width: 14, height: h - 42), cornerRadius: 3)
                    ctx.fill(post, with: steel); ctx.stroke(post, with: .color(Palette.edge), lineWidth: 1)
                    ctx.fill(Path(roundedRect: CGRect(x: cx - 9, y: 12, width: 18, height: 10), cornerRadius: 3), with: steel)
                    for (side, ty) in slots {
                        var horn = Path()
                        horn.move(to: CGPoint(x: cx + side * 7, y: ty))
                        horn.addLine(to: CGPoint(x: cx + side * (r + 20), y: ty - 8))
                        ctx.stroke(horn, with: steel, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    }
                }
                ForEach(Array(score.plates.prefix(slots.count).enumerated()), id: \.element.id) { i, p in
                    let (side, ty) = slots[i]
                    let px = cx + side * (r + 20), py = ty - 8
                    plate(p, next: next).position(x: px, y: py + r * 0.11)
                    Circle().fill(Palette.steel).overlay(Circle().strokeBorder(Palette.edge, lineWidth: 1))
                        .frame(width: 11, height: 11).position(x: px, y: py)
                }
            }
            .frame(width: w, height: h)
            .scaleEffect(s, anchor: .topLeading)
            .frame(width: w * s, height: h * s)
            .frame(maxWidth: .infinity)
        }
        .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plate tree")
        .accessibilityValue(score.plates.map { p in
            p.isOn ? "\(p.rank.name), since \(p.reached.map(month) ?? "")" : "\(p.rank.name), not on the tree"
        }.joined(separator: "; "))
    }

    func plate(_ p: Score.Plate, next: Score.Rank?) -> some View {
        let number = p.rank.threshold.formatted(.number.precision(.fractionLength(0)))
        if let day = p.reached {
            return RankBumper(rank: p.rank, look: .on, top: number, bottom: month(day), diameter: 104)
        }
        if p.rank == next {
            let from = score.held == .bar ? Score.start : score.held.threshold
            let fill = max(0, min(1, (score.current - from) / (p.rank.threshold - from)))
            let gap = max(0, p.rank.threshold - score.current).formatted(.number.precision(.fractionLength(0)))
            return RankBumper(rank: p.rank, look: .next(fill), top: number, bottom: "\(gap) to go", diameter: 104)
        }
        return RankBumper(rank: p.rank, look: .later, top: number, diameter: 104)
    }
}
