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

/// After Save: the rank on the bar (the score counting up, the next rank's plate filling, a
/// rank crossed slamming on), then the bests, then the awards one at a time (bronze and silver
/// by themselves; platinum and obsidian held to reveal), then the shelf. History awards (from
/// Apple Health, the assistant, a restore) skip straight to the awards.
struct CelebrationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let c: Celebration

    enum Step: Equatable { case rank, bests, award(Int), shelf }

    @State private var step: Step = .shelf
    @State private var scoreShown: Double?
    /// The rank crossed this workout, once its plate has landed.
    @State private var slammed = false
    @State private var flood = 0.0
    @State private var bestsShown = 0
    @State private var landed = false
    @State private var revealed = false
    @State private var holding = false
    @State private var gate: CheckedContinuation<Void, Never>?
    @State private var shakeTrigger = 0
    @State private var shake = Impact.of(0)
    @State private var bursts: [Burst] = []
    @State private var run: Task<Void, Never>?
    @State private var open: Award?
    @State private var remind = false
    @State private var showReminder = false

    // MARK: What's in it

    /// The rank this workout reached for the first time (its plate slams on).
    private var rankUp: Score.Rank? {
        guard c.kind == .workout else { return nil }
        return c.achievements.compactMap { a -> Score.Rank? in
            if case let .award(award, tier) = a.kind, award.id == "rank" { tier.rank } else { nil }
        }.max { $0.threshold < $1.threshold }
    }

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
        .contentShape(Rectangle())
        .onTapGesture { fastForward() }
        .screenBackground()
        .safeAreaInset(edge: .bottom) { bottom }
        .sheet(item: $open) { AwardSheet(award: $0) }
        .task {
            remind = c.kind == .workout && SupportStore.shared.shouldRemind(workoutCount: model.history.count)
            await play()
        }
        .task(id: step == .shelf) {
            guard step == .shelf, remind else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            withAnimation(.smooth(duration: 0.5)) { showReminder = true }
        }
        .onDisappear { run?.cancel(); Haptics.stop(); gate?.resume(); gate = nil }
    }

    // MARK: Stages

    private var header: some View {
        VStack(spacing: 4) {
            Text(c.kind == .history ? "From your history" : "\(c.workoutName) saved")
                .font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary)
            if let shown = scoreShown ?? c.score, c.kind == .workout {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(shown.scoreText).font(.stamped(step == .rank ? 64 : 44, weight: .black)).foregroundStyle(Palette.text)
                        .contentTransition(.numericText(value: shown))
                    if let ch = c.change, step != .rank || (scoreShown ?? 0) >= (c.score ?? 0) {
                        Text("+\(ch.scoreText)").font(.headline.weight(.heavy)).foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 3).background(Palette.accent, in: Capsule())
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

    private var rankStage: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 30)
            RankBarView(held: held, next: nextRank, fill: fill, landed: slammed ? rankUp : nil)
                .padding(.trailing, 20)
            Spacer(minLength: 30)
            VStack(spacing: 8) {
                if slammed, let r = rankUp, (scoreShown ?? 0) < (c.score ?? 0) || flood > 0.3 {
                    Text(r.name).font(.stamped(46, weight: .black)).foregroundStyle(Palette.text)
                    Text("Rank up").font(.headline).foregroundStyle(Palette.text)
                } else {
                    Text(nextLine).font(.title3.weight(.bold)).foregroundStyle(Palette.text)
                    if !c.movers.isEmpty, (scoreShown ?? 0) >= (c.score ?? 0) {
                        Text("\(c.movers.joined(separator: " and ")) moved it").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(minHeight: 90, alignment: .top)
            .transaction { $0.animation = nil } // the rank's name gives way at once, never on top of the next line
            Spacer(minLength: 60)
        }
        .padding(.horizontal, 20)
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

    /// The rare ones wait behind a silhouette until held.
    private func gated(_ a: Achievement) -> Bool { a.weight >= 4 && !voiceOver }

    @ViewBuilder private func awardStage(_ i: Int) -> some View {
        let a = awards[i]
        VStack(spacing: 14) {
            Spacer(minLength: 40)
            if case let .award(award, tier) = a.kind {
                let hidden = gated(a) && !revealed
                Text(hidden ? tier.metal.rawValue.uppercased() : " ").font(.footnote.weight(.heavy)).tracking(1.4).foregroundStyle(Palette.secondary)
                AwardArt(award, tier: tier, size: a.weight >= 4 ? 200 : 160)
                    .brightness(hidden ? -1 : 0).opacity(hidden ? 0.55 : 1)
                    .scaleEffect(landed || hidden ? 1 : (reduceMotion ? 1 : (a.heavy ? 1.8 : 0.6)))
                    .opacity(landed || hidden ? 1 : 0)
                    .onTapGesture { if step == .award(i), landed, !hidden { open = award } }
                if hidden {
                    Text("Something big").font(.title3.weight(.bold)).foregroundStyle(Palette.text).padding(.top, 12)
                    holdButton
                } else {
                    VStack(spacing: 6) {
                        Text(tier.title).font(.stamped(34, weight: .black)).foregroundStyle(Palette.text).multilineTextAlignment(.center)
                            .lineLimit(2).minimumScaleFactor(0.7)
                        Text("\(tier.metal.rawValue.capitalized) · \(award.name)").font(.headline).foregroundStyle(Palette.secondary)
                    }
                    .opacity(landed ? 1 : 0)
                    .padding(.top, 14)
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 20)
            if awards.count > 1 {
                HStack(spacing: 6) {
                    ForEach(awards.indices, id: \.self) { k in
                        Capsule().fill(k <= i ? Palette.text : Palette.well).frame(width: k == i ? 18 : 8, height: 8)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
    }

    private var holdButton: some View {
        ZStack {
            Circle().strokeBorder(Palette.text, lineWidth: 3)
            Circle().trim(from: 0, to: holding ? 1 : 0).stroke(Palette.text, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(14)
            Text("Hold").font(.subheadline.weight(.heavy)).foregroundStyle(Palette.text)
        }
        .frame(width: 96, height: 96)
        .contentShape(Circle())
        .onLongPressGesture(minimumDuration: 0.9) {
            reveal()
        } onPressingChanged: { down in
            withAnimation(down ? .linear(duration: 0.9) : .easeOut(duration: 0.2)) { holding = down }
            if down { Haptics.build() } else { Haptics.stop() }
        }
        .accessibilityElement()
        .accessibilityLabel("Hold to reveal")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { reveal() }
        .padding(.top, 8)
    }

    // MARK: Shelf

    private var shelf: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if hasRank {
                    // Only the bar to show (a quiet day): it stays big.
                    let alone = bests.isEmpty && awards.isEmpty
                    VStack(spacing: alone ? 18 : 8) {
                        RankBarView(held: held, next: nextRank, fill: fill, scale: alone ? 1 : 0.55).padding(.trailing, alone ? 20 : 60)
                        Text(([held.last?.name].compactMap { $0 } + [nextLine]).joined(separator: " · "))
                            .font(alone ? .title3.weight(.bold) : .subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, alone ? 90 : 0)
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
                                            Text(tier.metal.rawValue.capitalized).font(.caption).foregroundStyle(Palette.secondary)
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
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
    }

    // MARK: Buttons

    private var bottom: some View {
        VStack(spacing: 4) {
            if step == .shelf {
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
                if !awards.isEmpty {
                    Button("See all awards") {
                        dismiss()
                        model.tab = .progress
                        model.progressView = .trends
                        var path = NavigationPath(); path.append(AwardsRoute()); model.progressPath = path
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                Button("Skip to shelf") { toShelf() }
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity, minHeight: 52)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 4)
    }

    private var bestText: BestText { BestText(units: model.units) }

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

    private func puff(count: Int, speed: CGFloat, life: Double = 1.4, dy: CGFloat = 0) {
        guard count > 0, !reduceMotion else { return }
        let bounds = UIScreen.main.bounds
        let now = Date()
        bursts.removeAll { now.timeIntervalSince($0.start) > $0.life }
        bursts.append(Burst(origin: CGPoint(x: bounds.midX, y: bounds.midY + dy), start: now, count: count, speed: speed, life: life))
    }

    private func hit(_ weight: Int, sound: ThudSound? = nil) {
        Haptics.land(weight)
        CuePlayer.shared.play(sound ?? (weight >= 4 ? .bigSlam : weight == 3 ? .slam : .clank))
        let h = Impact.of(weight)
        puff(count: h.dust, speed: h.dustSpeed, dy: -40)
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
        case .rank:
            step = .rank
            scoreShown = start
            try? await Task.sleep(for: .milliseconds(350))
            let target = c.score ?? start
            if let r = rankUp, r.threshold > start, r.threshold <= target + 0.5 {
                withAnimation(.easeIn(duration: 0.7)) { scoreShown = r.threshold }
                try? await Task.sleep(for: .milliseconds(750))
                if Task.isCancelled { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(response: 0.3, dampingFraction: 0.55)) { slammed = true }
                hit(4, sound: .rankUp)
                if !reduceMotion { withAnimation(.easeOut(duration: 0.25)) { flood = 1 } }
                try? await Task.sleep(for: .milliseconds(1300))
                withAnimation(.easeOut(duration: 0.6)) { flood = 0 }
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
            landed = false; revealed = false; holding = false
            withAnimation(.smooth(duration: 0.25)) { step = .award(i) }
            try? await Task.sleep(for: .milliseconds(250))
            if gated(a) {
                await withCheckedContinuation { gate = $0 }
                if Task.isCancelled { return }
            }
            withAnimation(a.heavy ? .easeIn(duration: 0.18) : .spring(response: 0.35, dampingFraction: 0.6)) { landed = true }
            try? await Task.sleep(for: .milliseconds(a.heavy ? 180 : 80))
            hit(a.weight)
            try? await Task.sleep(for: .milliseconds(a.weight >= 4 ? 1800 : a.heavy ? 1300 : 1000))
        case .shelf:
            toShelf()
        }
    }

    private func reveal() {
        guard !revealed else { return }
        Haptics.stop()
        withAnimation(.easeOut(duration: 0.15)) { revealed = true }
        gate?.resume(); gate = nil
    }

    /// A tap: finish what's moving and go on to the next step (the hold still needs holding).
    private func fastForward() {
        guard step != .shelf else { return }
        if case let .award(i) = step, gated(awards[i]), !revealed { return }
        Haptics.stop()
        scoreShown = scoreShown.map { _ in c.score ?? start }
        if step == .rank { slammed = true; flood = 0; scoreShown = c.score }
        start(steps(after: step))
    }

    private func toShelf() {
        run?.cancel()
        Haptics.stop()
        gate?.resume(); gate = nil
        scoreShown = c.score; slammed = true; flood = 0; bestsShown = bests.count
        withAnimation(.smooth(duration: 0.3)) { step = .shelf }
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

    /// While the rarest is held: taps that grow into a rumble.
    static func build() {
        rumble?.cancel()
        rumble = Task {
            let g = UIImpactFeedbackGenerator(style: .rigid)
            for k in 0..<14 {
                try? await Task.sleep(for: .milliseconds(max(30, 90 - k * 5)))
                if Task.isCancelled { return }
                g.impactOccurred(intensity: min(1, 0.3 + Double(k) * 0.05))
            }
        }
    }

    static func stop() { rumble?.cancel() }
}
