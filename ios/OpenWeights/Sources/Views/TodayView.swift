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

    /// + (empty workout) in the toolbar, unless the footer already offers it.
    var showsPlus: Bool {
        switch mode { case .planned, .rest: true; case .empty, .connect: false }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let h = model.pendingHistory { HistoryAwardsCard(c: h).padding(.bottom, 28) }
                    switch mode {
                    case .planned(let next): PlannedToday(item: next) { preview = next }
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
                        Button { startingEmpty = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Empty workout")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .refreshable { await model.syncNow() }
            .sheet(item: $preview) { SessionPreview(item: $0) }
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

/// A glass bar floating over the content, holding the screen's main button.
struct GlassFooter<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content }
            .padding(10)
            .glassEffect(.regular, in: .rect(cornerRadius: 40))
            .padding(.horizontal, 14).padding(.bottom, 6)
    }
}

/// "Today, week 1 of 8": what the screen is about, bold, then where in the program, grey.
struct StateLine: View {
    let lead: String
    var rest: String? = nil
    var color: Color = Palette.text
    var body: some View {
        (Text(lead).foregroundStyle(color) + Text(rest.map { ", \($0)" } ?? "").fontWeight(.medium).foregroundStyle(Palette.secondary))
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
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
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 52

    var body: some View {
        let date = item.entry?.date ?? item.session.date
        let lead = date.map { model.relativeDay($0) } ?? "Up next"
        VStack(alignment: .leading, spacing: 0) {
            StateLine(lead: lead, rest: model.weekPart(item))
            Button(action: open) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.session.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                        .lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.leading)
                    Text(item.session.glance).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the exercises")
            .padding(.top, 14)
            Button(action: open) { Label("See the exercises", systemImage: "chevron.right").labelStyle(TrailingIcon()) }
                .font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                .frame(minHeight: 44)
                .padding(.top, 8)
            TodayWeek().padding(.top, 44)
        }
    }
}

// MARK: Rest and done

/// Nothing to start today: "Rest", or what you did today. Then the next session and the week.
struct RestToday: View {
    @Environment(AppModel.self) private var model
    let next: Startable
    let open: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var restSize: CGFloat = 64
    @ScaledMetric(relativeTo: .largeTitle) private var doneSize: CGFloat = 40

    /// Today's latest workout, if there is one.
    var doneToday: WorkoutSession? { model.history.first { $0.localDate == model.today } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let s = doneToday { done(s) } else {
                StateLine(lead: "Rest day", rest: model.weekPart(next))
                Text("Rest").font(.stamped(restSize)).foregroundStyle(Palette.text).padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
            }
            NextSessionCard(next: next, open: open).padding(.top, 28)
            TodayWeek().padding(.top, 40)
        }
    }

    func done(_ s: WorkoutSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Palette.done)
                    Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(Palette.onDone)
                }
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
                Text("Done today").font(.headline).foregroundStyle(Palette.done)
            }
            .accessibilityAddTraits(.isHeader)
            Text(ExerciseName.plain(s.displayName)).font(.stamped(doneSize)).foregroundStyle(Palette.text)
                .lineLimit(2).minimumScaleFactor(0.6).padding(.top, 12)
            DoneStats(session: s).padding(.top, 18)
            NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                Label("See the workout", systemImage: "chevron.right").labelStyle(TrailingIcon())
            }
            .font(.body.weight(.semibold)).foregroundStyle(Palette.text)
            .frame(minHeight: 44)
            .padding(.top, 10)
        }
    }
}

/// Minutes, sets and effort for a workout done today, in the stamped numbers.
struct DoneStats: View {
    @Environment(AppModel.self) private var model
    let session: WorkoutSession
    @State private var sets = 0
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 30

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let m = minutes { stat("\(m)", m == 1 ? "minute" : "minutes") }
            if sets > 0 { stat("\(sets)", sets == 1 ? "set" : "sets") }
            if let e = session.sessionRpe { stat("\(TrainingMath.number(e))/10", "effort") }
        }
        .task(id: session.id) {
            sets = (try? model.db.writer.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(l.id) FROM set_log l JOIN session_exercise e ON e.id = l.session_exercise_id WHERE e.session_id = ?
                    """, arguments: [session.id])
            } ?? 0) ?? 0
        }
    }

    var minutes: Int? {
        session.endedAt.map { max(1, Int(($0.timeIntervalSince(session.startedAt) - Double(session.pausedS ?? 0)) / 60)) }
    }

    func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.stamped(size)).monospacedDigit().foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The next session on a solid card: when, its name, how long. Opens its preview (with Start).
struct NextSessionCard: View {
    @Environment(AppModel.self) private var model
    let next: Startable
    let open: () -> Void

    var body: some View {
        let day = next.entry?.date ?? next.session.date
        Button(action: open) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(day.map { model.relativeDay($0) } ?? "Up next").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                    Text(next.session.name).font(.title3.bold()).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                    Text(next.session.glance).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .padding(.vertical, 16).padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the exercises, with Start")
    }
}

// MARK: Week

/// "This week, 2 of 6 done ›" over the seven days (the same marks as Plan). Opens Plan.
struct TodayWeek: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let days = model.planDays(from: model.calendar.weekStart(model.today))
        let done = days.reduce(0) { $0 + $1.done.count }
        let total = done + days.reduce(0) { $0 + $1.open.count }
        Button { model.tab = .plan } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("This week").font(.headline).foregroundStyle(Palette.text)
                    Spacer()
                    if done > 0 || total > 0 {
                        Text(total > done ? "\(done) of \(total) done" : "\(done) done")
                            .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                    }
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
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
    @State private var copied = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 44
    static let prompt = "Plan this week's workouts with OpenWeights."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.incomingPrograms.isEmpty {
                StateLine(lead: "Nothing planned")
                Text("Ask your assistant").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 12)
                VStack(alignment: .leading, spacing: 14) {
                    Text(Self.prompt).font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                    Button {
                        UIPasteboard.general.string = Self.prompt
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy prompt", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(SecondaryButtonStyle(height: 48, emphasized: true))
                }
                .card(padding: 18, radius: 22)
                .padding(.top, 24)
            } else {
                StateLine(lead: "New program")
                Text("A program is waiting").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 12)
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
    @State private var copied = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if compact {
                Text("Connect your assistant").font(.title3.bold()).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            } else {
                StateLine(lead: "Not connected")
                Text("Connect your assistant").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 12)
            }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Copy your connector link.")
                    Text("2. In Claude: Settings, Connectors, Add custom connector.")
                    Text("3. Paste the link. It\u{2019}s private to you.")
                }
                .font(.body.weight(.medium)).foregroundStyle(Palette.text)
                if let url = model.connectorURL {
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy connector link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(SecondaryButtonStyle(height: 50, emphasized: true))
                } else {
                    ProgressView()
                }
            }
            .card(padding: 18, radius: 22)
            .padding(.top, compact ? 12 : 24)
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

/// "See the lifts ›": the icon after the words.
struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon.font(.footnote.weight(.bold)) }
    }
}

/// "Assistant" over its note: ink, with a glyph, never a colour (blue is a plate).
struct AssistantNote: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "text.bubble").font(.body.weight(.semibold)).foregroundStyle(Palette.text).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Assistant").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                Text(text).font(.callout.weight(.medium)).foregroundStyle(Palette.text).lineLimit(type.isAccessibilitySize ? 10 : 3)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One lift on Today: name and dose on the left, what you'll load on the right.
struct SessionLiftRow: View {
    struct Row { var name: String; var dose: String; var picture: LoadPicture?; var incline = false }
    let row: Row
    let kg: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                Text(row.dose).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            Group {
                if let p = row.picture { EquipmentThumb(picture: p, kg: kg) }
                else if row.incline { InclineView(scale: 0.6) }
            }
            .frame(width: 96, alignment: .trailing)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 56)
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

struct PlanCard: View {
    @Environment(AppModel.self) private var model
    let plan: PlanRecord
    let rows: [Startable]
    let open: (Startable) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { r in
                Button { open(r) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.session.name).font(.headline).foregroundStyle(Palette.text)
                            Text(model.when(r.session)).font(.subheadline).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if r != rows.last { Divider().overlay(Palette.hairline).padding(.leading, 16) }
            }
            if let rationale = plan.workoutPlan?.rationale, !rationale.isEmpty {
                Text(rationale).font(.footnote).foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 14).padding(.top, 2)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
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

    var body: some View {
        let session = item.session
        let chosen = gym ?? model.gymFor(session: session)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(session.name).font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text)
                            .accessibilityAddTraits(.isHeader)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { whenText; GymMenu(selected: chosen) { gym = $0 } }
                            VStack(alignment: .leading, spacing: 10) { whenText; GymMenu(selected: chosen) { gym = $0 } }
                        }
                    }
                    if let note = assistantNote { AssistantNote(text: note) }
                    if session.hasRound("warmup") || session.warmup != nil { warmup }
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { k, row in
                            if k > 0 { Divider().overlay(Palette.hairline) }
                            SessionLiftRow(row: row, kg: model.units.load == .kg)
                        }
                    }
                    if session.hasRound("cooldown") {
                        Text("Cool-down after (optional): " + session.lines(phase: "cooldown").map(\.name).joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            }
            .screenBackground()
            .safeAreaInset(edge: .bottom) {
                Button { dismiss(); model.start(item, gym: chosen) } label: { StartLabel(name: session.name) }
                    .buttonStyle(PrimaryButtonStyle(height: 60))
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
        .task(id: chosen?.id ?? "") {
            draft = try? model.workouts.draft(plan: item.plan, session: session, gym: chosen)
        }
    }

    var whenText: some View {
        Text("\((item.entry?.date ?? item.session.date).map { model.relativeDay($0) } ?? "Up next") · about \(item.session.estimated_minutes) min")
            .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
    }

    var assistantNote: String? {
        let text = item.session.intent ?? item.plan?.workoutPlan?.rationale
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// "Warm-up, 2 moves (optional) ›", opening to the moves.
    var warmup: some View {
        let lines = item.session.lines(phase: "warmup")
        return VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { showWarmup.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(lines.isEmpty ? "Warm-up (optional)" : "Warm-up, \(lines.count) \(lines.count == 1 ? "move" : "moves") (optional)")
                    Image(systemName: showWarmup ? "chevron.down" : "chevron.right").font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showWarmup ? "Shown" : "Hidden")
            if showWarmup {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.name).foregroundStyle(Palette.text)
                        Spacer(minLength: 12)
                        Text(line.dose).foregroundStyle(Palette.secondary).monospacedDigit()
                    }
                    .font(.subheadline)
                }
                if let w = item.session.warmup { Text(w).font(.subheadline).foregroundStyle(Palette.text) }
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
            else if let load, load > 0 { dose += ", \(TrainingMath.number(load)) \(unit)" + (it.implement.map { if case .dumbbells = $0 { " each" } else { "" } } ?? "") }
            return SessionLiftRow.Row(name: it.name, dose: dose, picture: picture)
        }
        let cardio = draft.cardio.filter { $0.phase == nil }.map { c in
            SessionLiftRow.Row(name: CardioSection.label(c.modality), dose: c.plan ?? "", picture: nil, incline: c.onTreadmill && (c.incline ?? 0) > 0)
        }
        return lifts + cardio
    }
}

