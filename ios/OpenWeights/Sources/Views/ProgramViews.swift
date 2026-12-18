import OpenWeightsKit
import SwiftUI

/// A program from the assistant, waiting to be accepted.
struct IncomingProgramCard: View {
    @Environment(AppModel.self) private var model
    let record: PlanRecord

    var body: some View {
        if let p = record.programPlan {
            VStack(alignment: .leading, spacing: 12) {
                TapeTag("New program from your assistant")
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                    Text("\(p.weeks.count) weeks. \(p.split). Starts \(model.relativeDay(p.start_date).lowercased() == "today" ? "today" : model.relativeDay(p.start_date)).")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                Text(p.intent).font(.subheadline).foregroundStyle(Palette.secondary)
                if model.activeProgram != nil {
                    Label("Starting it replaces your current program.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Palette.text)
                }
                HStack(spacing: 10) {
                    Button("Not now") { model.declineProgram(record) }.buttonStyle(SecondaryButtonStyle(height: 52))
                    Button("Start program") { model.acceptProgram(record) }.buttonStyle(PrimaryButtonStyle(height: 52))
                }
            }
            .card(padding: 20, radius: 28)
        }
    }
}

/// Every week of the program, Monday to Sunday (calendar weeks, as on Plan): the
/// assistant's note, how far along, then this week and next open, the others one row each
/// that open in place.
struct ProgramDetail: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    @State private var preview: Startable?
    @State private var opened: Set<String> = []

    /// The Mondays of the calendar weeks the program's sessions fall in.
    var mondays: [String] {
        guard let first = schedule.entries.first?.date, let last = schedule.lastDate else { return [] }
        var out: [String] = [], m = model.calendar.weekStart(first)
        while m <= last { out.append(m); m = model.calendar.adding(days: 7, to: m) }
        return out
    }

    var body: some View {
        let done = schedule.entries.filter { model.programDone.contains($0.id) }.count
        let thisMonday = model.calendar.weekStart(model.today)
        let nextMonday = model.calendar.adding(days: 7, to: thisMonday)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                    VStack(alignment: .leading, spacing: 18) {
                        HeroTitle(program.name, size: 32)
                        if !program.intent.isEmpty { AssistantNote(text: program.intent, expandable: true) }
                        stats(done: done)
                    }
                    ForEach(sections(thisMonday: thisMonday, nextMonday: nextMonday), id: \.first) { run in
                        if run.count == 1, isOpen(run[0], thisMonday, nextMonday) {
                            week(run[0], current: run[0] == thisMonday).id(run[0])
                        } else {
                            CardGroup {
                                ForEach(run, id: \.self) { collapsed($0).id($0) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 30)
            }
            .onAppear {
                if mondays.first != thisMonday, mondays.contains(thisMonday) { proxy.scrollTo(thisMonday, anchor: .top) }
            }
        }
        .screenBackground()
        .navigationTitle("Program")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { StartablePreview(item: $0) }
    }

    /// Sessions done, week, last day.
    func stats(done: Int) -> some View {
        let started = model.today >= (schedule.entries.first?.date ?? model.today)
        let week = started ? (schedule.week(containing: model.today) ?? schedule.weeks) : 0
        let end = schedule.lastDate.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).day())
        return StatsRow {
            Stat(value: "\(done) of \(schedule.entries.count)", label: "sessions done")
            Stat(value: started ? "\(week) of \(schedule.weeks)" : "\(schedule.weeks)", label: "weeks")
            if let end { Stat(value: end, label: "last day") }
        }
    }

    func week(_ monday: String, current: Bool) -> some View {
        let days = model.planDays(from: monday)
        return PlanDayRows(heading: current ? "This week, " + WeekDetail.range(model, monday) : WeekDetail.range(model, monday),
                           trailing: WeekList.count(days), days: days) { preview = $0 }
    }

    /// "Dec 28 to Jan 3      6 planned ›": opens in place.
    func collapsed(_ monday: String) -> some View {
        let days = model.planDays(from: monday)
        let done = days.reduce(0) { $0 + $1.done.count }
        let planned = days.reduce(0) { $0 + $1.open.count }
        let past = model.calendar.adding(days: 6, to: monday) < model.today
        let line = past ? "\(done) done" + (planned > 0 ? ", \(planned) missed" : "") : planned > 0 ? "\(planned) planned" : "\(done) done"
        return Button { withAnimation(.snappy) { _ = opened.insert(monday) } } label: {
            CardRow(title: WeekDetail.range(model, monday), value: line, chevron: false) {
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the week")
    }

    func isOpen(_ monday: String, _ thisMonday: String, _ nextMonday: String) -> Bool {
        monday == thisMonday || monday == nextMonday || opened.contains(monday)
    }

    /// Weeks in order: each open week on its own, folded weeks in a row together on one card.
    func sections(thisMonday: String, nextMonday: String) -> [[String]] {
        var out: [[String]] = []
        for m in mondays {
            if isOpen(m, thisMonday, nextMonday) { out.append([m]) }
            else if let last = out.last, !isOpen(last[0], thisMonday, nextMonday) { out[out.count - 1].append(m) }
            else { out.append([m]) }
        }
        return out
    }
}
