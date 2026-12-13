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
        case 3: .init(shake: 5, rotation: 0.4, shakeTime: 0.28, push: 9, dust: 46, dustSpeed: 120, hold: 0.4)
        case 4: .init(shake: 10, rotation: 0.8, shakeTime: 0.38, push: 13, dust: 80, dustSpeed: 165, hold: 0.5)
        case 5...: .init(shake: 16, rotation: 1.2, shakeTime: 0.5, push: 18, dust: 130, dustSpeed: 230, hold: 0.7)
        default: .init(shake: 0, rotation: 0, shakeTime: 0, push: 0, dust: 14, dustSpeed: 46, hold: 0.15)
        }
    }
}

/// A puff of chalk dust.
private struct Burst: Identifiable {
    let id = UUID()
    var origin: CGPoint
    var start: Date
    var count: Int
    var speed: CGFloat
    var life: Double = 1.4
}

/// After Save: the score's change, then each new best and award landing on the screen, the
/// easiest first and the rarest last. Gold and up take the centre with a slam that shakes the
/// screen (harder for rarer); the others are pushed back and bounce in. Tap to skip to the end.
struct CelebrationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let c: Celebration

    /// How many have landed.
    @State private var landed = 0
    /// The one in the middle, if any.
    @State private var centre: Int?
    /// Once anything takes the centre, the rest sit in a ring around it (before that, a row).
    @State private var ring = false
    /// Extra distance the ring is pushed out by a landing.
    @State private var push: CGFloat = 0
    /// The squash of the piece that just landed.
    @State private var squash: CGFloat = 1
    @State private var shakeTrigger = 0
    @State private var shake = Impact.of(0)
    @State private var bursts: [Burst] = []
    @State private var scoreShown: Double?
    @State private var settled = false
    @State private var open: Award?
    @State private var run: Task<Void, Never>?
    /// The rare Support OpenWeights reminder goes under the list (only once tips work).
    @State private var remind = false
    @State private var showReminder = false
    /// Where the stage is on screen, for the chalk (drawn over everything).
    @State private var stageFrame: CGRect = .zero

    private var items: [Achievement] { c.achievements }
    private let stageHeight: CGFloat = 330

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                if !items.isEmpty {
                    stage.frame(height: stageHeight).padding(.top, 8)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stageFrame = $0 }
                    if settled { list.transition(.opacity) }
                }
                // After the awards, never on top of them: fades in a moment after everything lands.
                if showReminder { SupportReminderCard().padding(.top, items.isEmpty ? 28 : 8).padding(.bottom, 12).transition(.opacity) }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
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
        .scrollDisabled(!settled)
        .overlay { dust.allowsHitTesting(false) }
        .contentShape(Rectangle())
        .onTapGesture { if !settled { skip() } }
        .screenBackground()
        .safeAreaInset(edge: .bottom) { buttons }
        .sheet(item: $open) { AwardSheet(award: $0) }
        .task {
            remind = SupportStore.shared.shouldRemind(workoutCount: model.history.count)
            await play()
        }
        .task(id: settled) {
            guard settled, remind else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            withAnimation(.smooth(duration: 0.5)) { showReminder = true }
        }
        .onDisappear { run?.cancel() }
    }

    // MARK: Score

    private var header: some View {
        VStack(spacing: 6) {
            Text("\(c.workoutName) saved").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, 36)
            if let score = c.score {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text((scoreShown ?? score).scoreText)
                        .font(.stamped(56, weight: .black)).foregroundStyle(Palette.text)
                        .contentTransition(.numericText(value: scoreShown ?? score))
                    if let ch = c.change {
                        Text("+\(ch.scoreText) strength").font(.headline.weight(.heavy)).foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 4).background(Palette.accent, in: Capsule())
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Strength \(score.scoreText)" + (c.change.map { ", up \($0.scoreText)" } ?? ""))
                if !c.movers.isEmpty {
                    Text("\(c.movers.joined(separator: " and ")) moved it.").font(.subheadline).foregroundStyle(Palette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Stage

    private var stage: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, a in
                    piece(a, big: centre == i)
                        .scaleEffect(scale(i))
                        .opacity(i < landed && inRing(i) ? 1 : 0)
                        .position(spot(i, in: size))
                        .zIndex(centre == i ? 10 : Double(i))
                        .onTapGesture { if !settled { skip() } else if let award = a.award { open = award } }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func scale(_ i: Int) -> CGFloat {
        if i >= landed { return reduceMotion ? 1 : (items[i].heavy ? 1.8 : 0.5) }
        return centre == i ? squash : 1
    }

    /// Where piece `i` sits now: the centre, a row (before anything took the centre) or the ring.
    private func spot(_ i: Int, in size: CGSize) -> CGPoint {
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        if centre == i || (i >= landed && (items[i].heavy || i == finalCentre)) { return mid }
        let others = (0..<max(landed, i + 1)).filter { $0 != centre }
        let k = others.firstIndex(of: i) ?? 0
        if !ring {
            let n = others.count, gap = min(76, (size.width - 40) / CGFloat(max(n, 1)))
            return CGPoint(x: mid.x + (CGFloat(k) - CGFloat(n - 1) / 2) * gap, y: mid.y)
        }
        // Evenly round the centre, the rarest few: past the ring's room the earliest step out
        // (the list below still names every one).
        let shown = Array(others.suffix(Self.ringRoom))
        let j = shown.firstIndex(of: i) ?? 0
        let a = (180 - Double(j) * 360 / Double(max(shown.count, 1))) * .pi / 180
        let r = 120 + push
        let x = mid.x + r * cos(a), y = mid.y - r * 0.92 * sin(a)
        return CGPoint(x: min(max(x, 36), size.width - 36), y: min(max(y, 40), size.height - 40))
    }

    /// How many fit round the centre without touching.
    private static let ringRoom = 10

    /// Still on the stage: the centre, the row, or one of the ring's rarest.
    private func inRing(_ i: Int) -> Bool {
        guard ring, centre != i else { return true }
        let others = (0..<landed).filter { $0 != centre }
        return others.suffix(Self.ringRoom).contains(i)
    }

    @ViewBuilder private func piece(_ a: Achievement, big: Bool) -> some View {
        switch a.kind {
        case let .award(award, tier):
            AwardArt(award, tier: tier, size: big ? (a.heavy ? 150 : 124) : 58)
        case let .bests(list):
            Text(list.count == 1 ? "Best" : "\(list.count) bests")
                .font(.stamped(big ? 30 : 15, weight: .black))
                .foregroundStyle(Palette.onBest)
                .padding(.horizontal, big ? 18 : 8).padding(.vertical, big ? 10 : 5)
                .background(Palette.best, in: RoundedRectangle(cornerRadius: 3))
                .rotationEffect(.degrees(-4))
        }
    }

    // MARK: Settled list

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let i = centre ?? items.indices.last {
                let a = items[i]
                VStack(spacing: 4) {
                    Text(title(a)).font(.stamped(24, weight: .black)).foregroundStyle(Palette.text).multilineTextAlignment(.center)
                    Text(subtitle(a)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .padding(.bottom, 18)
            }
            let rest = items.indices.filter { $0 != (centre ?? items.indices.last) }
            if !rest.isEmpty {
                Text("Also new").font(.subheadline.weight(.bold)).foregroundStyle(Palette.tertiary).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rest.reversed(), id: \.self) { i in row(items[i]) }
            }
        }
        .padding(.bottom, 12)
    }

    @ViewBuilder private func row(_ a: Achievement) -> some View {
        switch a.kind {
        case let .award(award, tier):
            Button { open = award } label: {
                HStack(spacing: 14) {
                    AwardArt(award, tier: tier, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tier.title).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                        Text("\(tier.metal.rawValue.capitalized) · \(award.name)").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the award")
        case let .bests(list):
            // One row: the bests are listed in the workout, which it opens.
            Button { if let id = c.sessionId { model.openWorkout(id) } } label: {
                HStack(spacing: 14) {
                    TapeTag(list.count == 1 ? "Best" : "\(list.count) bests", .best)
                    Text(list.count == 1 ? "\(bestText.title(list[0])): \(bestText.line(list[0]))" : names(list))
                        .font(.body.weight(.semibold)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if c.sessionId != nil { Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary) }
                }
                .frame(minHeight: 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(list.count == 1 ? "New best, \(bestText.title(list[0]))" : "\(list.count) new bests: \(names(list))")
            .accessibilityHint("Opens the workout")
        }
    }

    private func title(_ a: Achievement) -> String {
        switch a.kind {
        case let .award(_, t): t.title
        case let .bests(l): l.count == 1 ? "New best: \(bestText.title(l[0]))" : "\(l.count) new bests"
        }
    }

    private func subtitle(_ a: Achievement) -> String {
        switch a.kind {
        case let .award(award, t): "\(t.metal.rawValue.capitalized) · \(award.name)"
        case let .bests(l): l.count == 1 ? bestText.line(l[0]) : names(l)
        }
    }

    private var bestText: BestText { BestText(units: model.units) }

    /// "Back squat, Romanian deadlift, +2".
    private func names(_ l: [Best]) -> String {
        let n = l.map { bestText.title($0) }
        return n.prefix(2).joined(separator: ", ") + (n.count > 2 ? ", +\(n.count - 2)" : "")
    }

    // MARK: Buttons

    private var buttons: some View {
        VStack(spacing: 4) {
            Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
            if items.contains(where: { $0.award != nil }) {
                Button("See all awards") {
                    dismiss()
                    model.tab = .progress
                    model.progressView = .trends
                    var path = NavigationPath(); path.append(AwardsRoute()); model.progressPath = path
                }
                .font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 4).background { RubberFloor().ignoresSafeArea(edges: .bottom) }
    }

    // MARK: Chalk

    private var dust: some View {
        GeometryReader { geo in
          let o = geo.frame(in: .global).origin
          TimelineView(.animation(minimumInterval: 1 / 60, paused: bursts.isEmpty)) { tl in
            Canvas { ctx, _ in
                ctx.translateBy(x: -o.x, y: -o.y)
                let now = tl.date
                for b in bursts {
                    let t = now.timeIntervalSince(b.start)
                    guard t >= 0, t < b.life else { continue }
                    var rng = SeededRandom(seed: UInt64(bitPattern: Int64(b.id.hashValue)))
                    for _ in 0..<b.count {
                        let ang = rng.next() * 2 * .pi
                        let sp = b.speed * (0.35 + 0.65 * rng.next())
                        let size = 1.4 + 2.6 * rng.next()
                        let reach = sp * (1 - exp(-3.2 * t))
                        let p = CGPoint(x: b.origin.x + reach * cos(ang), y: b.origin.y + reach * 0.75 * sin(ang) + 26 * t * t)
                        let fade = max(0, 1 - t / b.life) * (0.25 + 0.5 * rng.next())
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)),
                                 with: .color(Palette.text.opacity(fade)))
                    }
                }
            }
          }
        }
        .ignoresSafeArea()
    }

    // MARK: Sequence

    private func play() async {
        let final = finalCentre
        if voiceOver || items.isEmpty {
            scoreShown = c.score
            settle(final, animated: false)
            if !items.isEmpty {
                AccessibilityNotification.Announcement("\(items.count) new: " + items.reversed().map(title).joined(separator: ", ")).post()
            }
            return
        }
        let task = Task { @MainActor in
            if let s = c.score, let ch = c.change {
                scoreShown = s - ch
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation(.smooth(duration: 0.6)) { scoreShown = s }
                if !reduceMotion { puff(at: CGPoint(x: stageFrame.midX, y: stageFrame.minY - 60), count: 18, speed: 60) }
                try? await Task.sleep(for: .milliseconds(650))
            } else {
                scoreShown = c.score
                try? await Task.sleep(for: .milliseconds(300))
            }
            for i in items.indices {
                if Task.isCancelled { return }
                await land(i, toCentre: i == final || items[i].heavy)
            }
            if Task.isCancelled { return }
            if !reduceMotion { finale() }
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.smooth(duration: 0.3)) { settled = true }
        }
        run = task
        await task.value
    }

    /// The piece that ends in the middle: the rarest (the last), heavy or not.
    private var finalCentre: Int? { items.isEmpty ? nil : items.count - 1 }

    private func land(_ i: Int, toCentre: Bool) async {
        let a = items[i]
        let hit = Impact.of(a.weight)
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.25)) { if toCentre { centre = i; ring = true }; landed = i + 1 }
            Haptics.land(a.weight)
            try? await Task.sleep(for: .milliseconds(350))
            return
        }
        if toCentre {
            // The others make space: the old centre steps back into the ring, the ring opens a little.
            withAnimation(.snappy(duration: 0.25)) { centre = nil; ring = true; push = a.heavy ? 8 : 0 }
            try? await Task.sleep(for: .milliseconds(a.heavy ? 260 : 120))
            withAnimation(a.heavy ? .easeIn(duration: 0.18) : .spring(response: 0.35, dampingFraction: 0.6)) {
                centre = i; landed = i + 1
            }
            try? await Task.sleep(for: .milliseconds(a.heavy ? 180 : 60))
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.62)) { landed = i + 1 }
            try? await Task.sleep(for: .milliseconds(60))
        }
        // Impact.
        Haptics.land(a.weight)
        puff(at: CGPoint(x: stageFrame.midX, y: stageFrame.midY), count: hit.dust, speed: hit.dustSpeed)
        if a.heavy {
            shake = hit
            shakeTrigger += 1
            squash = 0.94
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { squash = 1 }
            withAnimation(.spring(response: 0.16, dampingFraction: 0.9)) { push = hit.push + 8 }
            try? await Task.sleep(for: .milliseconds(110))
            withAnimation(.spring(response: 0.38, dampingFraction: 0.45)) { push = 0 }
            if a.weight >= 5 {
                try? await Task.sleep(for: .milliseconds(300))
                shake = Impact(shake: 4, rotation: 0.2, shakeTime: 0.25, push: 0, dust: 0, dustSpeed: 0, hold: 0)
                shakeTrigger += 1
            }
        }
        try? await Task.sleep(for: .milliseconds(Int(hit.hold * 1000)))
    }

    /// Bigger days get a bigger cloud: a cloud behind the score for 3+, a chalk clap for an obsidian.
    private func finale() {
        if items.contains(where: { $0.weight >= 5 }) {
            puff(at: CGPoint(x: stageFrame.midX, y: stageFrame.midY), count: 200, speed: 340, life: 2.2)
        } else if items.count >= 3 {
            puff(at: CGPoint(x: stageFrame.midX, y: stageFrame.minY - 60), count: 70, speed: 150, life: 1.8)
        }
    }

    private func puff(at p: CGPoint, count: Int, speed: CGFloat, life: Double = 1.4) {
        guard count > 0 else { return }
        let now = Date()
        bursts.removeAll { now.timeIntervalSince($0.start) > $0.life }
        bursts.append(Burst(origin: p, start: now, count: count, speed: speed, life: life))
    }

    private func skip() {
        run?.cancel()
        Haptics.stop()
        scoreShown = c.score
        settle(finalCentre, animated: true)
    }

    private func settle(_ final: Int?, animated: Bool) {
        let apply = { landed = items.count; centre = final; ring = final != nil; push = 0; squash = 1 }
        if animated {
            withAnimation(.snappy(duration: 0.3)) { apply() }
            Task { try? await Task.sleep(for: .milliseconds(300)); withAnimation { settled = true } }
        } else {
            apply(); settled = true
        }
    }
}

/// The landing taps: light for the easy ones, heavy for gold, a rumble for obsidian.
@MainActor
private enum Haptics {
    static var rumble: Task<Void, Never>?

    static func land(_ weight: Int) {
        switch weight {
        case ...1: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case 2: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case 3: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case 4:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            rumble = Task { try? await Task.sleep(for: .milliseconds(90)); UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
        default:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1)
            rumble = Task {
                let g = UIImpactFeedbackGenerator(style: .heavy)
                for k in 0..<9 {
                    try? await Task.sleep(for: .milliseconds(55))
                    if Task.isCancelled { return }
                    g.impactOccurred(intensity: 0.85 - Double(k) * 0.08)
                }
            }
        }
    }

    static func stop() { rumble?.cancel() }
}
