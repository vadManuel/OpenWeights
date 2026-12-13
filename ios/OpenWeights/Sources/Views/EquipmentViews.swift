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
    let step: Double
    var rows = 12
    var scale: CGFloat = 1

    var body: some View {
        let start = max(step, pin - step * Double(rows - 4))
        VStack(spacing: 3 * scale) {
            ForEach(0..<rows, id: \.self) { i in
                let v = start + Double(i) * step
                let on = abs(v - pin) < step / 2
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
    enum Kind { case barbell([Double], bar: String), dumbbells(Double, pair: Bool), kettlebell(Double), stack(Double, step: Double),
                plateLoaded([Double], sled: Double?), belt(Double), none }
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
        case let .stack(step, _): kind = .stack(load, step: step); words = "Pin at \(TrainingMath.number(load))"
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
        case let .kettlebell(w): KettlebellView(label: TrainingMath.number(w) + (kg ? " kg" : " lb"), scale: 0.28)
        case .stack: MiniStackView()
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
        case let .kettlebell(w): KettlebellView(label: "\(TrainingMath.number(w)) \(unit)", scale: 1.1)
        case let .stack(pin, step): WeightStackView(pin: pin, step: step, rows: 9, scale: 0.9).frame(width: 190)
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
