import OpenWeightsKit
import SwiftUI

/// The Plan tab: what the assistant sent (to review), the program, what it plans
/// around, and this week day by day. Every day that isn't done opens its preview, so
/// Friday's session can be started on Thursday.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @State private var preview: Startable?
    /// When Plan was last opened before this visit: plans received after it are marked New.
    @State private var seenBefore = Date.distantFuture
    /// -OpenWeightsShowProgram YES opens the program's weeks (screenshots, debug builds).
    @State private var showProgram = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isEmpty {
                        PlanEmptyCard()
                    } else {
                        ForEach(model.incomingPrograms) { IncomingProgramCard(record: $0) }
                        if !newPlans.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionTitle("From your assistant")
                                ForEach(newPlans, id: \.0.id) { plan, rows in
                                    PlanCard(plan: plan, rows: rows) { preview = $0 }
                                }
                            }
                        }
                        if let record = model.activeProgram, let p = record.programPlan, let schedule = model.schedule {
                            ProgramCard(program: p, schedule: schedule)
                        }
                        LimitsRow()
                        WeekList(newSince: seenBefore) { preview = $0 }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Plan")
            .refreshable { await model.syncNow() }
            .sheet(item: $preview) { SessionPreview(item: $0) }
            .navigationDestination(isPresented: $showProgram) {
                if let p = model.activeProgram?.programPlan, let s = model.schedule { ProgramDetail(program: p, schedule: s) }
            }
            .task {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "OpenWeightsShowProgram") { try? await Task.sleep(for: .seconds(1)); showProgram = true }
                #endif
            }
            .onAppear {
                seenBefore = UserDefaults.standard.object(forKey: "plan.seenAt") as? Date ?? .distantPast
                model.planSeen()
            }
            .onChange(of: model.inbox.count) { if model.tab == .plan { model.planSeen() } }
        }
    }

    var isEmpty: Bool { model.activeProgram == nil && model.incomingPrograms.isEmpty && model.inbox.isEmpty }

    /// Sessions from one-off plans, grouped by plan, that aren't dated in a later week.
    var newPlans: [(PlanRecord, [Startable])] {
        let monday = model.calendar.weekStart(model.today), sunday = model.calendar.adding(days: 6, to: monday)
        let open = model.openPlanSessions.filter { s in s.session.date.map { $0 < monday || $0 > sunday } ?? true }
        return model.inbox.compactMap { plan in
            let rows = open.filter { $0.plan?.id == plan.id }
            return rows.isEmpty ? nil : (plan, rows)
        }
    }
}

/// The active program: name, where you are in it (a segment per week), and the way into
/// every week.
struct ProgramCard: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24

    var body: some View {
        let start = schedule.entries.first?.date ?? model.today
        let started = model.today >= start
        let week = started ? (schedule.week(containing: model.today) ?? 1) : 0
        let phase = schedule.entries.first { $0.week == max(1, week) }?.phase ?? ""
        NavigationLink { ProgramDetail(program: program, schedule: schedule) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TapeTag("Program", .ink)
                    Text((started ? ["Week \(week) of \(schedule.weeks)", phase.isEmpty ? nil : phase.lowercased()]
                          : ["\(schedule.weeks) weeks, starts \(model.relativeDay(start) == "Tomorrow" ? "tomorrow" : model.relativeDay(start))"])
                        .compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                }
                HStack {
                    Text(program.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                        .multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.7)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.body.weight(.bold)).foregroundStyle(Palette.secondary)
                }
                HStack(spacing: 4) {
                    ForEach(1...max(1, schedule.weeks), id: \.self) { w in
                        Capsule().fill(w < week ? Palette.text : w == week ? Palette.accent : .clear)
                            .overlay { if w > week { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) } }
                            .frame(height: 6)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityHidden(true)
                Text(subtitle).font(.subheadline).foregroundStyle(Palette.secondary).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every week of the program")
    }

    var subtitle: String {
        let end = schedule.lastDate.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).day())
        return [program.split, end.map { "Ends \($0)." }].compactMap { $0 }.joined(separator: ". ").replacingOccurrences(of: ".. ", with: ". ")
    }
}

/// Injuries and limits shape every plan: one row with how many, which opens the list.
struct LimitsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.openLimits() } label: {
            HStack(spacing: 10) {
                Image(systemName: "shield").foregroundStyle(Palette.text)
                Text("Injuries and limits").foregroundStyle(Palette.text).fontWeight(.semibold)
                Spacer(minLength: 8)
                Text(model.constraints.isEmpty ? "None" : "\(model.constraints.count)")
                    .monospacedDigit().foregroundStyle(Palette.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .font(.body)
            .frame(minHeight: 50)
            .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Injuries and limits, \(model.constraints.isEmpty ? "none" : "\(model.constraints.count)")")
        .accessibilityHint("Opens the list")
    }
}

/// Monday to Sunday: what's done (with what you did), what's planned, what's rest. Open
/// days start from here.
struct WeekList: View {
    @Environment(AppModel.self) private var model
    var newSince = Date.distantFuture
    let open: (Startable) -> Void

    var body: some View {
        let days = model.planDays(from: model.calendar.weekStart(model.today), newSince: newSince)
        let done = days.reduce(0) { $0 + $1.done.count }
        let toGo = days.filter { $0.day >= model.today }.reduce(0) { $0 + $1.open.count }
        let missed = days.filter { $0.day < model.today }.reduce(0) { $0 + $1.open.count }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week").font(.title3.bold()).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Spacer()
                Text([done > 0 ? "\(done) done" : nil, missed > 0 ? "\(missed) missed" : nil, toGo > 0 ? "\(toGo) to go" : nil].compactMap { $0 }.joined(separator: ", "))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
            }
            DayDots(days: days)
            PlanDayRows(days: days, open: open)
        }
    }
}

/// A week's seven days as dots: done (green tick), today (solid disc), planned (ink ring),
/// missed (dashed), rest (a dot).
struct DayDots: View {
    @Environment(AppModel.self) private var model
    let days: [AppModel.PlanDay]
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 28

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days) { d in
                let today = d.day == model.today
                VStack(spacing: 5) {
                    ZStack {
                        switch d.mark(today: model.today) {
                        case .done:
                            Circle().fill(Palette.done)
                            Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(Palette.onDone)
                        case .planned:
                            // Today is a solid disc: with no accent hue, shape tells it from planned days.
                            if today { Circle().fill(Palette.accent) } else { Circle().strokeBorder(Palette.text, lineWidth: 2) }
                        case .missed: Circle().strokeBorder(Palette.secondary, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                        case .rest:
                            if today { Circle().strokeBorder(Palette.accent, lineWidth: 3) }
                            Circle().fill(Palette.tertiary).frame(width: 5, height: 5)
                        }
                    }
                    .frame(width: size, height: size)
                    Text(model.calendar.date(d.day)?.formatted(.dateTime.weekday(.narrow)) ?? "")
                        .font(.caption.weight(today ? .heavy : .semibold))
                        .foregroundStyle(today ? Palette.accentText : Palette.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        // One stop for the week; the rows below say the rest.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The week")
        .accessibilityValue(days.map { d in
            "\(model.calendar.date(d.day)?.formatted(.dateTime.weekday(.abbreviated)) ?? d.day)\(d.day == model.today ? ", today" : "") \(d.mark(today: model.today).spoken)"
        }.joined(separator: "; "))
    }
}

/// One row per thing on each day: what you logged (green, with what you did), what's
/// planned, or Rest.
struct PlanDayRows: View {
    @Environment(AppModel.self) private var model
    let days: [AppModel.PlanDay]
    let open: (Startable) -> Void
    @State private var stats: [String: String] = [:]
    @ScaledMetric(relativeTo: .footnote) private var dayWidth: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            ForEach(days) { d in
                let today = d.day == model.today
                ForEach(d.done) { s in
                    NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                        row(day: d.day, today: today, name: ExerciseName.plain(s.name ?? "Workout"), sub: stats[s.id],
                            status: Text("Done").foregroundStyle(Palette.done), chevron: true)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(d.open) { item in
                    let missed = d.day < model.today
                    Button { open(item.startable) } label: {
                        row(day: d.day, today: today, name: item.startable.session.name, sub: nil,
                            status: Text(item.isNew ? "Review" : today ? "Today" : missed ? "Missed" : "\(item.startable.session.estimated_minutes) min")
                                .foregroundStyle(item.isNew || today ? Palette.accentText : Palette.secondary), chevron: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the session, with Start")
                }
                if d.done.isEmpty && d.open.isEmpty {
                    row(day: d.day, today: today, name: "Rest", sub: nil, status: Text(""), chevron: false, dim: true)
                        .accessibilityElement(children: .combine)
                }
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
        }
        .task(id: days.flatMap { $0.done.map(\.id) }) { stats = model.sessionStatLines(days.flatMap(\.done)) }
    }

    func row(day: String, today: Bool, name: String, sub: String?, status: Text, chevron: Bool, dim: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(model.calendar.date(day)?.formatted(.dateTime.weekday(.abbreviated)) ?? "")
                .font(.footnote.weight(today ? .heavy : .bold))
                .foregroundStyle(today ? Palette.accentText : Palette.secondary)
                .frame(width: dayWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(today ? .bold : .semibold))
                    .foregroundStyle(dim ? Palette.secondary : Palette.text).multilineTextAlignment(.leading)
                if let sub { Text(sub).font(.footnote).foregroundStyle(Palette.secondary) }
            }
            Spacer(minLength: 8)
            status.font(.subheadline.weight(.bold))
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                .opacity(chevron ? 1 : 0)
        }
        .padding(.vertical, 8).frame(minHeight: 54)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

/// No program and nothing new: the Plan tab is where you connect your assistant.
struct PlanEmptyCard: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "list.bullet.clipboard").font(.title).foregroundStyle(Palette.accentText)
            VStack(alignment: .leading, spacing: 8) {
                Text("No plan yet").font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                Text("Ask your assistant for a program or a single workout. It shows up here to review, then on Today.")
                    .font(.body).foregroundStyle(Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Copy your connector link.")
                Text("2. In Claude: Settings › Connectors › Add custom connector.")
                Text("3. Ask: \u{201C}Plan my next 4 weeks.\u{201D}")
            }
            .font(.subheadline).foregroundStyle(Palette.text)
            if let url = model.connectorURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copied = true
                } label: { Label(copied ? "Copied" : "Copy connector link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20, radius: 28)
        Button { model.tab = .today } label: {
            Text("Or start an empty workout on Today ›").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 4)
    }
}
