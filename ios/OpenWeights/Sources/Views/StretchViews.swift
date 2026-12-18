import OpenWeightsKit
import SwiftUI

/// Today's + › Stretch (canvas page "Stretching"): the assistant's planned stretch sessions
/// first, then the ready routines. A row opens its stretches, with Start stretching.
struct StretchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                    let planned = model.plannedStretches
                    if !planned.isEmpty {
                        CardGroup(heading: "From your plan") {
                            ForEach(planned) { s in
                                NavigationLink { StretchPreview(session: s.session) { dismiss(); model.start(s, gym: model.gymFor(session: s.session)) } } label: {
                                    CardRow(title: Stretching.shortName(s.session.name), subtitle: Self.line(s.session))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    CardGroup(heading: "Ready to go") {
                        ForEach(Stretching.routines) { r in
                            NavigationLink { StretchPreview(session: r) { dismiss(); model.startStretch(r) } } label: {
                                CardRow(title: Stretching.shortName(r.name), subtitle: Self.line(r))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Stretch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    /// "8 min, 7 stretches"
    static func line(_ s: SessionPlan) -> String {
        let n = Stretching.stretchCount(s)
        return "\(s.estimated_minutes) min, \(n) \(n == 1 ? "stretch" : "stretches")"
    }
}

/// A stretch session before it starts: each stretch and how long, one-side ones "each side".
struct StretchPreview: View {
    let session: SessionPlan
    let start: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                VStack(alignment: .leading, spacing: 8) {
                    HeroTitle(Stretching.shortName(session.name), size: 32)
                    Text(session.glance).font(.headline).foregroundStyle(Palette.secondary)
                }
                CardGroup {
                    ForEach(Array(Self.rows(session).enumerated()), id: \.offset) { k, row in
                        CardRow(title: row.name, subtitle: row.dose, chevron: false) {
                            Text("\(k + 1)").font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(Palette.secondary)
                                .frame(minWidth: 20, alignment: .trailing)
                        } trailing: { EmptyView() }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            GlassFooter {
                Button(action: start) { Text("Start stretching") }.buttonStyle(PrimaryButtonStyle(height: 60))
            }
        }
    }

    static func rows(_ session: SessionPlan) -> [(name: String, dose: String)] {
        session.blocks.flatMap { $0.exercises ?? [] }.map { p in
            (ExerciseName.plain(p.name), dose(p))
        }
    }

    /// "40 s each side", "1 min"
    static func dose(_ p: Prescription) -> String {
        let t = p.sets.first?.time_s ?? 30
        let time = t % 60 == 0 ? "\(t / 60) min" : t > 60 ? "\(t / 60) min \(t % 60) s" : "\(t) s"
        let sides = p.per_side ?? Catalog.shared.exercise(p.exercise_id)?.unilateral ?? false
        let count = p.sets.reduce(0) { $0 + $1.count }
        return (count > 1 ? "\(count) × " : "") + time + (sides ? " each side" : "")
    }
}

/// A planned session's preview: a stretch session's stretches, else the workout's exercises.
struct StartablePreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Startable

    var body: some View {
        if item.session.isStretch {
            NavigationStack {
                StretchPreview(session: item.session) { dismiss(); model.start(item, gym: model.gymFor(session: item.session)) }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            }
            .presentationDetents([.large])
        } else {
            SessionPreview(item: item)
        }
    }
}
