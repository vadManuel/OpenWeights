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

/// Every week of the program, Monday to Sunday: what you logged (including days before
/// the program began that week), what's planned, missed and rest.
struct ProgramDetail: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    @State private var preview: Startable?
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 26

    /// The Mondays of the calendar weeks the program's sessions fall in.
    var mondays: [String] {
        guard let first = schedule.entries.first?.date, let last = schedule.lastDate else { return [] }
        var out: [String] = [], m = model.calendar.weekStart(first)
        while m <= last { out.append(m); m = model.calendar.adding(days: 7, to: m) }
        return out
    }

    var body: some View {
        let done = schedule.entries.filter { model.programDone.contains($0.id) }.count
        let end = schedule.lastDate.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).day())
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(program.name).font(.stamped(titleSize)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                    Text(program.intent).font(.callout).foregroundStyle(Palette.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { doneLine(done); endLine(end) }
                        VStack(alignment: .leading, spacing: 4) { doneLine(done); endLine(end) }
                    }
                    ForEach(mondays, id: \.self) { monday in
                        week(monday).id(monday).padding(.top, 18)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 30)
            }
            .onAppear {
                let now = model.calendar.weekStart(model.today)
                if now != mondays.first { proxy.scrollTo(now, anchor: .top) }
            }
        }
        .screenBackground()
        .navigationTitle("Program")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { SessionPreview(item: $0) }
    }

    @ViewBuilder func week(_ monday: String) -> some View {
        let days = model.planDays(from: monday)
        let sunday = model.calendar.adding(days: 6, to: monday)
        // Program weeks count from the start day (yours may run Friday to Thursday), so a
        // calendar week can hold the start of one: say where each begins, with its phase and note.
        let starts = Dictionary(grouping: schedule.entries, by: \.week).compactMap { $0.value.min { $0.date < $1.date } }
            .filter { $0.date >= monday && $0.date <= sunday }.sorted { $0.date < $1.date }
        let current = monday == model.calendar.weekStart(model.today)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if current { TapeTag("This week") }
                Text(range(monday, sunday)).font(.headline).foregroundStyle(Palette.text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(starts) { e in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Week \(e.week) starts \(model.calendar.date(e.date)?.formatted(.dateTime.weekday(.wide)) ?? e.date)" + (e.phase.isEmpty ? "" : ": \(e.phase.lowercased())"))
                        .font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                    if let note = e.note { Text(note).font(.footnote).foregroundStyle(Palette.secondary) }
                    if e.week == 1, e.date > monday {
                        Text("Days before it are what you logged.").font(.footnote).foregroundStyle(Palette.secondary)
                    }
                }
            }
            DayDots(days: days)
            PlanDayRows(days: days) { preview = $0 }
        }
    }

    func doneLine(_ done: Int) -> some View {
        Text("\(done) of \(schedule.entries.count) sessions done").font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
    }

    @ViewBuilder func endLine(_ end: String?) -> some View {
        if let end { Text("Ends \(end)").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary) }
    }

    func range(_ a: String, _ b: String) -> String {
        guard let da = model.calendar.date(a), let db = model.calendar.date(b) else { return "" }
        let sameMonth = Calendar.current.component(.month, from: da) == Calendar.current.component(.month, from: db)
        return da.formatted(.dateTime.month(.abbreviated).day()) + "–" + (sameMonth ? db.formatted(.dateTime.day()) : db.formatted(.dateTime.month(.abbreviated).day()))
    }
}
