import OpenWeightsKit
import SwiftUI

/// A program from the assistant, waiting to be accepted.
struct IncomingProgramCard: View {
    @Environment(AppModel.self) private var model
    let record: PlanRecord

    var body: some View {
        if let p = record.programPlan {
            VStack(alignment: .leading, spacing: 12) {
                Text("NEW PROGRAM FROM YOUR ASSISTANT").font(.caption.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                    Text("\(p.weeks.count) weeks · \(p.split) · starts \(model.relativeDay(p.start_date))")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                Text(p.intent).font(.subheadline).foregroundStyle(Palette.secondary)
                if model.activeProgram != nil {
                    Label("Starting it replaces your current program.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Palette.warning)
                }
                HStack(spacing: 10) {
                    Button("Not now") { model.declineProgram(record) }.buttonStyle(SecondaryButtonStyle(height: 52))
                    Button("Start program") { model.acceptProgram(record) }.buttonStyle(PrimaryButtonStyle(height: 52))
                }
            }
            .card(padding: 20, radius: 24)
        }
    }
}

struct ProgramDetail: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    @State private var preview: Startable?

    var body: some View {
        let current = schedule.week(containing: model.today) ?? 1
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(program.intent).font(.callout).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
                ForEach(1...max(1, schedule.weeks), id: \.self) { week in
                    let entries = schedule.entries.filter { $0.week == week }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Eyebrow("Week \(week)\(entries.first.map { $0.phase.isEmpty ? "" : " · \($0.phase)" } ?? "")")
                            if week == current { Badge(text: "This week", prominent: true) }
                        }
                        .padding(.horizontal, 4)
                        if let note = entries.first?.note {
                            Text(note).font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
                        }
                        VStack(spacing: 0) {
                            ForEach(entries) { e in
                                let done = model.programDone.contains(e.id)
                                Button { preview = Startable(plan: nil, entry: e, session: e.session) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                            .font(.title3).foregroundStyle(done ? Palette.voltText : Palette.tertiary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(e.session.name).font(.headline).foregroundStyle(Palette.text)
                                            Text(model.relativeDay(e.date)).font(.subheadline).foregroundStyle(Palette.secondary)
                                        }
                                        Spacer()
                                        if !done { Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary) }
                                    }
                                    .padding(.horizontal, 16).frame(minHeight: 60)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(done)
                                if e != entries.last { Divider().overlay(Palette.hairline).padding(.leading, 52) }
                            }
                        }
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle(program.name)
        .sheet(item: $preview) { SessionPreview(item: $0) }
    }
}
