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
                VStack(alignment: .leading, spacing: 24) {
                    if isEmpty {
                        PlanEmptyCard()
                    } else {
                        ForEach(model.incomingPrograms) { IncomingProgramCard(record: $0) }
                        if !newPlans.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                GroupHeading("From your assistant")
                                ForEach(newPlans, id: \.0.id) { plan, rows in
                                    PlanCard(plan: plan, rows: rows) { preview = $0 }
                                }
                            }
                        }
                        if let record = model.activeProgram, let p = record.programPlan, let schedule = model.schedule {
                            ProgramCard(program: p, schedule: schedule)
                        }
                        WeekList(newSince: seenBefore) { preview = $0 }
                        LimitsRow()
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

/// The active program on a solid card: where you are, its name, a segment per week, what it
/// is and when it ends. Opens every week.
struct ProgramCard: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24

    var body: some View {
        let start = schedule.entries.first?.date ?? model.today
        let started = model.today >= start
        let week = started ? (schedule.week(containing: model.today) ?? 1) : 0
        let phase = ProgramPhase.words(schedule.entries.first { $0.week == max(1, week) }?.phase ?? "")
        NavigationLink { ProgramDetail(program: program, schedule: schedule) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text((started ? ["Week \(week) of \(schedule.weeks)", phase]
                      : ["\(schedule.weeks) weeks, starts \(model.relativeDay(start) == "Tomorrow" ? "tomorrow" : model.relativeDay(start))"])
                    .compactMap { $0 }.joined(separator: ", "))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                HStack(spacing: 10) {
                    Text(program.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                        .multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.7)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.body.weight(.bold)).foregroundStyle(Palette.secondary)
                }
                HStack(spacing: 4) {
                    ForEach(1...max(1, schedule.weeks), id: \.self) { w in
                        Capsule().fill(w <= week ? Palette.text : .clear)
                            .overlay { if w > week { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) } }
                            .frame(height: 7)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityHidden(true)
                Text(subtitle).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary).multilineTextAlignment(.leading)
            }
            .card(padding: 18, radius: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows every week of the program")
    }

    var subtitle: String {
        let end = schedule.lastDate.flatMap { model.calendar.date($0) }?.formatted(.dateTime.month(.abbreviated).day())
        let split = program.split.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " + ", with: ", ")
        return [split.isEmpty ? nil : split.hasSuffix(".") ? split : split + ".", end.map { "Ends \($0)." }].compactMap { $0 }.joined(separator: " ")
    }
}

/// The assistant's phase names in plain words: "accumulation" is "building".
enum ProgramPhase {
    static func words(_ phase: String) -> String? {
        let p = phase.lowercased().trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return nil }
        if p.contains("accumul") || p.contains("base") || p.contains("hypertroph") { return "building" }
        if p.contains("intensif") { return "harder" }
        if p.contains("deload") { return "easy week" }
        if p.contains("realiz") || p.contains("peak") || p.contains("test") { return "test week" }
        return p
    }
}

/// Injuries and limits shape every plan: how many, and the first two by name. Opens the list.
struct LimitsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let names = model.constraints.map { Self.title($0.description) }
        Button { model.openLimits() } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(names.isEmpty ? "Nothing to plan around" : "Planned around \(names.count) \(names.count == 1 ? "limit" : "limits")")
                        .font(.headline).foregroundStyle(Palette.text)
                    if !names.isEmpty {
                        Text(Self.list(names)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .card(padding: 18, radius: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens injuries and limits")
    }

    /// The first sentence, no full stop: "Tennis elbow from climbing".
    static func title(_ text: String) -> String {
        let first = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        return first.trimmingCharacters(in: .whitespaces)
    }

    /// "Tennis elbow from climbing, old left clavicle injury and 6 more"
    static func list(_ names: [String]) -> String {
        let shown = names.prefix(2).enumerated().map { $0.offset == 0 ? $0.element : $0.element.prefix(1).lowercased() + $0.element.dropFirst() }
        let rest = names.count - shown.count
        if rest > 0 { return shown.joined(separator: ", ") + " and \(rest) more" }
        return shown.count == 2 ? shown.joined(separator: " and ") : shown.joined()
    }
}

/// Monday to Sunday: what's done (with what you did), what's planned, what's rest. Open
/// days start from here.
struct WeekList: View {
    @Environment(AppModel.self) private var model
    var newSince = Date.distantFuture
    let open: (Startable) -> Void

    var body: some View {
        let monday = model.calendar.weekStart(model.today)
        let days = model.planDays(from: monday, newSince: newSince)
        VStack(alignment: .leading, spacing: 8) {
            GroupHeading("This week", trailing: Self.count(days))
            PlanDayRows(days: days, open: open)
            NextWeekRow(monday: model.calendar.adding(days: 7, to: monday)).padding(.top, 8)
        }
    }

    /// "2 of 6 done", "5 done", or nothing.
    static func count(_ days: [AppModel.PlanDay]) -> String {
        let done = days.reduce(0) { $0 + $1.done.count }
        let total = done + days.reduce(0) { $0 + $1.open.count }
        if total == 0 { return "" }
        return total > done ? "\(done) of \(total) done" : "\(done) done"
    }
}

/// "Next week   Dec 21 to 27, 6 sessions ›", opening that week.
struct NextWeekRow: View {
    @Environment(AppModel.self) private var model
    let monday: String

    var body: some View {
        let days = model.planDays(from: monday)
        let n = days.reduce(0) { $0 + $1.open.count }
        if n > 0 {
            NavigationLink { WeekDetail(monday: monday) } label: {
                HStack(spacing: 12) {
                    Text("Next week").font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                    Spacer(minLength: 8)
                    Text("\(WeekDetail.range(model, monday)), \(n) \(n == 1 ? "session" : "sessions")")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                }
                .padding(.horizontal, 16).frame(minHeight: 52)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// One calendar week, day by day.
struct WeekDetail: View {
    @Environment(AppModel.self) private var model
    let monday: String
    @State private var preview: Startable?

    var body: some View {
        let days = model.planDays(from: monday)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                GroupHeading(WeekList.count(days))
                PlanDayRows(days: days) { preview = $0 }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(Self.range(model, monday))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { SessionPreview(item: $0) }
    }

    /// "Dec 21 to 27", "Dec 28 to Jan 3"
    static func range(_ model: AppModel, _ monday: String) -> String {
        let sunday = model.calendar.adding(days: 6, to: monday)
        guard let a = model.calendar.date(monday), let b = model.calendar.date(sunday) else { return "" }
        let same = Calendar.current.component(.month, from: a) == Calendar.current.component(.month, from: b)
        return a.formatted(.dateTime.month(.abbreviated).day()) + " to " + (same ? b.formatted(.dateTime.day()) : b.formatted(.dateTime.month(.abbreviated).day()))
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


/// One row per thing on each day, the date under the weekday, on one solid card (as You's
/// groups): what you logged (green tick, with what you did), what's planned (ring), missed
/// (dashed ring), or a short Rest row. Today's open session carries its own Start.
struct PlanDayRows: View {
    @Environment(AppModel.self) private var model
    let days: [AppModel.PlanDay]
    let open: (Startable) -> Void
    @State private var stats: [String: String] = [:]
    @ScaledMetric(relativeTo: .footnote) private var dayWidth: CGFloat = 44

    enum Item: Identifiable {
        case done(String, WorkoutSession), open(String, AppModel.PlanDay.Open), rest(String)
        var id: String {
            switch self {
            case .done(_, let s): "d" + s.id
            case .open(let d, let o): "o" + d + o.id
            case .rest(let d): "r" + d
            }
        }
    }

    var items: [Item] {
        days.flatMap { d -> [Item] in
            let x = d.done.map { Item.done(d.day, $0) } + d.open.map { Item.open(d.day, $0) }
            return x.isEmpty ? [.rest(d.day)] : x
        }
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { k, item in
                if k > 0 { Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 16) }
                switch item {
                case .done(let day, let s):
                    NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                        row(day: day, name: ExerciseName.plain(s.name ?? "Workout"), sub: stats[s.id]) { DoneMark() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue("Done")
                case .open(let day, let o):
                    openRow(day: day, item: o)
                case .rest(let day):
                    HStack(spacing: 12) {
                        dateColumn(day, dim: true)
                        Text("Rest").font(.body.weight(.semibold)).foregroundStyle(Palette.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16).frame(minHeight: 52)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task(id: days.flatMap { $0.done.map(\.id) }) {
            stats = model.sessionStatLines(days.flatMap(\.done)).mapValues { $0.replacingOccurrences(of: " · ", with: ", ") }
        }
    }

    @ViewBuilder func openRow(day: String, item: AppModel.PlanDay.Open) -> some View {
        let s = item.startable
        let missed = day < model.today
        if day == model.today, model.activeWorkout == nil {
            // Today: the row opens the session, Start starts it.
            HStack(spacing: 12) {
                Button { open(s) } label: {
                    HStack(spacing: 12) {
                        dateColumn(day)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.session.name).font(.body.weight(.bold)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                            Text(s.session.glance).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                        }
                        Spacer(minLength: 4)
                    }
                    .frame(minHeight: 66)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the session")
                Button("Start") { model.start(s, gym: model.gymFor(session: s.session)) }
                    .font(.headline).foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .background(Palette.accent, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start \(s.session.name)")
            }
            .padding(.leading, 16).padding(.trailing, 12)
        } else {
            Button { open(s) } label: {
                row(day: day, name: s.session.name, sub: missed ? "Missed" : "\(s.session.estimated_minutes) min", isNew: item.isNew) {
                    if missed {
                        Circle().strokeBorder(Palette.secondary, style: StrokeStyle(lineWidth: 2, dash: [3, 3])).frame(width: 28, height: 28)
                    } else {
                        Circle().strokeBorder(Palette.text, lineWidth: 2).frame(width: 28, height: 28)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(missed ? "Missed" : "Planned")
            .accessibilityHint("Shows the session, with Start")
        }
    }

    func dateColumn(_ day: String, dim: Bool = false) -> some View {
        let date = model.calendar.date(day)
        let today = day == model.today
        return VStack(alignment: .leading, spacing: 0) {
            Text(date?.formatted(.dateTime.weekday(.abbreviated)) ?? "").font(.caption.weight(.bold))
                .foregroundStyle(today ? Palette.text : Palette.secondary)
            Text(date?.formatted(.dateTime.day()) ?? "").font(.title3.weight(.bold)).monospacedDigit()
                .foregroundStyle(dim ? Palette.secondary : Palette.text)
        }
        .frame(width: dayWidth, alignment: .leading)
    }

    func row<Mark: View>(day: String, name: String, sub: String?, isNew: Bool = false, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 12) {
            dateColumn(day)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                    if isNew { TapeTag("New") }
                }
                if let sub { Text(sub).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary) }
            }
            Spacer(minLength: 8)
            mark()
            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 66)
        .contentShape(Rectangle())
    }
}

/// The green tick disc for done (shape and color, no word).
struct DoneMark: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            Circle().fill(Palette.done)
            Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(Palette.onDone)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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

/// A group's heading, as You's: small, grey, over its card. A count can sit on the right.
struct GroupHeading: View {
    let text: String
    var trailing: String = ""
    init(_ text: String, trailing: String = "") { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline).foregroundStyle(Palette.secondary).accessibilityAddTraits(.isHeader)
            Spacer()
            if !trailing.isEmpty { Text(trailing).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary) }
        }
        .padding(.horizontal, 18)
    }
}
