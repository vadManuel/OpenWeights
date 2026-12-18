import OpenWeightsKit
import SwiftUI

/// Award artwork. Each family has its own shape (medal, plaque, belt, stamp…), drawn in a
/// 120 × 140 box and scaled. Tiers are metals; the gold is an ochre so it never reads as the
/// yellow of a personal best. Not earned yet: a flat silhouette of the same shape with an edge.
/// Small sizes show only the big mark: engraved captions appear from 120 pt up.
struct AwardArt: View {
    let award: Award
    /// The tier drawn; nil draws the first tier, not earned yet.
    var tier: Award.Tier?
    var size: CGFloat = 84
    @Environment(\.colorScheme) private var scheme

    init(_ award: Award, tier: Award.Tier? = nil, earned: Bool? = nil, size: CGFloat = 84) {
        self.award = award
        self.size = size
        if let tier { self.tier = tier } else { self.tier = (earned ?? award.isEarned) ? award.top : nil }
        lockedTier = award.next ?? award.tiers[0]
    }
    private let lockedTier: Award.Tier

    var body: some View {
        art
            .frame(width: 120, height: 140)
            .scaleEffect(size / 120)
            .frame(width: size, height: size * 140 / 120)
            .accessibilityHidden(true)
    }

    private var locked: Bool { tier == nil }
    private var t: Award.Tier { tier ?? lockedTier }
    private var p: Paint { Paint(locked ? nil : t.metal, dark: scheme == .dark) }
    private var ink: Color { locked ? p.mid : Palette.text }
    private var onInk: Color { locked ? p.engrave : Palette.ground }
    private var captions: Bool { size >= 120 }

    @ViewBuilder private var art: some View {
        switch award.art {
        case .medal: medal
        case .plaque: plaque
        case .ticket: ticket
        case .pennant: pennant
        case .stamp: stamp
        case .rosette: rosette
        case .belt: belt
        case .seal: seal
        case .plateClub: plateClub
        case .dumbbell: dumbbell
        case .coin: coin
        case .odometer: odometer
        case .bib: bib
        case .cup: cup
        case .stopwatch: stopwatch
        case .label: label
        case .patch(let icon): patch(icon)
        case .secret: secret
        }
    }

    // MARK: Pieces

    private func mark(_ s: String, _ size: CGFloat, _ color: Color? = nil, width: CGFloat = 80) -> some View {
        Text(s).font(.stamped(size, weight: .black)).foregroundStyle(color ?? p.engrave)
            .lineLimit(1).minimumScaleFactor(0.3).frame(width: width)
    }

    private func caption(_ s: String, _ color: Color? = nil, width: CGFloat = 60) -> some View {
        Text(s.uppercased()).font(.stamped(7, weight: .heavy)).foregroundStyle(color ?? p.engrave)
            .lineLimit(1).minimumScaleFactor(0.5).frame(width: width)
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: 1 Medal on a ribbon

    private var medal: some View {
        ZStack {
            Path { $0.addLines([at(34, 4), at(56, 4), at(68, 50), at(46, 50)]) }.fill(ink)
            Path { $0.addLines([at(86, 4), at(64, 4), at(52, 50), at(74, 50)]) }.fill(ink)
            if !locked {
                Path { $0.addLines([at(42, 4), at(48, 4), at(60, 50), at(54, 50)]) }.fill(p.mid)
                Path { $0.addLines([at(78, 4), at(72, 4), at(60, 50), at(66, 50)]) }.fill(p.mid)
            }
            RoundedRectangle(cornerRadius: 2).fill(p.gradient).frame(width: 20, height: 10).position(x: 60, y: 49)
            Circle().fill(p.gradient).overlay(Circle().stroke(p.edge, lineWidth: 1.5)).frame(width: 80, height: 80).position(x: 60, y: 90)
            Circle().fill(p.reverse).overlay(Circle().stroke(p.edge, lineWidth: 1)).frame(width: 64, height: 64).position(x: 60, y: 90)
            mark(t.mark, 26, width: 52).position(x: 60, y: captions ? 86 : 90)
            if captions { caption("weeks", width: 40).position(x: 60, y: 106) }
        }
    }

    // MARK: 2 Plaque

    private var plaqueShape: Path {
        Path { p in
            p.move(to: at(14, 14)); p.addLine(to: at(106, 14)); p.addLine(to: at(106, 98))
            p.addQuadCurve(to: at(60, 132), control: at(106, 120)); p.addQuadCurve(to: at(14, 98), control: at(14, 120)); p.closeSubpath()
        }
    }

    private var plaque: some View {
        ZStack {
            plaqueShape.fill(locked ? p.mid : Palette.iron).overlay(plaqueShape.stroke(p.edge, lineWidth: locked ? 1.5 : 0))
            Path { p in
                p.move(to: at(24, 26)); p.addLine(to: at(96, 26)); p.addLine(to: at(96, 92))
                p.addQuadCurve(to: at(60, 118), control: at(96, 108)); p.addQuadCurve(to: at(24, 92), control: at(24, 108)); p.closeSubpath()
            }.fill(p.gradient)
            ForEach([20.0, 100.0], id: \.self) { x in Circle().fill(p.gradient).frame(width: 5, height: 5).position(x: x, y: 20) }
            mark(t.mark, 30, width: 64).position(x: 60, y: captions ? 64 : 70)
            if captions { caption("workouts").position(x: 60, y: 84) }
        }
    }

    // MARK: 3 Ticket

    private var ticketShape: Path {
        Path { p in
            p.move(to: at(6, 40)); p.addLine(to: at(114, 40)); p.addLine(to: at(114, 60))
            p.addArc(center: at(114, 70), radius: 10, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
            p.addLine(to: at(114, 100)); p.addLine(to: at(6, 100)); p.addLine(to: at(6, 80))
            p.addArc(center: at(6, 70), radius: 10, startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
            p.closeSubpath()
        }
    }

    private var ticket: some View {
        ZStack {
            ticketShape.fill(locked ? p.mid : Palette.plateWhite).overlay(ticketShape.stroke(p.edge, lineWidth: 1.3))
            Path { $0.move(to: at(88, 44)); $0.addLine(to: at(88, 96)) }.stroke(Palette.steel, style: .init(lineWidth: 1.4, dash: [3, 3]))
            if captions { caption("admit one", Color(hex: 0x5A6067)).position(x: 47, y: 54) }
            mark("FIRST", 20, locked ? p.engrave : Palette.onBest, width: 72).position(x: 47, y: 72)
            if captions { caption(t.mark == "First workout" ? "workout" : t.mark, Color(hex: 0x5A6067)).position(x: 47, y: 88) }
            Text("Nº1").font(.stamped(8, weight: .black)).foregroundStyle(locked ? p.engrave : Palette.onBest).rotationEffect(.degrees(-90)).position(x: 101, y: 70)
        }
        .rotationEffect(.degrees(-6))
    }

    // MARK: 4 Pennant

    private var pennant: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(p.gradient).frame(width: 6, height: 124).position(x: 13, y: 72)
            Circle().fill(p.gradient).frame(width: 10, height: 10).position(x: 13, y: 9)
            Path { $0.addLines([at(16, 20), at(114, 54), at(16, 88)]) }.fill(ink)
            Rectangle().fill(p.mid).frame(width: 6, height: 56).position(x: 19, y: 54)
            mark(t.mark, 18, onInk, width: 48).position(x: 50, y: 54)
        }
    }

    // MARK: 5 Ink stamp (stars for tiers)

    private var stamp: some View {
        let c = locked ? p.engrave : Palette.text
        let square = award.id == "night" || award.id == "passport"
        let stars = locked ? 0 : (award.earned.count)
        return ZStack {
            if square {
                RoundedRectangle(cornerRadius: 10).stroke(c, lineWidth: 3).frame(width: 100, height: 80).position(x: 60, y: 70)
                RoundedRectangle(cornerRadius: 6).stroke(c, lineWidth: 1.2).frame(width: 88, height: 68).position(x: 60, y: 70)
            } else {
                Circle().stroke(c, lineWidth: 3).frame(width: 96, height: 96).position(x: 60, y: 70)
                Circle().stroke(c, lineWidth: 1.2).frame(width: 80, height: 80).position(x: 60, y: 70)
            }
            if captions { caption(stampTop, c, width: 56).position(x: 60, y: square ? 46 : 44) }
            mark(t.mark, 22, c, width: 70).position(x: 60, y: 68)
            if stars > 1 {
                HStack(spacing: 2) { ForEach(0..<stars, id: \.self) { _ in Image(systemName: "star.fill").font(.system(size: 8)) } }
                    .foregroundStyle(c).position(x: 60, y: 90)
            }
        }
        .rotationEffect(.degrees(award.group == .secret ? 6 : -8))
        .background(locked ? AnyView(Circle().fill(p.light).frame(width: 96, height: 96).position(x: 60, y: 70)) : AnyView(EmptyView()))
    }

    private var stampTop: String {
        switch award.id {
        case "early": "early bird"
        case "night": "night owl"
        case "passport": "gyms"
        default: award.name
        }
    }

    // MARK: 6 Rosette

    private var rosette: some View {
        ZStack {
            Path { $0.addLines([at(44, 84), at(30, 136), at(42, 128), at(50, 140), at(60, 86)]) }.fill(ink)
            Path { $0.addLines([at(76, 84), at(90, 136), at(78, 128), at(70, 140), at(60, 86)]) }.fill(ink)
            Path { p in
                for i in 0..<48 {
                    let r: CGFloat = i % 2 == 0 ? 46 : 40, a = Double(i) * 7.5 * .pi / 180
                    let pt = at(60 + r * cos(a), 56 + r * sin(a))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                p.closeSubpath()
            }.fill(ink)
            Circle().fill(p.gradient).overlay(Circle().stroke(p.edge, lineWidth: 1.2)).frame(width: 56, height: 56).position(x: 60, y: 56)
            mark(award.times > 1 ? "×\(award.times)" : t.mark, 14, width: 44).position(x: 60, y: 56)
        }
    }

    // MARK: 7 Title belt (rank)

    private var belt: some View {
        let rank = t.rank ?? .white
        return ZStack {
            RoundedRectangle(cornerRadius: 9).fill(locked ? p.mid : Palette.iron).frame(width: 120, height: 32).position(x: 60, y: 66)
            ForEach([16.0, 86.0], id: \.self) { x in
                RoundedRectangle(cornerRadius: 4).fill(p.gradient).overlay(RoundedRectangle(cornerRadius: 4).stroke(p.edge)).frame(width: 18, height: 24).position(x: x + 9, y: 66)
            }
            Ellipse().fill(p.gradient).overlay(Ellipse().stroke(p.edge, lineWidth: 1.5)).frame(width: 64, height: 76).position(x: 60, y: 66)
            RankPlate(rank: rank, height: 22, locked: locked).position(x: 60, y: 48)
            mark(t.mark, 13, width: 46).position(x: 60, y: 78)
            if captions { caption(rank.short, width: 40).position(x: 60, y: 90) }
        }
    }

    // MARK: 8 Starburst seal (new bests keep the yellow of a best)

    private var seal: some View {
        let star = Path { p in
            for i in 0..<32 {
                let r: CGFloat = i % 2 == 0 ? 52 : 44, a = (Double(i) * 11.25 - 90) * .pi / 180
                let pt = at(60 + r * cos(a), 70 + r * sin(a))
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            p.closeSubpath()
        }
        return ZStack {
            star.fill(locked ? p.mid : Palette.best).overlay(star.stroke(locked ? p.edge : Palette.onBest, lineWidth: 1.5))
            Circle().stroke(locked ? p.edge : Paint(t.metal, dark: false).mid, lineWidth: 3.5).frame(width: 72, height: 72).position(x: 60, y: 70)
            mark(t.mark, 24, locked ? p.engrave : Palette.onBest, width: 56).position(x: 60, y: captions ? 66 : 70)
            if captions { caption("new bests", Palette.onBest, width: 52).position(x: 60, y: 86) }
        }
    }

    // MARK: 9 Plate club: your own barbell, drawn

    private var plateClub: some View {
        let n = (award.tiers.firstIndex(of: t) ?? 0) + 1
        let pw: CGFloat = 13, total = CGFloat(n) * (pw + 2)
        let x0 = 60 - (total + 30) / 2
        let plate = locked ? p.mid : Palette.plateBlue
        return ZStack {
            RoundedRectangle(cornerRadius: 2).fill(locked ? p.mid : Palette.steel).frame(width: 14, height: 8).position(x: x0 + 1, y: 66)
            RoundedRectangle(cornerRadius: 1.5).fill(locked ? p.mid : Palette.steel).frame(width: 5, height: 20).position(x: x0 + 8.5, y: 66)
            ForEach(0..<n, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2.5).fill(plate).overlay(RoundedRectangle(cornerRadius: 2.5).stroke(locked ? p.edge : Palette.edge, lineWidth: 1.6))
                    .frame(width: pw, height: 88).position(x: x0 + 12 + CGFloat(i) * (pw + 2) + pw / 2, y: 66)
            }
            RoundedRectangle(cornerRadius: 2).fill(locked ? p.mid : Palette.steel)
                .frame(width: max(10, 108 - (x0 + 12 + total)), height: 10).position(x: (x0 + 12 + total + 108) / 2, y: 66)
            Path { $0.addLines([at(6, 112), at(114, 112), at(108, 121), at(114, 130), at(6, 130), at(12, 121)]) }.fill(ink)
            mark(["ONE", "TWO", "THREE", "FOUR"][n - 1] + " PLATE", 9, onInk, width: 92).position(x: 60, y: 121)
            mark(t.mark, 11, ink, width: 80).position(x: 60, y: 12)
        }
    }

    // MARK: 10 Dumbbell

    private var dumbbell: some View {
        let head = Path { p in p.addLines([at(0, 6), at(10, 0), at(20, 0), at(30, 6), at(30, 54), at(20, 60), at(10, 60), at(0, 54)]); p.closeSubpath() }
        return ZStack {
            RoundedRectangle(cornerRadius: 4).fill(p.gradient).overlay(RoundedRectangle(cornerRadius: 4).stroke(p.edge)).frame(width: 44, height: 16).position(x: 60, y: 70)
            ForEach([6.0, 84.0], id: \.self) { x in
                head.fill(locked ? p.mid : Palette.iron).overlay(head.stroke(p.edge, lineWidth: 1.2)).frame(width: 30, height: 60).position(x: x + 15, y: 70)
                mark(t.mark, 12, locked ? p.engrave : Palette.onIron, width: 40).rotationEffect(.degrees(-90)).position(x: x + 15, y: 70)
            }
            if captions {
                Capsule().fill(p.gradient).frame(width: 60, height: 18).position(x: 60, y: 119)
                caption("\(award.tiers.first.map { _ in "each hand" } ?? "")", width: 52).position(x: 60, y: 119)
            }
        }
    }

    // MARK: 11 Coin with an object

    private var coin: some View {
        ZStack {
            Circle().fill(p.gradient).overlay(Circle().stroke(p.edge, lineWidth: 1.5)).frame(width: 100, height: 100).position(x: 60, y: 70)
            Circle().stroke(p.edge.opacity(0.55), style: .init(lineWidth: 3, dash: [1, 2])).frame(width: 92, height: 92).position(x: 60, y: 70)
            Circle().fill(p.reverse).frame(width: 80, height: 80).position(x: 60, y: 70)
            Image(systemName: symbol(t.icon ?? .car)).font(.system(size: 26, weight: .bold)).foregroundStyle(p.engrave).position(x: 60, y: captions ? 58 : 62)
            mark(t.mark, 12, width: 62).position(x: 60, y: captions ? 84 : 88)
        }
    }

    // MARK: 12 Odometer

    private var odometer: some View {
        let digits = Array(String(t.mark.split(separator: " ").first ?? "0").filter { $0.isNumber || $0 == "." }.suffix(4))
        let shown = digits.isEmpty ? ["0"] : digits.map(String.init)
        let cw: CGFloat = 16
        let x0 = 60 - CGFloat(shown.count) * (cw + 2) / 2
        return ZStack {
            RoundedRectangle(cornerRadius: 14).fill(p.gradient).overlay(RoundedRectangle(cornerRadius: 14).stroke(p.edge, lineWidth: 1.5)).frame(width: 112, height: 58).position(x: 60, y: 67)
            RoundedRectangle(cornerRadius: 5).fill(locked ? p.dark : Color(hex: 0x0E0F10)).frame(width: CGFloat(shown.count) * (cw + 2) + 6, height: 38).position(x: 60, y: 67)
            ForEach(Array(shown.enumerated()), id: \.offset) { i, d in
                let last = i == shown.count - 1
                Text(d).font(.system(size: 18, weight: .heavy)).monospacedDigit()
                    .foregroundStyle(last ? Color(hex: 0x17191C) : Color(hex: 0xF3F4F1))
                    .frame(width: cw, height: 30).background(last ? Color(hex: 0xF3F4F1) : Color(hex: 0x17191C), in: RoundedRectangle(cornerRadius: 2))
                    .position(x: x0 + CGFloat(i) * (cw + 2) + cw / 2, y: 67)
            }
            mark(t.mark.split(separator: " ").last.map(String.init)?.uppercased() ?? "", 9, locked ? p.engrave : Palette.text, width: 100).position(x: 60, y: 110)
        }
    }

    // MARK: 13 Race bib

    private var bib: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(locked ? p.mid : Palette.plateWhite).overlay(RoundedRectangle(cornerRadius: 6).stroke(p.edge, lineWidth: 1.2)).frame(width: 100, height: 84)
                .position(x: 60, y: 70)
            UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6).fill(locked ? p.dark : Color(hex: 0x17191C)).frame(width: 100, height: 18).position(x: 60, y: 37)
            ForEach([(20.0, 38.0), (100, 38), (20, 102), (100, 102)], id: \.0.self) { x, y in
                Circle().stroke(Palette.steel, lineWidth: 1.6).frame(width: 6.4, height: 6.4).position(x: x, y: y)
            }
            mark(t.mark, 30, locked ? p.engrave : Color(hex: 0x17191C), width: 84).position(x: 60, y: 76)
        }
        .rotationEffect(.degrees(-4))
    }

    // MARK: 14 Trophy cup

    private var cup: some View {
        ZStack {
            Path { $0.move(to: at(30, 22)); $0.addQuadCurve(to: at(34, 60), control: at(4, 30)) }.stroke(p.gradient, lineWidth: 6)
            Path { $0.move(to: at(90, 22)); $0.addQuadCurve(to: at(86, 60), control: at(116, 30)) }.stroke(p.gradient, lineWidth: 6)
            Path { p in
                p.move(to: at(28, 12)); p.addLine(to: at(92, 12)); p.addLine(to: at(92, 38))
                p.addQuadCurve(to: at(60, 82), control: at(92, 76)); p.addQuadCurve(to: at(28, 38), control: at(28, 76)); p.closeSubpath()
            }.fill(p.gradient)
            Rectangle().fill(p.gradient).frame(width: 12, height: 16).position(x: 60, y: 88)
            RoundedRectangle(cornerRadius: 2).fill(p.gradient).frame(width: 40, height: 8).position(x: 60, y: 98)
            RoundedRectangle(cornerRadius: 3).fill(locked ? p.mid : Palette.iron).overlay(RoundedRectangle(cornerRadius: 3).stroke(p.edge, lineWidth: locked ? 1.5 : 0))
                .frame(width: 56, height: 28).position(x: 60, y: 116)
            RoundedRectangle(cornerRadius: 1.5).fill(p.gradient).frame(width: 40, height: 16).position(x: 60, y: 116)
            mark(t.mark, 15, width: 50).position(x: 60, y: 42)
        }
    }

    // MARK: 15 Stopwatch

    private var stopwatch: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(p.gradient).frame(width: 16, height: 12).position(x: 60, y: 20)
            Circle().fill(p.gradient).overlay(Circle().stroke(p.edge, lineWidth: 1.5)).frame(width: 96, height: 96).position(x: 60, y: 78)
            Circle().fill(locked ? p.light : Palette.plateWhite).frame(width: 80, height: 80).position(x: 60, y: 78)
            ForEach(0..<12, id: \.self) { i in
                Rectangle().fill(locked ? p.edge : Color(hex: 0x17191C)).frame(width: i % 3 == 0 ? 2 : 1, height: 5)
                    .offset(y: -33.5).rotationEffect(.degrees(Double(i) * 30)).position(x: 60, y: 78)
            }
            if !locked { Rectangle().fill(Palette.plateRed).frame(width: 2.4, height: 30).offset(y: -15).position(x: 60, y: 78) }
            mark(t.mark, 14, locked ? p.engrave : Color(hex: 0x17191C), width: 46).position(x: 60, y: 97)
        }
    }

    // MARK: 16 Embroidered patch (outline differs by family)

    private func patchShape(_ icon: Award.Icon, inset: CGFloat) -> Path {
        let r = 52 - inset
        switch icon {
        case .compass, .scale:
            return Path(ellipseIn: CGRect(x: 60 - r, y: 70 - r, width: 2 * r, height: 2 * r))
        case .mountain:
            return Path { p in p.addLines([at(60, 16 + inset * 1.6), at(112 - inset * 1.4, 118 - inset), at(8 + inset * 1.4, 118 - inset)]); p.closeSubpath() }
        case .clipboard:
            return Path(roundedRect: CGRect(x: 14 + inset, y: 22 + inset, width: 92 - 2 * inset, height: 96 - 2 * inset), cornerRadius: 16)
        case .stretch:
            // A stadium, stood on end: a mat rolled out.
            return Path(roundedRect: CGRect(x: 22 + inset, y: 14 + inset, width: 76 - 2 * inset, height: 112 - 2 * inset), cornerRadius: 38 - inset)
        default:
            return Path { p in
                for (i, a) in stride(from: -90.0, to: 270, by: 60).enumerated() {
                    let pt = at(60 + r * cos(a * .pi / 180), 70 + r * sin(a * .pi / 180))
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                p.closeSubpath()
            }
        }
    }

    private func patch(_ icon: Award.Icon) -> some View {
        let thread = locked ? p.engrave : p.light
        let iconY: CGFloat = icon == .mountain ? 76 : 56
        return ZStack {
            patchShape(icon, inset: 0).fill(locked ? p.mid : p.mid).overlay(patchShape(icon, inset: 0).stroke(p.edge, lineWidth: 1))
            patchShape(icon, inset: 7).fill(locked ? p.light : Color(hex: 0x2E3136))
            patchShape(icon, inset: 7).stroke(thread, style: .init(lineWidth: 1.6, dash: [2.2, 1.6]))
            Image(systemName: symbol(icon)).font(.system(size: 20, weight: .bold)).foregroundStyle(locked ? p.engrave : p.mid).position(x: 60, y: iconY)
            mark(t.mark, 15, thread, width: icon == .mountain ? 48 : 64).position(x: 60, y: icon == .mountain ? 98 : 82)
        }
    }

    private func symbol(_ icon: Award.Icon) -> String {
        switch icon {
        case .grid: "square.grid.2x2"
        case .compass: "safari"
        case .mountain: "mountain.2.fill"
        case .clipboard: "list.clipboard"
        case .scale: "scalemass"
        case .car: "car.fill"
        case .bus: "bus.fill"
        case .train: "tram.fill"
        case .jet: "airplane"
        case .ship: "ferry.fill"
        case .stretch: "figure.flexibility"
        }
    }

    // MARK: 17 Secret

    // MARK: Nutrition label (calories burned)

    /// A nutrition-facts label in a frame of the tier's metal: ink on a white panel, so it
    /// reads on every metal. The food shows from 120 pt up, like every caption.
    private var label: some View {
        let labelInk = locked ? p.engrave : Color(hex: 0x17191C)
        let markY: CGFloat = captions ? 74 : 84
        let food = t.title.hasPrefix("Burned ") ? String(t.title.dropFirst(7)) : t.title
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(p.gradient).overlay(RoundedRectangle(cornerRadius: 8).stroke(p.edge, lineWidth: 1.6))
                .frame(width: 96, height: 132).position(x: 60, y: 70)
            RoundedRectangle(cornerRadius: 3).fill(locked ? p.mid : Color(hex: 0xF3F4F1))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(locked ? p.edge : .clear, lineWidth: 1.2))
                .frame(width: 82, height: 118).position(x: 60, y: 70)
            Text("Burned").font(.stamped(15, weight: .black)).foregroundStyle(labelInk)
                .lineLimit(1).minimumScaleFactor(0.5).frame(width: 68, alignment: .leading).position(x: 60, y: 26)
            Rectangle().fill(labelInk).frame(width: 68, height: 5).position(x: 60, y: 39.5)
            Text("Calories").font(.system(size: 10, weight: .heavy)).foregroundStyle(labelInk)
                .frame(width: 68, alignment: .leading).position(x: 60, y: 51)
            Text(t.mark).font(.stamped(24, weight: .black)).foregroundStyle(labelInk)
                .lineLimit(1).minimumScaleFactor(0.4).frame(width: 68, alignment: .trailing).position(x: 60, y: markY - 7)
            Rectangle().fill(labelInk).frame(width: 68, height: 1.6).position(x: 60, y: markY + 6.8)
            if captions {
                Text(food.prefix(1).uppercased() + food.dropFirst()).font(.system(size: 9.5, weight: .bold)).foregroundStyle(labelInk)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                    .frame(width: 68, height: 26).position(x: 60, y: 99)
            }
            Rectangle().fill(labelInk).frame(width: 68, height: 3).position(x: 60, y: 119.5)
        }
    }

    private var secret: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(p.light).overlay(RoundedRectangle(cornerRadius: 22).stroke(p.edge, lineWidth: 2)).frame(width: 92, height: 92).position(x: 60, y: 70)
            Text("?").font(.stamped(44, weight: .black)).foregroundStyle(p.engrave).position(x: 60, y: 70)
        }
    }

    // MARK: Paint

    struct Paint {
        let light, mid, dark, engrave, edge: Color
        var gradient: LinearGradient { LinearGradient(colors: [light, mid, dark], startPoint: .topLeading, endPoint: .bottomTrailing) }
        var reverse: LinearGradient { LinearGradient(colors: [light, mid, dark], startPoint: .bottomTrailing, endPoint: .topLeading) }

        init(_ metal: Award.Metal?, dark isDark: Bool) {
            guard let metal else {
                // Not earned: a flat silhouette with an edge (3:1+ on the ground).
                let fill = Color(hex: isDark ? 0x3A3D42 : 0xE4E6E2)
                light = fill; mid = fill; dark = fill
                engrave = Color(hex: isDark ? 0xA9AEB3 : 0x5A6067)
                edge = Color(hex: isDark ? 0x737980 : 0x7A8086)
                return
            }
            let c: (UInt32, UInt32, UInt32, UInt32) = switch metal {
            case .bronze: (0xE8B184, 0xB9773F, 0x774522, 0x2A1608)
            case .silver: (0xF4F6F8, 0xC2C8CF, 0x7F8790, 0x17191C)
            case .gold: (0xF3D58A, 0xC9993A, 0x8A6414, 0x2E2104)
            case .platinum: (0xFFFFFF, 0xD6E4EE, 0x7E95A8, 0x1E2A35)
            case .obsidian: (0x62676F, 0x2A2D31, 0x0B0C0D, 0xF3D58A)
            }
            light = Color(hex: c.0); mid = Color(hex: c.1); dark = Color(hex: c.2); engrave = Color(hex: c.3)
            // Obsidian on a dark ground needs a lighter rim to hold its shape.
            edge = metal == .obsidian ? Color(hex: 0x737980) : Color(hex: c.2)
        }
    }
}

/// A rank: a competition plate seen edge-on, with a hub and an ink outline.
struct RankPlate: View {
    let rank: Score.Rank
    var height: CGFloat = 34
    var locked = false

    var color: Color {
        switch rank {
        case .bar: Palette.steel
        case .white: Palette.plateWhite
        case .green: Palette.plateGreen
        case .yellow: Palette.plateYellow
        case .blue: Palette.plateBlue
        case .red: Palette.plateRed
        case .chrome: Color(hex: 0xC9CDD2)
        }
    }

    var body: some View {
        Group {
            if rank == .bar {
                RoundedRectangle(cornerRadius: 2).fill(Palette.steel).overlay(RoundedRectangle(cornerRadius: 2).stroke(Palette.edge, lineWidth: 1.5))
                    .frame(width: height * 0.9, height: height * 0.22)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: height * 0.08)
                        .fill(locked ? Color.clear : color)
                        .overlay(RoundedRectangle(cornerRadius: height * 0.08)
                            .strokeBorder(locked ? Palette.stroke : Palette.edge, style: .init(lineWidth: 1.5, dash: locked ? [3, 3] : [])))
                    if !locked {
                        RoundedRectangle(cornerRadius: 1).fill(Palette.steel).overlay(RoundedRectangle(cornerRadius: 1).stroke(Palette.edge, lineWidth: 0.8))
                            .frame(width: height * 0.42, height: height * 0.18)
                    }
                }
                .frame(width: height * 0.32, height: height)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
