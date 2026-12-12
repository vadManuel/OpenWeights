import OpenWeightsKit
import SwiftUI

/// Every award, by group, with the closest next tiers first.
struct AwardsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var standing: Standing?
    @State private var open: Award?
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 56

    var body: some View {
        ScrollView {
            if let s = standing {
                VStack(alignment: .leading, spacing: 0) {
                    if DebugFlags.bool("OpenWeightsAwardGallery") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 4) {
                            ForEach(s.awards.filter { $0.art != .secret }) { a in
                                ForEach(Array(a.tiers.prefix(3).enumerated()), id: \.offset) { _, t in AwardArt(a, tier: t, size: 64) }
                            }
                            ForEach(s.awards.prefix(4)) { a in AwardArt(a, earned: false, size: 64) }
                        }
                    }
                    if s.showIntro {
                        HStack(alignment: .top, spacing: 12) {
                            Text("We went through your history\(firstMonth.map { " back to \($0)" } ?? ""). You'd already earned \(s.earned).")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button { model.closeAwardsIntro(); standing?.showIntro = false } label: {
                                Image(systemName: "xmark").font(.body.weight(.bold)).foregroundStyle(Palette.secondary).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Close")
                            .padding(-10)
                        }
                        .card(padding: 16, radius: 22)
                        .padding(.bottom, 20)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(s.earned)").font(.stamped(big, weight: .black)).foregroundStyle(Palette.text)
                        Text("of \(s.total) earned").font(.title3.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    ProgressView(value: Double(s.earned), total: Double(max(1, s.total))).tint(Palette.text).padding(.top, 6)
                        .accessibilityHidden(true)

                    if !s.nextUp.isEmpty {
                        header("Next up")
                        VStack(spacing: 0) {
                            ForEach(s.nextUp) { a in
                                Button { open = a } label: { NextUpRow(award: a) }.buttonStyle(.plain)
                            }
                        }
                    }
                    ForEach(Award.Group.allCases) { g in
                        let list = s.visible.filter { $0.group == g }
                        if !list.isEmpty {
                            header(g.rawValue)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: type.isAccessibilitySize ? 2 : 3),
                                      spacing: 14) {
                                ForEach(list) { a in
                                    Button { open = a } label: { AwardCell(award: a) }.buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
            }
        }
        .defaultScrollAnchor(DebugFlags.bool("OpenWeightsScrollEnd") ? .bottom : .top)
        .screenBackground()
        .navigationTitle("Awards")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $open) { AwardSheet(award: $0) }
        .task { standing = await model.loadStanding() }
    }

    var firstMonth: String? {
        model.history.last.map { $0.startedAt.formatted(.dateTime.month(.abbreviated).year()) }
    }

    func header(_ s: String) -> some View {
        Text(s).font(.title3.bold()).foregroundStyle(Palette.text).padding(.top, 28).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }
}

struct NextUpRow: View {
    let award: Award
    var body: some View {
        HStack(spacing: 12) {
            AwardArt(award, earned: false, size: 48)
            VStack(alignment: .leading, spacing: 6) {
                Text(award.next?.title ?? award.name).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                ProgressView(value: award.fraction).tint(Palette.text)
            }
            Text(progressLine(award)).font(.subheadline.weight(.heavy)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(award.next?.title ?? award.name), \(progressLine(award))")
        .accessibilityAddTraits(.isButton)
    }
}

/// One family in the case: the artwork at its best tier, its name, and where it stands.
struct AwardCell: View {
    let award: Award

    var body: some View {
        VStack(spacing: 6) {
            AwardArt(award, size: 84).frame(height: 100)
            if award.tiers.count > 1 {
                TierPips(count: award.tiers.count, earned: award.earned.count)
            }
            Text(award.group == .secret && !award.isEarned ? "Secret" : award.name)
                .font(.subheadline.weight(.bold)).foregroundStyle(Palette.text).multilineTextAlignment(.center)
            Text(subtitle).font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(award))
        .accessibilityAddTraits(.isButton)
    }

    var subtitle: String {
        if award.group == .secret { return award.isEarned ? "Found \(shortDay(award.earned[0]))" : "Keep training" }
        if award.times > 0 { return award.progressText }
        if award.id == "rank" { return award.top?.title ?? "Not yet" }
        guard let n = award.next else { return "All \(award.tiers.count) earned" }
        return award.isEarned ? "\(award.progressText) · next \(n.mark.replacingOccurrences(of: "×", with: ""))" : progressLine(award)
    }
}

/// Earned tiers as filled dots, the rest as rings: tiers told apart without colour.
struct TierPips: View {
    let count: Int
    let earned: Int
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(i < earned ? Palette.text : .clear).overlay(Circle().stroke(Palette.stroke, lineWidth: i < earned ? 0 : 1.2))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }
}

func shortDay(_ day: String) -> String {
    LocalCalendar(timeZone: .current).date(day)?.formatted(.dateTime.month(.abbreviated).day()) ?? day
}

/// "Weeks in a row, gold. 3 weeks now, next at 26."
func spoken(_ a: Award) -> String {
    if a.group == .secret { return a.isEarned ? "\(a.name), secret award, found" : "Secret award, not found yet" }
    var s = a.name
    if let top = a.top { s += ", \(top.metal.rawValue): \(top.title)" } else { s += ", not earned yet" }
    if a.times > 1 { s += ", \(a.times) times" }
    if let n = a.next, a.times == 0 { s += ". \(progressLine(a).replacingOccurrences(of: "×", with: "")), next: \(n.title)" }
    return s + "."
}

/// One award, opened: big, with every tier and where you are now.
struct AwardSheet: View {
    let award: Award
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    AwardArt(award, size: 180).padding(.top, 8)
                    Text(title).font(.stamped(28, weight: .black)).foregroundStyle(Palette.text).multilineTextAlignment(.center).padding(.top, 18)
                    if let top = award.top, let day = award.lastEarned {
                        Text("\(top.metal.rawValue.capitalized) · earned \(longDay(day))").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, 6)
                    }
                    Text(award.group == .secret && !award.isEarned ? "Found by doing something a little unusual. Keep training." : award.rule)
                        .font(.body).foregroundStyle(Palette.text).multilineTextAlignment(.center).padding(.top, 12)
                    if award.tiers.count > 1 { ladder.padding(.top, 26) }
                    if award.group != .secret {
                        HStack {
                            Text("Right now").font(.subheadline.weight(.semibold))
                            Spacer()
                            Text([award.progressText, award.note].compactMap { $0 }.joined(separator: " · ")).font(.subheadline.weight(.heavy))
                        }
                        .foregroundStyle(Palette.text)
                        .padding(16).background(Palette.raised, in: RoundedRectangle(cornerRadius: 18))
                        .padding(.top, 22)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .screenBackground()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    var title: String {
        if award.group == .secret && !award.isEarned { return "Secret" }
        return award.top?.title ?? award.name
    }

    var ladder: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(Array(award.tiers.enumerated()), id: \.offset) { i, t in
                let got = i < award.earned.count
                VStack(spacing: 6) {
                    Text(t.mark.replacingOccurrences(of: "×", with: ""))
                        .font(.caption.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(got ? Palette.onAccent : Palette.secondary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(got ? Palette.text : .clear))
                        .overlay(Circle().stroke(got ? .clear : Palette.stroke, style: .init(lineWidth: 1.5, dash: [3, 3])))
                    Text(t.metal.rawValue.capitalized).font(.caption2.weight(.semibold)).foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(t.title), \(got ? "earned" : "not yet")")
            }
        }
    }
}

/// After Save: the score's change and any new award, once.
struct CelebrationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let c: Celebration
    @State private var shown = false
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 64

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("\(c.workoutName) saved").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, 40)
                if let score = c.score {
                    Text("Score").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, 24)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(score.scoreText).font(.stamped(big, weight: .black)).foregroundStyle(Palette.text).contentTransition(.numericText())
                        if let ch = c.change {
                            Text("+\(ch.scoreText)").font(.headline.weight(.heavy)).foregroundStyle(Palette.onAccent)
                                .padding(.horizontal, 10).padding(.vertical, 4).background(Palette.accent, in: Capsule())
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Score \(score.scoreText)" + (c.change.map { ", up \($0.scoreText)" } ?? ""))
                    if !c.movers.isEmpty {
                        Text("\(c.movers.joined(separator: " and ")) moved it.").font(.subheadline).foregroundStyle(Palette.secondary).padding(.top, 6)
                    }
                }
                ForEach(Array(c.awards.enumerated()), id: \.offset) { i, item in
                    Rectangle().fill(Palette.hairline).frame(height: 1).padding(.top, 28)
                    AwardArt(item.award, tier: item.tier, size: i == 0 ? 170 : 110)
                        .padding(.top, 26)
                        .scaleEffect(shown ? 1 : 0.6).opacity(shown ? 1 : 0)
                        .animation(.spring(response: 0.5, dampingFraction: 0.6).delay(0.15 + Double(i) * 0.2), value: shown)
                    Text(item.tier.title).font(.stamped(24, weight: .black)).foregroundStyle(Palette.text).multilineTextAlignment(.center).padding(.top, 12)
                    Text(item.award.rule).font(.subheadline).foregroundStyle(Palette.secondary).multilineTextAlignment(.center).padding(.top, 4)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .screenBackground()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
                if !c.awards.isEmpty {
                    Button("See all awards") {
                        dismiss()
                        model.tab = .progress
                        model.progressView = .trends
                        var path = NavigationPath(); path.append(AwardsRoute()); model.progressPath = path
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 4).background(Palette.ground)
        }
        .sensoryFeedback(.success, trigger: shown)
        .onAppear { shown = true }
    }
}
