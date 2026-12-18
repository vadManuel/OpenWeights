import OpenWeightsKit
import SwiftUI

/// A session the user can start: from a plan in the inbox, or from the active program.
struct Startable: Identifiable, Equatable {
    var plan: PlanRecord?
    var entry: ProgramSchedule.Entry?
    var session: SessionPlan
    var id: String { (entry?.id ?? plan?.id ?? "") + "/" + session.ref }
}

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @State private var preview: Startable?
    @State private var startingEmpty = false
    @State private var stretching = false
    /// The gym picked in the toolbar for the session up next (else the plan's or the day's gym).
    @State private var gym: Gym?

    /// What Today is about: a session to start, a day off (trained or not), or nothing planned.
    enum Mode { case planned(Startable), rest(Startable), empty, connect }

    var mode: Mode {
        if let next = model.upNext {
            if let day = next.entry?.date ?? next.session.date, day > model.today { return .rest(next) }
            return .planned(next)
        }
        // Not connected yet: connecting comes first, a prompt is no use before.
        if model.account?.lastSyncAt == nil && model.incomingPrograms.isEmpty { return .connect }
        return .empty
    }

    /// + in the toolbar: an empty workout, or a stretch. Not before the assistant is connected.
    var showsPlus: Bool {
        switch mode { case .planned, .rest, .empty: true; case .connect: false }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let h = model.pendingHistory { HistoryAwardsCard(c: h).padding(.bottom, 28) }
                    switch mode {
                    case .planned(let next): PlannedToday(item: next, open: { preview = next }, openOther: { preview = $0 })
                    case .rest(let next): RestToday(next: next) { preview = next }
                    case .empty: NothingPlanned()
                    case .connect: ConnectSteps()
                    }
                    // A plan can arrive before the assistant is connected (an import, a demo).
                    if case .planned = mode, model.account?.lastSyncAt == nil { ConnectSteps(compact: true).padding(.top, 36) }
                    if case .rest = mode, model.account?.lastSyncAt == nil { ConnectSteps(compact: true).padding(.top, 36) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title) // the state line under it says when
            .toolbar {
                if case .planned(let next) = mode {
                    ToolbarItem(placement: .topBarLeading) {
                        GymMenu(selected: gym ?? model.gymFor(session: next.session), glass: false) { gym = $0 }
                    }
                }
                if showsPlus {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { startingEmpty = true } label: { Label("Empty workout", systemImage: "dumbbell") }
                            Button { stretching = true } label: { Label("Stretch", systemImage: "figure.flexibility") }
                        } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .refreshable { await model.syncNow() }
            .sheet(item: $preview) { StartablePreview(item: $0) }
            .sheet(isPresented: $stretching) { StretchSheet() }
            .task { if DebugFlags.bool("OpenWeightsStretch") { stretching = true } } // simulator screenshots
            .task { if DebugFlags.bool("OpenWeightsPreview"), preview == nil { preview = model.upNext } }
            .confirmationDialog("Where are you training?", isPresented: $startingEmpty, titleVisibility: .visible) {
                ForEach(model.gyms) { g in Button(g.id == model.todaysGym?.id ? "\(g.name) (today)" : g.name) { model.startEmpty(gym: g) } }
            }
            .onChange(of: model.upNext?.id) { gym = nil }
        }
    }

    /// The one main action, in the glass bar above the tabs (as on rest and guided steps).
    /// Hidden while a workout is open: the bar under the tabs resumes it.
    @ViewBuilder var footer: some View {
        if model.activeWorkout == nil {
            switch mode {
            case .planned(let next):
                GlassFooter {
                    Button { model.start(next, gym: gym ?? model.gymFor(session: next.session)) } label: { StartLabel(name: next.session.name) }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                }
            case .empty, .connect:
                GlassFooter {
                    Button { startingEmpty = true } label: { Text("Empty workout") }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                }
            case .rest: EmptyView()
            }
        }
    }
}



extension AppModel {
    /// "week 1 of 8" for a program session; nil for a one-off plan.
    func weekPart(_ s: Startable) -> String? {
        guard let e = s.entry, let schedule else { return nil }
        return "week \(e.week) of \(schedule.weeks)"
    }
}

// MARK: Planned

/// A session to start: the state line, its name big, how long, and the way into its exercises.
/// Start lives in the footer.
struct PlannedToday: View {
    @Environment(AppModel.self) private var model
    let item: Startable
    let open: () -> Void
    var openOther: (Startable) -> Void = { _ in }

    var body: some View {
        let date = item.entry?.date ?? item.session.date
        VStack(alignment: .leading, spacing: 0) {
            StateLine(lead: date.map { model.relativeDay($0) } ?? "Up next", rest: model.weekPart(item))
            Button(action: open) {
                VStack(alignment: .leading, spacing: 10) {
                    HeroTitle(item.session.isStretch ? Stretching.shortName(item.session.name) : item.session.name)
                    Text(item.session.glance).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the exercises")
            .padding(.top, 14)
            Button(action: open) { LinkLabel(item.session.isStretch ? "See the stretches" : "See the exercises") }.buttonStyle(.plain).padding(.top, 8)
            TodayWeek().padding(.top, 44)
            // A stretch planned for later today; or, with the stretch up next, today's workout.
            let also = model.stretchesToday(except: item)
            if !also.isEmpty {
                CardGroup(heading: "Also today") {
                    ForEach(also) { s in
                        Button { openOther(s) } label: { CardRow(title: s.session.name, subtitle: s.session.glance) }.buttonStyle(.plain)
                    }
                }
                .padding(.top, 32)
            }
            let done = model.history.filter { $0.localDate == model.today }
            if item.session.isStretch, !done.isEmpty {
                CardGroup(heading: "Done today") {
                    ForEach(done) { s in
                        NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                            CardRow(title: ExerciseName.plain(s.displayName), subtitle: s.minutes.map { "\($0) min" }) { DoneMark(size: 28) } trailing: { EmptyView() }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 32)
            }
        }
    }
}

// MARK: Rest and done

/// Nothing to start today: "Rest", or what you did today. Then the next session and the week.
struct RestToday: View {
    @Environment(AppModel.self) private var model
    let next: Startable
    let open: () -> Void

    /// Today's latest workout, if there is one.
    var doneToday: WorkoutSession? { model.history.first { $0.localDate == model.today } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let s = doneToday { done(s) } else {
                StateLine(lead: "Rest day", rest: model.weekPart(next))
                HeroTitle("Rest", size: 64).padding(.top, 10)
            }
            NextSessionCard(next: next, open: open).padding(.top, 28)
            TodayWeek().padding(.top, 40)
        }
    }

    func done(_ s: WorkoutSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DoneMark(size: 26)
                StateLine(lead: "Done today")
            }
            HeroTitle(ExerciseName.plain(s.displayName), size: 40).padding(.top, 12)
            WorkoutStats(session: s).padding(.top, 18)
            NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                LinkLabel("See the workout")
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
        }
    }
}

/// A logged workout's numbers, loaded from the database.
struct WorkoutStats: View {
    @Environment(AppModel.self) private var model
    let session: WorkoutSession
    @State private var sets = 0
    @State private var meters = 0.0
    @State private var calories: Calories.Estimate?
    @State private var stretches: Int?

    var body: some View {
        WorkoutStatsRow(minutes: session.minutes, sets: sets, meters: meters, effort: session.sessionRpe,
                        kcal: calories?.shown, kcalMeasured: calories?.isMeasured ?? false, stretches: stretches)
            // Again when Health brings the Watch's number in.
            .task(id: "\(session.id) \(session.measuredKcal ?? 0) \(session.sessionRpe ?? 0)") {
                let id = session.id
                stretches = try? model.db.writer.read { db in
                    try Stretching.sessionIds(db, among: [id]).isEmpty ? nil
                        : Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT exercise_id) FROM session_exercise WHERE session_id = ?", arguments: [id])
                } ?? nil
                (sets, meters, calories) = (try? model.db.writer.read { db in
                    let n = try Int.fetchOne(db, sql: """
                        SELECT COUNT(l.id) FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id WHERE e.session_id = ?
                        """, arguments: [id]) ?? 0
                    let m = try Double.fetchOne(db, sql: "SELECT SUM(distance_m) FROM cardio_log WHERE session_id = ?", arguments: [id]) ?? 0
                    return (n, m, try Calories.estimate(sessionId: id, db))
                }) ?? (0, 0, nil)
            }
    }
}

/// The next session as a card row: when, its name, how long. Opens its preview (with Start).
struct NextSessionCard: View {
    @Environment(AppModel.self) private var model
    let next: Startable
    let open: () -> Void

    var body: some View {
        let day = next.entry?.date ?? next.session.date
        CardGroup {
            Button(action: open) {
                CardRow(overline: day.map { model.relativeDay($0) } ?? "Up next", title: next.session.name, subtitle: next.session.glance, bold: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the exercises, with Start")
        }
    }
}

// MARK: Week

/// "This week, 2 of 6 done ›" over the seven days (the same marks as Plan). Opens Plan.
struct TodayWeek: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let days = model.planDays(from: model.calendar.weekStart(model.today))
        Button { model.tab = .plan } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    GroupHeading("This week", trailing: WeekList.count(days), inset: false)
                    Chevron()
                }
                DayDots(days: days)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Plan")
    }
}

// MARK: Nothing planned

/// Nothing planned: ask the assistant, with the words ready to copy. A program waiting for
/// an answer comes first.
struct NothingPlanned: View {
    @Environment(AppModel.self) private var model
    static let prompt = "Plan this week's workouts with OpenWeights."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.incomingPrograms.isEmpty {
                StateLine(lead: "Nothing planned")
                HeroTitle("Ask your assistant", size: 44).padding(.top, 12)
                VStack(alignment: .leading, spacing: 14) {
                    Text(Self.prompt).font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                    CopyButton("Copy prompt", text: Self.prompt)
                }
                .card()
                .padding(.top, 24)
            } else {
                StateLine(lead: "New program")
                HeroTitle("A program is waiting", size: 44).padding(.top, 12)
                Button { model.tab = .plan } label: { Text("Review the program") }
                    .buttonStyle(SecondaryButtonStyle(height: 52, emphasized: true))
                    .padding(.top, 24)
            }
            TodayWeek().padding(.top, 40)
        }
    }
}

/// Not connected yet: the setup steps and the connector link are the content.
struct ConnectSteps: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Metrics.headingSpacing : 0) {
            if compact {
                GroupHeading("Connect your assistant")
            } else {
                StateLine(lead: "Not connected")
                HeroTitle("Connect your assistant", size: 44).padding(.top, 12)
            }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Copy your connector link.")
                    Text("2. In Claude: Settings, Connectors, Add custom connector.")
                    Text("3. Paste the link. It\u{2019}s private to you.")
                }
                .font(.body.weight(.medium)).foregroundStyle(Palette.text)
                if let url = model.connectorURL {
                    CopyButton("Copy connector link", text: url.absoluteString, height: 50)
                } else {
                    ProgressView()
                }
            }
            .card()
            .padding(.top, compact ? 0 : 24)
        }
    }
}

/// "Start Lower B", or "Start workout" when the name doesn't fit on the button (#19).
struct StartLabel: View {
    let name: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text("Start \(name)").lineLimit(1)
            Text("Start workout").lineLimit(1)
        }
        .accessibilityLabel("Start \(name)")
    }
}



/// One exercise of a session: name and dose, and what you'll load, drawn.
struct SessionLiftRow: View {
    struct Row { var name: String; var dose: String; var picture: LoadPicture?; var incline = false }
    let row: Row
    let kg: Bool

    var body: some View {
        CardRow(title: row.name, subtitle: row.dose, chevron: false) {
            Group {
                if let p = row.picture { EquipmentThumb(picture: p, kg: kg) }
                else if row.incline { InclineView(scale: 0.6) }
            }
            .frame(width: 96, alignment: .trailing)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Home garage ▾": pick where you're training.
struct GymMenu: View {
    @Environment(AppModel.self) private var model
    let selected: Gym?
    /// In a toolbar the bar is already glass.
    var glass = true
    let pick: (Gym) -> Void

    var body: some View {
        Menu {
            ForEach(model.gyms) { g in
                Button { pick(g) } label: {
                    if g.id == selected?.id { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                }
            }
            Divider()
            Button { model.manageGyms() } label: { Label("Manage gyms", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 8) {
                Text(selected?.name ?? "Choose gym").foregroundStyle(Palette.text)
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, glass ? 14 : 6).frame(minHeight: 44)
            .glassEffect(glass ? .regular.interactive() : .identity, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("Gym: \(selected?.name ?? "none")")
        .accessibilityHint("Change gym or manage gyms")
    }
}


// MARK: Plans from the assistant

/// A plan from the assistant: its sessions as rows, its note under the card.
struct PlanCard: View {
    @Environment(AppModel.self) private var model
    var heading: String? = nil
    let plan: PlanRecord
    let rows: [Startable]
    let open: (Startable) -> Void

    var body: some View {
        let rationale = plan.workoutPlan?.rationale
        CardGroup(heading: heading, footer: rationale?.isEmpty == false ? rationale : nil) {
            ForEach(rows) { r in
                Button { open(r) } label: { CardRow(title: r.session.name, subtitle: model.when(r.session)) }
                    .buttonStyle(.plain)
            }
        }
    }
}

/// The whole session before starting it: the assistant's note, each lift with its load and
/// equipment, the optional rounds folded away, and the gym to train at.
struct SessionPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Startable
    @State private var gym: Gym?
    @State private var draft: WorkoutDraft?
    @State private var showWarmup = false
    @State private var moving = false

    var body: some View {
        let session = item.session
        let chosen = gym ?? model.gymFor(session: session)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                    VStack(alignment: .leading, spacing: 12) {
                        StateLine(lead: (item.entry?.date ?? item.session.date).map { model.relativeDay($0) } ?? "Up next",
                                  rest: "about \(item.session.estimated_minutes) min")
                        HeroTitle(session.name, size: 40)
                        GymMenu(selected: chosen) { gym = $0 }
                    }
                    if let note = assistantNote { AssistantNote(text: note, expandable: true) }
                    if session.hasRound("warmup") || session.warmup != nil { warmup }
                    CardGroup(heading: "Exercises", trailing: "\(rows.count)") {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            SessionLiftRow(row: row, kg: model.units.load == .kg)
                        }
                    }
                    if session.hasRound("cooldown") {
                        CardGroup(heading: "Cool-down, optional") {
                            ForEach(Array(session.lines(phase: "cooldown").enumerated()), id: \.offset) { _, line in
                                CardRow(title: line.name, value: line.dose, chevron: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .screenBackground()
            .safeAreaInset(edge: .bottom) {
                GlassFooter {
                    Button { dismiss(); model.start(item, gym: chosen) } label: { StartLabel(name: session.name) }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                if item.entry != nil || item.plan != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { moving = true } label: { Label("Move to another day", systemImage: "calendar") }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $moving) {
                MoveDaySheet(item: item) { day in
                    moving = false
                    dismiss()
                    model.move(item, to: day)
                }
            }
            .task { if DebugFlags.bool("OpenWeightsMove") { moving = true } } // simulator screenshots
        }
        .presentationDetents([.large])
        .task(id: chosen?.id ?? "") {
            draft = try? model.workouts.draft(plan: item.plan, session: session, gym: chosen)
        }
    }

    var assistantNote: String? {
        let text = item.session.intent ?? item.plan?.workoutPlan?.rationale
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// Warm-up, optional: folded to one row, opening to the moves.
    var warmup: some View {
        let lines = item.session.lines(phase: "warmup")
        return CardGroup(heading: "Warm-up, optional") {
            Button { withAnimation(.snappy) { showWarmup.toggle() } } label: {
                CardRow(title: lines.isEmpty ? "Warm-up" : "\(lines.count) \(lines.count == 1 ? "move" : "moves")", chevron: false) {
                    Image(systemName: showWarmup ? "chevron.up" : "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(showWarmup ? "Shown" : "Hidden")
            if showWarmup {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    CardRow(title: line.name, value: line.dose, chevron: false)
                }
                if let w = item.session.warmup { CardRow(title: w, chevron: false) }
            }
        }
    }

    /// The lifts with their load and equipment once the draft is ready; the plan's lines until then.
    var rows: [SessionLiftRow.Row] {
        let unit = model.units.load == .kg ? "kg" : "lb"
        guard let draft, !draft.items.isEmpty || !draft.cardio.isEmpty else {
            return item.session.lines.map { SessionLiftRow.Row(name: $0.name, dose: $0.dose, picture: nil) }
        }
        let lifts = draft.items.filter { $0.phase == nil }.map { it -> SessionLiftRow.Row in
            let working = it.sets.first { $0.kind == nil || $0.kind == "working" || $0.kind == "top" } ?? it.sets.first
            let load = working?.suggestedLoad
            let picture = LoadPicture(implement: it.implement, load: load, unit: unit)
            var dose = "\(it.sets.count) × " + (working?.targetReps?.label ?? working?.targetTimeS.map { "\($0)s" } ?? "1")
            if let words = picture.words, picture.isStack { dose += ", \(words.lowercased())" }
            else if let load, load > 0 { dose += ", \(TrainingMath.number(it.shown(load))) \(it.shownUnit(unit))" + (it.implement.map { if case .dumbbells = $0 { " each" } else { "" } } ?? "") }
            return SessionLiftRow.Row(name: it.name, dose: dose, picture: picture)
        }
        let cardio = draft.cardio.filter { $0.phase == nil }.map { c in
            SessionLiftRow.Row(name: CardioSection.label(c.modality), dose: c.plan ?? "", picture: nil, incline: c.onTreadmill && (c.incline ?? 0) > 0)
        }
        return lifts + cardio
    }
}


/// Another day for a planned workout: today and the next 13, each with what's on it.
struct MoveDaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Startable
    let pick: (String) -> Void

    var body: some View {
        let now = model.day(of: item)
        let choices = model.moveChoices(for: item)
        let cal = model.calendar
        let thisMonday = cal.weekStart(model.today)
        // Calendar weeks, Monday to Sunday, like Plan.
        let mondays = choices.map { cal.weekStart($0.day) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let weeks: [(String, [(day: String, planned: [String], trained: Bool)])] = mondays.map { monday in
            let heading = monday == thisMonday ? "This week" : monday == cal.adding(days: 7, to: thisMonday) ? "Next week"
                : "Week of " + (cal.date(monday)?.formatted(.dateTime.month(.abbreviated).day()) ?? monday)
            return (heading, choices.filter { cal.weekStart($0.day) == monday })
        }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                    // On no day yet, or on a day that's gone: say where it is now.
                    if now.map({ $0 < model.today }) ?? true {
                        CardGroup(heading: "Now") {
                            CardRow(title: now.map { model.relativeDay($0) } ?? "Not on a day", chevron: false) {
                                SelectedCheck()
                            }
                        }
                    }
                    ForEach(weeks, id: \.0) { week in
                        CardGroup(heading: week.0) {
                            ForEach(week.1, id: \.day) { c in
                                let here = c.day == now
                                Button { pick(c.day) } label: {
                                    CardRow(title: model.relativeDay(c.day), value: here ? nil : words(c), chevron: false) {
                                        if here { SelectedCheck() }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(here)
                                .accessibilityAddTraits(here ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Move \(item.session.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    /// "Upper B", "Trained", or "Rest".
    func words(_ c: (day: String, planned: [String], trained: Bool)) -> String {
        if !c.planned.isEmpty { return c.planned.joined(separator: ", ") }
        return c.trained ? "Trained" : "Rest"
    }
}
