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
    @State private var noteOpen = false
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28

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
                VStack(alignment: .leading, spacing: 0) {
                    Text(program.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                        .lineLimit(3).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    if !program.intent.isEmpty { note.padding(.top, 18) }
                    stats(done: done).padding(.top, 20)
                    ForEach(mondays, id: \.self) { monday in
                        let open = monday == thisMonday || monday == nextMonday || opened.contains(monday)
                        Group {
                            if open { week(monday, current: monday == thisMonday).padding(.top, 28).padding(.bottom, 6) }
                            else { collapsed(monday) }
                        }
                        .id(monday)
                    }
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 30)
            }
            .onAppear {
                if mondays.first != thisMonday, mondays.contains(thisMonday) { proxy.scrollTo(thisMonday, anchor: .top) }
            }
        }
        .screenBackground()
        .navigationTitle("Program")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { SessionPreview(item: $0) }
    }

    /// The assistant's note: three lines, More for the rest.
    var note: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "text.bubble").font(.body.weight(.semibold)).foregroundStyle(Palette.text).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Assistant").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                Text(program.intent).font(.callout.weight(.medium)).foregroundStyle(Palette.text)
                    .lineLimit(noteOpen ? nil : 3)
                if !noteOpen && program.intent.count > 110 {
                    Button("More") { withAnimation(.snappy) { noteOpen = true } }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).underline()
                        .frame(minHeight: 44)
                        .padding(.vertical, -8)
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 18, radius: 22)
    }

    /// Sessions done, week, last day: one size, side by side.
    func stats(done: Int) -> some View {
        let started = model.today >= (schedule.entries.first?.date ?? model.today)
        let week = started ? (schedule.week(containing: model.today) ?? schedule.weeks) : 0
        let end = schedule.lastDate.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).day())
        return HStack(alignment: .top, spacing: 8) {
            stat("\(done) of \(schedule.entries.count)", "sessions done")
            stat(started ? "\(week) of \(schedule.weeks)" : "\(schedule.weeks)", "weeks")
            if let end { stat(end, "last day") }
        }
    }

    func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    func week(_ monday: String, current: Bool) -> some View {
        let days = model.planDays(from: monday)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(WeekDetail.range(model, monday)).font(.title2.bold()).foregroundStyle(Palette.text)
                Spacer()
                if current { TapeTag("This week") } else { Text(WeekList.count(days)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            PlanDayRows(days: days) { preview = $0 }
        }
    }

    /// "Dec 28 to Jan 3      6 planned ›": opens in place.
    func collapsed(_ monday: String) -> some View {
        let days = model.planDays(from: monday)
        let done = days.reduce(0) { $0 + $1.done.count }
        let planned = days.reduce(0) { $0 + $1.open.count }
        let past = model.calendar.adding(days: 6, to: monday) < model.today
        let line = past ? "\(done) done" + (planned > 0 ? ", \(planned) missed" : "") : planned > 0 ? "\(planned) planned" : "\(done) done"
        return Button { withAnimation(.snappy) { _ = opened.insert(monday) } } label: {
            HStack(spacing: 12) {
                Text(WeekDetail.range(model, monday)).font(.headline).foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                Text(line).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .frame(minHeight: 58)
            .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the week")
    }
}
