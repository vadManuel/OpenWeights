import GRDB
import OpenWeightsKit
import SwiftUI

/// Every award, by group, with the closest next tiers first.
struct AwardsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var standing: Standing?
    /// "Dec 2012": the first workout, for the history line.
    @State private var firstMonth: String?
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
        .task {
            standing = await model.loadStanding()
            // Simulator screenshots: -OpenWeightsAwardSheet <award id>.
            if let id = DebugFlags.string("OpenWeightsAwardSheet") { open = standing?.awards.first { $0.id == id } }
            let first = try? await model.db.writer.read { try String.fetchOne($0, sql: "SELECT MIN(local_date) FROM session") }
            firstMonth = first.flatMap { $0 }.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).year())
        }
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
    @Environment(AppModel.self) private var model
    /// The names of the workouts that earned each tier (nil: deleted since).
    @State private var workouts: [String: String] = [:]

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
                    if award.isEarned { whereEarned.padding(.top, 26) }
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
        .task {
            let ids = award.earnedIn.compactMap { $0 }
            let found = (try? await model.db.writer.read { db in try WorkoutSession.filter(keys: ids).fetchAll(db) }) ?? []
            workouts = Dictionary(uniqueKeysWithValues: found.map { ($0.id, ExerciseName.plain($0.displayName)) })
        }
    }

    /// Each tier, the day and the workout that earned it; tap to open the workout.
    var whereEarned: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where you earned it").font(.title3.bold()).foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            ForEach(Array(award.earned.enumerated()), id: \.offset) { i, day in
                let tier = award.tiers[i]
                let id = i < award.earnedIn.count ? award.earnedIn[i] : nil
                let name = id.flatMap { workouts[$0] }
                let line = HStack(spacing: 12) {
                    Text(tier.metal.rawValue.capitalized).font(.subheadline.weight(.bold)).foregroundStyle(Palette.text).frame(width: 74, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tier.title).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                        Text(longDay(day) + (name.map { ", \($0)" } ?? (id == nil ? "" : ", workout deleted")))
                            .font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 4)
                    if name != nil { Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary) }
                }
                .padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
                .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                if let id, name != nil {
                    Button { dismiss(); model.openWorkout(id) } label: { line }
                        .buttonStyle(.plain).accessibilityHint("Opens the workout")
                } else {
                    line.accessibilityElement(children: .combine)
                }
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
        }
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
