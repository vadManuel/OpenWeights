import OpenWeightsKit
import SwiftUI
import UIKit

/// One thing earned in a workout, in the order it lands after Save.
struct Achievement: Identifiable {
    enum Kind {
        /// Every best the workout set, as one item (so a beginner's six bests don't each slam in).
        case bests([Best])
        case award(Award, Award.Tier)
    }
    let id: String
    let kind: Kind
    /// How hard it was to earn: 0 a new best, 1 bronze, 2 silver, 3 gold or a secret, 4 platinum, 5 obsidian.
    let weight: Int

    /// Gold and up take the centre with a slam and shake the screen.
    var heavy: Bool { weight >= 3 }

    var award: Award? { if case let .award(a, _) = kind { a } else { nil } }

    static func from(_ a: Award, _ t: Award.Tier) -> Achievement {
        let metal = (Award.Metal.allCases.firstIndex(of: t.metal) ?? 0) + 1
        return .init(id: "\(a.id):\(t.title)", kind: .award(a, t), weight: a.group == .secret ? max(metal, 3) : metal)
    }

    /// Easiest first, rarest last; a secret goes after others of its weight.
    static func ordered(bests: [Best], awards: [(award: Award, tier: Award.Tier)]) -> [Achievement] {
        var out = awards.map { from($0.award, $0.tier) }
        out.sort { a, b in
            let sa = a.award?.group == .secret ? 1 : 0, sb = b.award?.group == .secret ? 1 : 0
            return (a.weight, sa, a.award?.name ?? "") < (b.weight, sb, b.award?.name ?? "")
        }
        if !bests.isEmpty { out.insert(.init(id: "bests", kind: .bests(bests), weight: 0), at: 0) }
        return out
    }
}

/// How each weight lands: shake, push on the ring, chalk and the pause after it.
private struct Impact {
    let shake: CGFloat, rotation: Double, shakeTime: Double, push: CGFloat, dust: Int, dustSpeed: CGFloat, hold: Double

    static func of(_ weight: Int) -> Impact {
        switch weight {
        case 1: .init(shake: 0, rotation: 0, shakeTime: 0, push: 0, dust: 24, dustSpeed: 38, hold: 0.15)
        case 2: .init(shake: 0, rotation: 0, shakeTime: 0, push: 0, dust: 46, dustSpeed: 58, hold: 0.15)
        case 3: .init(shake: 5, rotation: 0.4, shakeTime: 0.28, push: 9, dust: 80, dustSpeed: 85, hold: 0.4)
        case 4: .init(shake: 16, rotation: 1.2, shakeTime: 0.5, push: 13, dust: 120, dustSpeed: 105, hold: 0.5)
        case 5...: .init(shake: 24, rotation: 1.8, shakeTime: 0.65, push: 18, dust: 150, dustSpeed: 120, hold: 0.7)
        default: .init(shake: 0, rotation: 0, shakeTime: 0, push: 0, dust: 14, dustSpeed: 46, hold: 0.15)
        }
    }
}

/// A puff of chalk dust.
/// Chalk thrown from under something that landed on the mat: `count` bits from round its
/// `foot`, skidding out up to `speed` points, then lying where they fell until `life` ends.
private struct Burst: Identifiable {
    let id = UUID()
    var origin: CGPoint
    var start: Date
    var count: Int
    var speed: CGFloat
    var foot: CGFloat = 60
    var life: Double = 2.6
}

/// How each tier hits the mat: how high it drops from (its starting size), how deep the dent
/// goes before it springs back, how many rings run out through the rubber.
private struct MatHit {
    let drop: CGFloat, dent: Double, rings: Int
    static func of(_ weight: Int) -> MatHit {
        switch weight {
        case ...1: .init(drop: 1.3, dent: 0, rings: 0)
        case 2: .init(drop: 1.6, dent: 0, rings: 1)
        case 3: .init(drop: 2.0, dent: 0.35, rings: 1)
        case 4: .init(drop: 3.2, dent: 0.7, rings: 2)
        default: .init(drop: 3.2, dent: 1.0, rings: 3)
        }
    }
}

/// The mat pressed into a bowl, lit from the top left: dark in the middle, the inner wall in
/// shadow at the top left and lit at the bottom right, a raised lip lit the other way.
private struct MatDent: View, Animatable {
    var depth: Double
    let radius: CGFloat
    nonisolated var animatableData: Double { get { depth } set { depth = newValue } }

    var body: some View {
        // Below zero the rubber is bouncing back up past flat: a bump, lit in the middle.
        let bump = depth < 0
        let d = min(1, abs(depth))
        let core: Color = bump ? .white : .black
        ZStack {
            Circle().fill(RadialGradient(gradient: Gradient(stops: [
                .init(color: core.opacity((bump ? 0.22 : 0.78) * d), location: 0), .init(color: core.opacity((bump ? 0.12 : 0.55) * d), location: 0.55),
                .init(color: core.opacity((bump ? 0.04 : 0.2) * d), location: 0.9), .init(color: .clear, location: 1)]),
                center: .center, startRadius: 0, endRadius: radius))
            Circle().stroke(LinearGradient(stops: [.init(color: (bump ? Color.white : .black).opacity((bump ? 0.3 : 0.85) * d), location: 0), .init(color: .clear, location: 0.5),
                                                   .init(color: (bump ? Color.black : .white).opacity((bump ? 0.6 : 0.3) * d), location: 1)],
                                           startPoint: UnitPoint(x: 0.15, y: 0.15), endPoint: UnitPoint(x: 0.85, y: 0.85)), lineWidth: 26 * d)
                .frame(width: radius * 1.8, height: radius * 1.8).blur(radius: 3.5)
            Circle().stroke(LinearGradient(stops: [.init(color: (bump ? Color.black : .white).opacity((bump ? 0.45 : 0.3) * d), location: 0), .init(color: .clear, location: 0.5),
                                                   .init(color: (bump ? Color.white : .black).opacity((bump ? 0.2 : 0.6) * d), location: 1)],
                                           startPoint: UnitPoint(x: 0.15, y: 0.15), endPoint: UnitPoint(x: 0.85, y: 0.85)), lineWidth: 16 * d)
                .frame(width: radius * 2.12, height: radius * 2.12).blur(radius: 3.5)
        }
        .frame(width: radius * 2, height: radius * 2)
        .allowsHitTesting(false)
    }
}

/// Rings running out through the rubber from a landing, one after another, and bouncing like
/// rubber does: out, back in past where they started, out a little less, then still.
private struct MatRings: View, Animatable {
    var wave: Double
    let rings: Int
    let radius: CGFloat
    nonisolated var animatableData: Double { get { wave } set { wave = newValue } }

    var body: some View {
        ZStack {
            ForEach(0..<rings, id: \.self) { j in
                let lag = Double(j) * 0.08
                let p = min(1, max(0, (wave - lag) / (1 - lag)))
                // A damped wobble: two swings, each smaller.
                let swing = exp(-2.6 * p) * sin(2 * .pi * 1.6 * p)
                let size = radius * 2 * (1.25 + 0.9 * (1 + 0.35 * Double(j)) * swing)
                Circle().stroke(Color.white.opacity(p > 0 ? (1 - p) * 0.38 * (1 - 0.25 * Double(j)) : 0), lineWidth: 6 - CGFloat(j) * 1.5)
                    .frame(width: max(0, size), height: max(0, size))
                    .blur(radius: 4)
            }
        }
        .allowsHitTesting(false)
    }
}

/// After Save: the rank on the bar (the score counting up, the next rank's plate filling, a
/// rank crossed slamming on), then the bests, then the awards one at a time (the rarer, the
/// bigger the drop: platinum and obsidian smash in with a flash and a shockwave), then the shelf. History awards (from
/// Apple Health, the assistant, a restore) skip straight to the awards.
struct CelebrationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let c: Celebration

    /// `intro`: the bare mat while the screen comes up, so nothing shows before the first beat.
    enum Step: Equatable { case intro, rank, bests, award(Int), shelf }

    @State private var step: Step = .intro
    @State private var scoreShown: Double?
    /// The rank crossed this workout, once its plate has landed.
    @State private var slammed = false
    /// How many of the held plates are on the bar (they go on one at a time).
    @State private var onBar = Int.max
    /// The plate sliding on from the right, and how far it still has to go.
    @State private var incoming: Score.Rank?
    @State private var incomingOffset: CGFloat = 0
    /// The next plate's dashed place at the end of the bar (fades in once the plates are on).
    @State private var nextShown = true
    /// The whole bar, shoved left by a plate landing; it springs back.
    @State private var shove: CGFloat = 0
    /// The plate reached this workout, big in the middle: `appear` 0–1, then `spin` 0–1 as it
    /// turns, shrinks and heads for the bar's end.
    @State private var bigPlate: Score.Rank?
    @State private var bigAppear = 0.0
    @State private var bigSpin = 0.0
    /// The wave a slammed plate sends out, rolling left (0–1), and where it started.
    @State private var shoveWave = 0.0
    /// The shelf's buttons, faded in on their own when the shelf follows the bar (the rest of
    /// the screen is the same, so it doesn't fade).
    @State private var buttonsIn = 1.0
    @State private var waveRank: Score.Rank?
    @State private var flood = 0.0
    @State private var bestsShown = 0
    @State private var landed = false
    /// The white flash and the shockwave of a heavy landing.
    @State private var flash = 0.0
    @State private var wave = 0.0
    @State private var dentDepth = 0.0
    /// Where the award sits on screen, for its chalk.
    @State private var artCenter: CGPoint?
    @State private var shakeTrigger = 0
    @State private var shake = Impact.of(0)
    @State private var bursts: [Burst] = []
    @State private var run: Task<Void, Never>?
    @State private var open: Award?
    @State private var remind = false
    @State private var showReminder = false

    // MARK: What's in it

    /// The rank this workout reached for the first time, or a plate it put back on the tree
    /// (either way its plate slams on).
    private var rankUp: Score.Rank? {
        guard c.kind == .workout else { return nil }
        let reached = c.achievements.compactMap { a -> Score.Rank? in
            if case let .award(award, tier) = a.kind, award.id == "rank" { tier.rank } else { nil }
        }
        return (reached + [c.regained].compactMap { $0 }).max { $0.threshold < $1.threshold }
    }

    /// The plate went back on rather than on for the first time.
    private var backOn: Bool { rankUp != nil && rankUp == c.regained }

    private var bests: [Best] {
        c.achievements.compactMap { if case let .bests(l) = $0.kind { l } else { nil } }.first ?? []
    }

    /// Awards in landing order; a rank the bar already showed isn't repeated.
    private var awards: [Achievement] {
        c.achievements.filter { a in
            guard let award = a.award else { return false }
            return !(award.id == "rank" && rankUp != nil)
        }
    }

    private var hasRank: Bool { c.kind == .workout && c.score != nil }
    private var start: Double { (c.score ?? 0) - (c.change ?? 0) }

    /// Ranks on the bar now: those held, less the one crossed this workout until it lands.
    private var held: [Score.Rank] {
        let top = c.rank ?? .bar
        return Score.Rank.allCases.filter { $0 != .bar && $0.threshold <= top.threshold && ($0 != rankUp || slammed) }
    }

    private var nextRank: Score.Rank? { (held.last ?? .bar).next }

    private var fill: Double {
        guard let n = nextRank else { return 1 }
        let from = (held.last ?? .bar).threshold
        return ((scoreShown ?? start) - from) / (n.threshold - from)
    }

    var body: some View {
        ZStack {
            if flood > 0, let r = rankUp {
                RadialGradient(colors: [RankPlate(rank: r).color.opacity(0.85), RankPlate(rank: r).color.opacity(0.25), .clear],
                               center: .center, startRadius: 10, endRadius: 520)
                    .opacity(flood).ignoresSafeArea().allowsHitTesting(false)
            }
            Group {
                switch step {
                case .intro: Color.clear
                case .rank: rankStage
                case .bests: bestsStage
                case let .award(i): awardStage(i)
                case .shelf: shelf
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .keyframeAnimator(initialValue: 0.0, trigger: shakeTrigger) { content, t in
                let env = (1 - t) * exp(-3 * t)
                let wave = sin(t * shake.shakeTime * 18 * 2 * .pi)
                return content
                    .offset(x: shake.shake * env * wave, y: shake.shake * 0.5 * env * sin(t * shake.shakeTime * 13 * 2 * .pi))
                    .rotationEffect(.degrees(shake.rotation * env * wave))
            } keyframes: { _ in
                MoveKeyframe(0.0)
                LinearKeyframe(1.0, duration: max(0.01, shake.shakeTime))
            }
        }
        .overlay { dust.allowsHitTesting(false) }
        .overlay { Color.white.opacity(flash).ignoresSafeArea().allowsHitTesting(false) }
        .contentShape(Rectangle())
        .onTapGesture { fastForward() }
        .screenBackground()
        .safeAreaInset(edge: .bottom) { bottom }
        .sheet(item: $open) { AwardSheet(award: $0) }
        .task {
            remind = c.kind == .workout && SupportStore.shared.shouldRemind(workoutCount: model.history.count)
            Haptics.prepare()
            await CuePlayer.shared.prepareThuds()
            await CuePlayer.shared.beginCelebration()
            await play()
        }
        .task(id: step == .shelf) {
            guard step == .shelf, remind else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            withAnimation(.smooth(duration: 0.5)) { showReminder = true }
        }
        .onDisappear { run?.cancel(); Haptics.stop(); CuePlayer.shared.endCelebration() }
    }

    // MARK: Stages

    private var header: some View {
        VStack(spacing: 4) {
            Text(c.kind == .history ? "From your history" : "\(c.workoutName) saved")
                .font(.subheadline.weight(.bold)).foregroundStyle(Palette.accentText)
            if let shown = scoreShown ?? c.score, c.kind == .workout {
                // "+14" sits centred under the score in a slot of its own, so the score never moves.
                let big = step == .rank || step == .shelf
                VStack(spacing: 6) {
                    Text(shown.scoreText).font(.stamped(big ? 64 : 44, weight: .black)).foregroundStyle(Palette.text)
                        .contentTransition(.numericText(value: shown))
                    if let ch = c.change {
                        Text("+\(ch.scoreText)").font(.headline.weight(.heavy)).foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 3).background(Palette.accent, in: Capsule())
                            .opacity(step != .rank || (scoreShown ?? 0) >= (c.score ?? 0) ? 1 : 0)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Strength \((c.score ?? 0).scoreText)" + (c.change.map { ", up \($0.scoreText)" } ?? ""))
            } else if c.kind == .history {
                Text(awards.count == 1 ? "A new award" : "\(awards.count) new awards").font(.stamped(36, weight: .black)).foregroundStyle(Palette.text)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }

    private var nextLine: String {
        guard let n = nextRank else { return "Top rank" }
        return "\(max(1, Int((n.threshold - (c.score ?? start)).rounded(.up)))) to \(n.name)"
    }

    /// The score, the bar and the line under it. The rank step and the shelf both start with
    /// it, at the same place, so going on to the shelf moves nothing: Done just appears.
    private var rankBlock: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20)
            Spacer().frame(height: 64)
            // From the screen's left edge: no side padding.
            RankBarView(held: Array(held.prefix(onBar)), next: nextShown ? nextRank : nil, fill: fill,
                        landed: slammed ? rankUp : nil, incoming: incoming, incomingOffset: incomingOffset)
                .offset(x: shove)
            Spacer().frame(height: 32)
            VStack(spacing: 8) {
                if slammed, let r = rankUp, (scoreShown ?? 0) < (c.score ?? 0) || flood > 0.3 {
                    Text(r.name).font(.stamped(46, weight: .black)).foregroundStyle(Palette.text)
                    Text(backOn ? "Plate back on" : "Rank up").font(.headline).foregroundStyle(Palette.text)
                } else if nextShown, incoming == nil, rankUp == nil || slammed {
                    // (Before a new plate lands, "to" the plate it's about to reach would read wrong.)
                    Text(nextLine).font(.title3.weight(.bold)).foregroundStyle(Palette.text)
                    if !c.movers.isEmpty, (scoreShown ?? 0) >= (c.score ?? 0) {
                        Text("\(c.movers.joined(separator: " and ")) moved it").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 90, alignment: .top)
            .padding(.horizontal, 20)
            .transaction { $0.animation = nil } // the rank's name gives way at once, never on top of the next line
        }
    }

    private var rankStage: some View {
        VStack(spacing: 0) {
            rankBlock
            Spacer(minLength: 0)
        }
        .overlayPreferenceValue(RankSlots.self) { slots in
            GeometryReader { geo in
                if let w = waveRank, let slot = slots[w] {
                    ShoveWaves(t: shoveWave, origin: CGPoint(x: geo[slot].midX, y: geo[slot].midY))
                }
                if let r = bigPlate {
                    // Over everything: the floor dims under the new plate while it's big.
                    Palette.ground.opacity(0.82 * bigAppear * (1 - bigSpin)).ignoresSafeArea()
                    let slot = slots[r].map { geo[$0] } ?? CGRect(x: geo.size.width - 60, y: geo.size.height / 2, width: 26, height: 150)
                    BigRankPlate(rank: r, appear: bigAppear, spin: bigSpin,
                                 center: CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.46),
                                 end: CGPoint(x: geo.size.width + 10, y: slot.midY))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var bestsStage: some View {
        VStack(spacing: 18) {
            header
            Text(bests.count == 1 ? "New best" : "\(bests.count) new bests").font(.stamped(32, weight: .black)).foregroundStyle(Palette.text)
                .padding(.top, 20)
            VStack(spacing: 10) {
                ForEach(Array(bests.prefix(6).enumerated()), id: \.element.id) { i, b in
                    if i < bestsShown { bestCard(b, fresh: i == bestsShown - 1).transition(.scale(scale: 1.15).combined(with: .opacity)) }
                }
                if bests.count > 6, bestsShown >= 6 {
                    Text("and \(bests.count - 6) more").font(.subheadline).foregroundStyle(Palette.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
    }

    private func bestCard(_ b: Best, fresh: Bool) -> some View {
        HStack(spacing: 12) {
            TapeTag("Best", .best)
            VStack(alignment: .leading, spacing: 2) {
                Text(bestText.title(b)).font(.body.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(2)
                Text(bestText.line(b)).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { if fresh { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.best, lineWidth: 2) } }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func awardStage(_ i: Int) -> some View {
        let a = awards[i]
        let big = a.weight >= 4
        VStack(spacing: 14) {
            Spacer(minLength: 40)
            if case let .award(award, tier) = a.kind {
                let matHit = MatHit.of(a.weight)
                let size: CGFloat = big ? 210 : a.heavy ? 180 : 160
                ZStack {
                    AwardArt(award, tier: tier, size: size)
                        .drawingGroup()
                        // The mat answers under it: a dent that springs back, rings through the
                        // rubber. Behind it and outside the layout (the rings outgrow the screen).
                        .background {
                            ZStack {
                                if matHit.dent > 0 { MatDent(depth: dentDepth, radius: size * 0.8) }
                                if matHit.rings > 0 { MatRings(wave: wave, rings: matHit.rings, radius: size * 0.55) }
                            }
                            .frame(width: 0, height: 0)
                        }
                        .onGeometryChange(for: CGPoint.self) { CGPoint(x: $0.frame(in: .global).midX, y: $0.frame(in: .global).midY) } action: { artCenter = $0 }
                        // Dropped from above the mat: the heavier, the higher (it starts bigger).
                        .scaleEffect(landed ? 1 : (reduceMotion ? 1 : matHit.drop))
                        .opacity(landed ? 1 : 0)
                        .onTapGesture { if step == .award(i), landed { open = award } }
                }
                .frame(height: 260)
                VStack(spacing: 6) {
                    Text(tier.title).font(.stamped(big ? 38 : 34, weight: .black)).foregroundStyle(Palette.text).multilineTextAlignment(.center)
                        .lineLimit(2).minimumScaleFactor(0.7)
                    Text("\(tier.finish) · \(award.name)").font(.headline).foregroundStyle(Palette.secondary)
                }
                .opacity(landed ? 1 : 0)
                .padding(.top, 14)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 20)
            if awards.count > 1 {
                HStack(spacing: 6) {
                    ForEach(awards.indices, id: \.self) { k in
                        Capsule().fill(k <= i ? Palette.accent : Palette.well).frame(width: k == i ? 18 : 8, height: 8)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: Shelf

    private var shelf: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Exactly the rank step's top, so nothing moves when the shelf comes.
                if hasRank { rankBlock } else { header.padding(.horizontal, 20) }
                VStack(alignment: .leading, spacing: 18) {
                // The workout's numbers, calories included: only here at the end, never during it.
                if c.kind == .workout, let id = c.sessionId, let session = model.history.first(where: { $0.id == id }) {
                    WorkoutStats(session: session)
                }
                if !bests.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(bests.count == 1 ? "New best" : "\(bests.count) new bests").font(.headline).foregroundStyle(Palette.text)
                            .accessibilityAddTraits(.isHeader)
                        Button { if let id = c.sessionId { model.openWorkout(id) } } label: {
                            VStack(spacing: 0) {
                                ForEach(Array(bests.prefix(5).enumerated()), id: \.element.id) { k, b in
                                    if k > 0 { Divider().overlay(Palette.hairline) }
                                    HStack {
                                        Text(bestText.title(b)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                                        Spacer(minLength: 8)
                                        Text(bestText.line(b).components(separatedBy: ", was").first ?? "").font(.subheadline).monospacedDigit()
                                            .foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.8)
                                    }
                                    .frame(minHeight: 44)
                                }
                            }
                            .padding(.horizontal, 14)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the workout")
                    }
                }
                if !awards.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if c.kind == .workout {
                            Text(awards.count == 1 ? "New award" : "\(awards.count) new awards").font(.headline).foregroundStyle(Palette.text)
                                .accessibilityAddTraits(.isHeader)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(awards.reversed()) { a in
                                if case let .award(award, tier) = a.kind {
                                    Button { open = award } label: {
                                        VStack(spacing: 6) {
                                            AwardArt(award, tier: tier, size: 84).frame(height: 96)
                                            Text(tier.title).font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                                                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                                            Text(tier.finish).font(.caption).foregroundStyle(Palette.secondary)
                                        }
                                        .padding(12).frame(maxWidth: .infinity, minHeight: 168)
                                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityHint("Opens the award")
                                }
                            }
                        }
                    }
                }
                if showReminder { SupportReminderCard().transition(.opacity) }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 12)
        }
    }

    // MARK: Buttons

    private var bottom: some View {
        VStack(spacing: 4) {
            if step == .shelf {
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
                    .opacity(buttonsIn)
                if !awards.isEmpty {
                    Button {
                        dismiss()
                        model.tab = .progress
                        model.progressView = .trends
                        var path = NavigationPath(); path.append(AwardsRoute()); model.progressPath = path
                    } label: { Text("See all awards").frame(maxWidth: .infinity) }
                    .buttonStyle(TextActionStyle(font: .body.weight(.semibold)))
                }
            } else {
                Button { toShelf() } label: { Text("Skip to shelf").frame(maxWidth: .infinity, minHeight: 52) }
                    .buttonStyle(TextActionStyle(kind: .quiet, font: .body.weight(.semibold)))
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 4)
    }

    private var bestText: BestText { BestText(units: model.units) }

    // MARK: Chalk

    /// Seen from above: each bit of chalk starts at the edge of what landed, skids out along
    /// the mat (fast, then dragged to a stop), biggest mid-flight because it's off the floor, then
    /// lies flat where it fell, stretched the way it flew, fading. A haze hangs over big ones.
    private var dust: some View {
        GeometryReader { geo in
          let o = geo.frame(in: .global).origin
          TimelineView(.animation(minimumInterval: 1 / 60, paused: bursts.isEmpty)) { tl in
            Canvas { ctx, _ in
                ctx.translateBy(x: -o.x, y: -o.y)
                let now = tl.date
                let flight = 0.55
                for b in bursts {
                    let t = now.timeIntervalSince(b.start)
                    guard t >= 0, t < b.life else { continue }
                    let ph = min(1, t / flight)
                    let fade = t < flight ? 1 : max(0, 1 - (t - flight) / (b.life - flight))
                    if b.count >= 60, t > 0.12 {
                        // The haze over the ring, fading.
                        ctx.drawLayer { l in
                            l.addFilter(.blur(radius: 14))
                            let r = b.foot + b.speed * (t < flight ? 0.55 : 0.8)
                            l.stroke(Path(ellipseIn: CGRect(x: b.origin.x - r, y: b.origin.y - r, width: 2 * r, height: 2 * r)),
                                     with: .color(Palette.text.opacity(0.10 * fade)), lineWidth: b.speed * 0.6)
                        }
                    }
                    var rng = SeededRandom(seed: UInt64(bitPattern: Int64(b.id.hashValue)))
                    for _ in 0..<b.count {
                        let ang = rng.next() * 2 * .pi, sp = 0.35 + 0.65 * rng.next(), start = b.foot * (0.85 + 0.2 * rng.next())
                        let size = 1.4 + 2.4 * rng.next(), alpha = 0.35 + 0.5 * rng.next(), lie = 0.18 + 0.32 * rng.next()
                        let d = start + b.speed * sp * (1 - exp(-4 * ph)) / (1 - exp(-4))
                        let p = CGPoint(x: b.origin.x + d * cos(ang), y: b.origin.y + d * 0.96 * sin(ang))
                        if t < flight {
                            let lift = sin(.pi * min(1, ph / 0.9))
                            let s = size * (1 + 1.3 * lift)
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)),
                                     with: .color(Palette.text.opacity(alpha * (0.75 + 0.25 * lift))))
                        } else {
                            let len = size * (1.6 + 1.8 * sp), h = size * 0.38
                            let speck = Path(ellipseIn: CGRect(x: -len / 2, y: -h / 2, width: len, height: h))
                                .applying(CGAffineTransform(rotationAngle: ang).concatenating(CGAffineTransform(translationX: p.x, y: p.y)))
                            ctx.fill(speck, with: .color(Palette.text.opacity(lie * fade * 1.4)))
                        }
                    }
                }
            }
          }
        }
        .ignoresSafeArea()
    }

    private func puff(count: Int, speed: CGFloat, foot: CGFloat = 60, at point: CGPoint? = nil, life: Double = 2.6) {
        guard count > 0, !reduceMotion else { return }
        let bounds = UIScreen.main.bounds
        let now = Date()
        bursts.removeAll { now.timeIntervalSince($0.start) > $0.life }
        bursts.append(Burst(origin: point ?? CGPoint(x: bounds.midX, y: bounds.midY - 40), start: now, count: count, speed: speed, foot: foot, life: life))
    }

    private func hit(_ weight: Int, sound: ThudSound? = nil) {
        Haptics.land(weight)
        CuePlayer.shared.play(sound ?? (weight >= 4 ? .bigSlam : weight == 3 ? .slam : .clank))
        let h = Impact.of(weight)
        let onAward: Bool = if case .award = step { true } else { false }
        // The chalk lies there for the award's moment, then is gone before the next lands.
        let life = weight >= 4 ? 2.4 : weight == 3 ? 1.7 : 1.3
        puff(count: h.dust, speed: h.dustSpeed, foot: onAward ? (weight >= 4 ? 80 : 62) : 70, at: onAward ? artCenter : nil, life: life)
        if weight >= 3, !reduceMotion { shake = h; shakeTrigger += 1 }
    }

    // MARK: Sequence

    /// The steps after `step`, in order.
    private func steps(after s: Step?) -> [Step] {
        var all: [Step] = []
        if hasRank { all.append(.rank) }
        if !bests.isEmpty, c.kind == .workout { all.append(.bests) }
        all += awards.indices.map { .award($0) }
        all.append(.shelf)
        guard let s, let i = all.firstIndex(of: s) else { return all }
        return Array(all.dropFirst(i + 1))
    }

    private func play() async {
        if voiceOver || (!hasRank && bests.isEmpty && awards.isEmpty) {
            scoreShown = c.score; slammed = true; bestsShown = bests.count
            step = .shelf
            let said = awards.reversed().map { a in title(a) }
            if !said.isEmpty { AccessibilityNotification.Announcement("\(said.count) new: " + said.joined(separator: ", ")).post() }
            return
        }
        // Let the screen finish coming up (and the launch settle) before the first beat.
        try? await Task.sleep(for: .milliseconds(c.kind == .history ? 700 : 400))
        start(steps(after: nil))
    }

    private func start(_ list: [Step]) {
        run?.cancel()
        run = Task { @MainActor in
            for s in list {
                if Task.isCancelled { return }
                await perform(s)
            }
        }
    }

    private func perform(_ s: Step) async {
        switch s {
        case .intro:
            break
        case .rank:
            // The plates held go on one at a time, each sliding in from the right.
            let plates = held
            onBar = reduceMotion ? plates.count : 0
            nextShown = reduceMotion
            incoming = nil; shove = 0; bigPlate = nil
            step = .rank
            scoreShown = start
            try? await Task.sleep(for: .milliseconds(300))
            if !reduceMotion {
                for r in plates {
                    if Task.isCancelled { return }
                    await slideOn(r, hard: false)
                    try? await Task.sleep(for: .milliseconds(140))
                }
                // The next plate's place fades in at the end, and fills as the score counts.
                withAnimation(.easeOut(duration: 0.35)) { nextShown = true }
                try? await Task.sleep(for: .milliseconds(350))
            }
            let target = c.score ?? start
            if let r = rankUp, r.threshold > start, r.threshold <= target + 0.5 {
                withAnimation(.easeIn(duration: 0.7)) { scoreShown = r.threshold }
                try? await Task.sleep(for: .milliseconds(750))
                if Task.isCancelled { return }
                if !reduceMotion {
                    // The new plate covers the middle, face-on, for a beat...
                    bigPlate = r; bigAppear = 0; bigSpin = 0
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { bigAppear = 1 }
                    Haptics.land(2)
                    CuePlayer.shared.play(.clank)
                    try? await Task.sleep(for: .milliseconds(1000))
                    if Task.isCancelled { return }
                    // ...spins, shrinks and heads off to the right of the bar...
                    withAnimation(.easeIn(duration: 0.6)) { bigSpin = 1 }
                    try? await Task.sleep(for: .milliseconds(600))
                    bigPlate = nil
                    // ...and comes on side-on, hard.
                    nextShown = false
                    await slideOn(r, hard: true)
                } else {
                    slammed = true
                }
                Haptics.land(4)
                CuePlayer.shared.play(.rankUp)
                if !reduceMotion { withAnimation(.easeOut(duration: 0.25)) { flood = 1 } }
                try? await Task.sleep(for: .milliseconds(1300))
                withAnimation(.easeOut(duration: 0.6)) { flood = 0 }
                withAnimation(.easeOut(duration: 0.35)) { nextShown = true }
            }
            withAnimation(.easeOut(duration: 0.6)) { scoreShown = target }
            slammed = slammed || rankUp == nil
            try? await Task.sleep(for: .milliseconds(c.change == nil ? 900 : 1500))
        case .bests:
            withAnimation(.smooth(duration: 0.25)) { step = .bests }
            try? await Task.sleep(for: .milliseconds(250))
            for i in bests.prefix(6).indices {
                if Task.isCancelled { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { bestsShown = i + 1 }
                Haptics.land(0)
                CuePlayer.shared.play(.tick)
                try? await Task.sleep(for: .milliseconds(420))
            }
            try? await Task.sleep(for: .milliseconds(700))
        case let .award(i):
            let a = awards[i]
            let big = a.weight >= 4
            let matHit = MatHit.of(a.weight)
            landed = false; wave = 0; dentDepth = 0
            bursts.removeAll()
            withAnimation(.smooth(duration: 0.25)) { step = .award(i) }
            // The rare ones: an empty beat first, so the drop lands harder.
            try? await Task.sleep(for: .milliseconds(big ? 650 : 250))
            if Task.isCancelled { return }
            // Everything drops: in, then down onto the mat.
            withAnimation(.easeIn(duration: big ? 0.22 : a.heavy ? 0.18 : 0.15)) { landed = true }
            try? await Task.sleep(for: .milliseconds(big ? 220 : a.heavy ? 180 : 150))
            hit(a.weight)
            if !reduceMotion {
                if matHit.dent > 0 {
                    dentDepth = matHit.dent
                    // The rubber springs back (a touch past flat, then settles).
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.32).delay(0.06)) { dentDepth = 0 }
                }
                if matHit.rings > 0 { withAnimation(.linear(duration: 1.5)) { wave = 1 } }
                if big {
                    flash = 0.45
                    withAnimation(.easeOut(duration: 0.35)) { flash = 0 }
                }
            }
            if a.weight >= 5, !reduceMotion {
                // The aftershock.
                try? await Task.sleep(for: .milliseconds(320))
                shake = Impact(shake: 7, rotation: 0.4, shakeTime: 0.3, push: 0, dust: 0, dustSpeed: 0, hold: 0)
                shakeTrigger += 1
                puff(count: 60, speed: 150, foot: 90, at: artCenter)
            }
            try? await Task.sleep(for: .milliseconds(big ? 1900 : a.heavy ? 1300 : 1000))
        case .shelf:
            toShelf()
        }
    }

    /// One plate slides on from the right and hits the one before it (or the collar): the
    /// bar is shoved left and springs back, a different distance each time. A new plate
    /// (`hard`) shoves much further, overshoots, and sends a wave rolling out to the left.
    private func slideOn(_ r: Score.Rank, hard: Bool) async {
        incoming = r
        incomingOffset = 300
        withAnimation(.easeIn(duration: hard ? 0.22 : 0.3)) { incomingOffset = 0 }
        try? await Task.sleep(for: .milliseconds(hard ? 220 : 300))
        if Task.isCancelled { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            incoming = nil
            if hard { slammed = true; onBar = Int.max } else { onBar = min(onBar, held.count) + 1 }
        }
        let distance = hard ? CGFloat.random(in: 24...32) : CGFloat.random(in: 5...12)
        withAnimation(.easeOut(duration: 0.05)) { shove = -distance }
        if hard {
            waveRank = r
            shoveWave = 0
            withAnimation(.easeOut(duration: 1.5)) { shoveWave = 1 }
        } else {
            Haptics.land(1)
            CuePlayer.shared.play(.clank)
        }
        try? await Task.sleep(for: .milliseconds(50))
        withAnimation(.spring(response: hard ? 0.55 : 0.32, dampingFraction: hard ? 0.3 : 0.45)) { shove = 0 }
    }

    /// A tap: finish what's moving and go on to the next step.
    private func fastForward() {
        guard step != .shelf else { return }
        Haptics.stop()
        scoreShown = scoreShown.map { _ in c.score ?? start }
        if step == .rank { slammed = true; flood = 0; scoreShown = c.score; settleBar() }
        start(steps(after: step))
    }

    /// Everything on the bar, still.
    private func settleBar() {
        onBar = Int.max; nextShown = true; incoming = nil; shove = 0; bigPlate = nil; shoveWave = 0; waveRank = nil
    }

    private func toShelf() {
        run?.cancel()
        Haptics.stop()
        scoreShown = c.score; slammed = true; flood = 0; bestsShown = bests.count; flash = 0; settleBar()
        if step == .rank {
            // Same score, bar and line: swap without a fade, so nothing dims or moves; only Done comes in.
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { buttonsIn = 0; step = .shelf }
            withAnimation(.easeOut(duration: 0.3)) { buttonsIn = 1 }
        } else {
            withAnimation(.smooth(duration: 0.3)) { step = .shelf }
        }
    }

    private func title(_ a: Achievement) -> String {
        switch a.kind {
        case let .award(_, t): t.title
        case let .bests(l): l.count == 1 ? "New best: \(bestText.title(l[0]))" : "\(l.count) new bests"
        }
    }
}

/// On Today: history awards that arrived while something else was on screen.
struct HistoryAwardsCard: View {
    @Environment(AppModel.self) private var model
    let c: Celebration

    var body: some View {
        Button { model.openPendingHistory() } label: {
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    ForEach(c.achievements.suffix(3).reversed()) { a in
                        if case let .award(award, tier) = a.kind { AwardArt(award, tier: tier, size: 38) }
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.achievements.count == 1 ? "A new award" : "\(c.achievements.count) new awards")
                        .font(.headline).foregroundStyle(Palette.text)
                    Text("From your history").font(.subheadline).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .padding(16)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// The landing taps: light for the easy ones, heavy for gold, a rumble for obsidian.
@MainActor
private enum Haptics {
    static var rumble: Task<Void, Never>?

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)

    /// Warm the Taptic Engine before the first landing, so it doesn't lag behind the slam.
    static func prepare() { [light, medium, heavy, rigid].forEach { $0.prepare() } }

    static func land(_ weight: Int) {
        switch weight {
        case ...1: light.impactOccurred()
        case 2: medium.impactOccurred()
        case 3: heavy.impactOccurred()
        case 4:
            heavy.impactOccurred()
            rumble = Task { try? await Task.sleep(for: .milliseconds(90)); rigid.impactOccurred() }
        default:
            heavy.impactOccurred(intensity: 1)
            rumble = Task {
                for k in 0..<9 {
                    try? await Task.sleep(for: .milliseconds(55))
                    if Task.isCancelled { return }
                    heavy.impactOccurred(intensity: 0.85 - Double(k) * 0.08)
                }
            }
        }
        prepare()
    }

    static func stop() { rumble?.cancel() }
}
