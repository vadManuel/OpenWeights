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
        model.inbox.compactMap { plan in
            let rows = (plan.workoutPlan?.sessions ?? []).map { Startable(plan: plan, entry: nil, session: $0) }
            return rows.isEmpty ? nil : (plan, rows)
        }
    }
}

/// The active program: name, where you are in it, and the way into every week.
struct ProgramCard: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule

    var body: some View {
        let week = schedule.week(containing: model.today) ?? 1
        let phase = schedule.entries.first { $0.week == week }?.phase ?? ""
        NavigationLink { ProgramDetail(program: program, schedule: schedule) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text((["Program", "Week \(week) of \(schedule.weeks)", phase.isEmpty ? nil : phase].compactMap { $0 })
                        .joined(separator: " · ").uppercased())
                        .font(.caption.weight(.bold)).tracking(0.8).foregroundStyle(Palette.secondary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                }
                Text(program.name).font(.title3.weight(.heavy)).foregroundStyle(Palette.text)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    ForEach(1...max(1, schedule.weeks), id: \.self) { w in
                        Capsule().fill(w < week ? Palette.accent.opacity(0.45) : w == week ? Palette.accent : Palette.well)
                            .frame(height: 6)
                    }
                }
                .accessibilityHidden(true)
                Text(program.split).font(.subheadline).foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(padding: 16, radius: 24)
        .accessibilityHint("Shows every week of the program")
    }
}

/// "Planning around: left knee": injuries and limits shape every plan, so they show here.
struct LimitsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.openLimits() } label: {
            HStack(spacing: 10) {
                Image(systemName: "shield").foregroundStyle(Palette.secondary)
                (Text("Planning around: ").foregroundStyle(Palette.secondary)
                 + Text(model.constraints.isEmpty ? "no limits set" : model.constraints.map(\.description).joined(separator: ", "))
                    .foregroundStyle(Palette.text).fontWeight(.semibold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .font(.subheadline)
            .padding(.horizontal, 4).frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Injuries and limits are in You")
    }
}

/// Monday to Sunday: what's done, what's planned, what's rest. Open days start from here.
struct WeekList: View {
    @Environment(AppModel.self) private var model
    var newSince = Date.distantFuture
    let open: (Startable) -> Void

    struct Row: Identifiable {
        var id: String
        var day: String
        var name: String
        var status: String
        var startable: Startable?
        var done: WorkoutSession?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("This week")
            VStack(spacing: 0) {
                let rows = self.rows
                ForEach(rows) { r in
                    row(r)
                    if r.id != rows.last?.id { Divider().overlay(Palette.hairline).padding(.leading, 60) }
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    @ViewBuilder func row(_ r: Row) -> some View {
        let isToday = r.day == model.today
        let label = HStack(spacing: 12) {
            Text(model.calendar.date(r.day)?.formatted(.dateTime.weekday(.abbreviated)).uppercased() ?? "")
                .font(.footnote.weight(.bold)).foregroundStyle(isToday ? Palette.accentText : Palette.secondary)
                .frame(width: 36, alignment: .leading)
            Text(r.name).font(.body.weight(isToday ? .bold : .medium))
                .foregroundStyle(r.startable == nil && r.done == nil ? Palette.tertiary : Palette.text)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Text(r.status).font(.footnote.weight(.semibold))
                .foregroundStyle(r.done != nil ? Palette.done : (isToday && r.done == nil) || r.status == "Review" ? Palette.accentText : Palette.secondary)
            if r.startable != nil || r.done != nil {
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .contentShape(Rectangle())

        if let s = r.startable {
            Button { open(s) } label: { label }.buttonStyle(.plain)
                .accessibilityHint("Shows the session, with Start")
        } else if let done = r.done {
            NavigationLink { SessionDetail(session: done, gymName: model.gyms.first { $0.id == done.gymId }?.name) } label: { label }
                .buttonStyle(.plain)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    var rows: [Row] {
        let monday = model.calendar.weekStart(model.today)
        let open = model.startables
        return (0..<7).flatMap { i -> [Row] in
            let day = model.calendar.adding(days: i, to: monday)
            var out: [Row] = model.history.filter { $0.localDate == day }.reversed().map {
                Row(id: "done-\($0.id)", day: day, name: $0.name ?? "Workout", status: "Done", done: $0)
            }
            for s in open where (s.entry?.date ?? s.session.date) == day {
                let isNew = (s.plan?.receivedAt).map { $0 > newSince } ?? false
                out.append(Row(id: "plan-\(s.id)", day: day, name: s.session.name + (isNew ? " (new)" : ""),
                               status: isNew ? "Review" : day == model.today ? "Today" : day < model.today ? "Missed" : "\(s.session.estimated_minutes) min",
                               startable: s))
            }
            return out.isEmpty ? [Row(id: "rest-\(day)", day: day, name: "Rest", status: "")] : out
        }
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
