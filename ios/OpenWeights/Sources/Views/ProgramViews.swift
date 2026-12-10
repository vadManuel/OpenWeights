import OpenWeightsKit
import SwiftUI

/// Active program on Today: this week's sessions, done or not.
struct ProgramSection: View {
    @Environment(AppModel.self) private var model
    let start: (ProgramSchedule.Entry) -> Void

    var body: some View {
        if let program = model.activeProgram?.programPlan, let schedule = model.schedule {
            let week = schedule.week(containing: model.today) ?? 1
            Section {
                ForEach(model.thisWeek) { entry in
                    let done = model.programDone.contains(entry.id)
                    Button { start(entry) } label: {
                        HStack {
                            Image(systemName: done ? "checkmark.circle.fill" : (entry.date == model.today ? "play.circle.fill" : "circle"))
                                .foregroundStyle(done ? Color.green : Color.accentColor)
                            VStack(alignment: .leading) {
                                Text(entry.session.name).font(.headline)
                                Text([entry.date, model.gymFor(session: entry.session)?.name].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(done)
                }
                NavigationLink("Whole program") { ProgramDetail(program: program, schedule: schedule) }
            } header: {
                Text("\(program.name) · week \(week) of \(schedule.weeks) · \(schedule.entries.first { $0.week == week }?.phase ?? "")")
            }
        }
    }
}

/// A program from the assistant, waiting to be accepted.
struct IncomingProgramRow: View {
    @Environment(AppModel.self) private var model
    let record: PlanRecord

    var body: some View {
        if let p = record.programPlan {
            VStack(alignment: .leading, spacing: 8) {
                Text(p.name).font(.headline)
                Text("\(p.weeks.count) weeks · \(p.split) · starts \(p.start_date)").font(.subheadline).foregroundStyle(.secondary)
                Text(p.intent).font(.footnote).foregroundStyle(.secondary)
                if model.activeProgram != nil {
                    Text("Starting it replaces your current program.").font(.footnote).foregroundStyle(.orange)
                }
                HStack {
                    Button("Start program") { model.acceptProgram(record) }.buttonStyle(.borderedProminent)
                    Button("Not now") { model.declineProgram(record) }.buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct ProgramDetail: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule

    var body: some View {
        List {
            Section { Text(program.intent).font(.callout) }
            ForEach(1...max(1, schedule.weeks), id: \.self) { week in
                let entries = schedule.entries.filter { $0.week == week }
                Section("Week \(week) · \(entries.first?.phase ?? "")") {
                    if let note = entries.first?.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(entries) { e in
                        HStack {
                            Text(e.session.name)
                            Spacer()
                            Text(e.date).foregroundStyle(.secondary)
                            if model.programDone.contains(e.id) { Image(systemName: "checkmark").foregroundStyle(.green) }
                        }
                    }
                }
            }
        }
        .navigationTitle(program.name)
    }
}
