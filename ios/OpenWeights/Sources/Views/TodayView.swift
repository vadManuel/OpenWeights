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

    var restDay: Bool {
        guard let next = model.upNext, let day = next.entry?.date ?? next.session.date else { return false }
        return day > model.today
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let next = model.upNext {
                        // Planned for a later day: today is for recovering, and here's what's next.
                        if let day = next.entry?.date ?? next.session.date, day > model.today {
                            RestDayCard(next: next) { preview = next }
                        } else {
                            UpNextCard(item: next) { preview = next }
                        }
                    } else {
                        // Not connected yet: connecting comes first, the prompt is no use before.
                        if model.account?.lastSyncAt == nil { ConnectCard() }
                        EmptyPlanCard()
                    }
                    // Below the session, so Start stays above the fold.
                    if model.upNext != nil, model.account?.lastSyncAt == nil { ConnectCard() }
                    // The rest of the week, programs and new plans live on the Plan tab.
                    WeekStrip()
                    Button { startingEmpty = true } label: {
                        Label(restDay ? "Train anyway: empty workout" : "Empty workout", systemImage: "plus")
                    }
                    .buttonStyle(SecondaryButtonStyle(emphasized: true))
                }
                .padding(.horizontal, 20).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title) // the tag under it says when
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.syncing { ProgressView() } else {
                        Button { Task { await model.syncNow() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                            .accessibilityLabel("Sync now")
                    }
                }
            }
            .refreshable { await model.syncNow() }
            .sheet(item: $preview) { SessionPreview(item: $0) }
            .confirmationDialog("Where are you training?", isPresented: $startingEmpty, titleVisibility: .visible) {
                ForEach(model.gyms) { g in Button(g.id == model.todaysGym?.id ? "\(g.name) (today)" : g.name) { model.startEmpty(gym: g) } }
            }
        }
    }
}

// MARK: Up next

/// The next session laid flat on the page: when, what, the assistant's note, each lift with
/// the equipment it takes, and one solid button to start.
struct UpNextCard: View {
    @Environment(AppModel.self) private var model
    let item: Startable
    let open: () -> Void
    @State private var gym: Gym?
    @State private var draft: WorkoutDraft?
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34

    var body: some View {
        let session = item.session
        let chosen = gym ?? model.gymFor(session: session)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        when
                        Spacer(minLength: 8)
                        GymMenu(selected: chosen) { gym = $0 }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        when
                        GymMenu(selected: chosen) { gym = $0 }
                    }
                }
                Text(session.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if let note = assistantNote { AssistantNote(text: note) }
            }
            Button(action: open) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.prefix(6).enumerated()), id: \.offset) { _, row in
                        SessionLiftRow(row: row, kg: model.units.load == .kg)
                        Divider().overlay(Palette.hairline)
                    }
                    if rows.count > 6 {
                        Text("+ \(rows.count - 6) more").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole session")
            Button { model.start(item, gym: chosen) } label: { Text("Start \(session.name)").lineLimit(1) }
                .buttonStyle(PrimaryButtonStyle(height: 60))
        }
        .task(id: "\(item.id)/\(chosen?.id ?? "")") {
            draft = try? model.workouts.draft(plan: item.plan, session: session, gym: chosen)
        }
    }

    var when: some View {
        HStack(spacing: 8) {
            TapeTag((item.entry?.date ?? item.session.date).map { model.relativeDay($0) == "Today" ? "Today" : "Next" } ?? "Up next")
            Text(detail).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary).lineLimit(2)
        }
    }

    /// "Thursday, week 2 of 6" after the tag.
    var detail: String {
        let label = model.upNextLabel(item)
        for prefix in ["Today, ", "Up next, "] where label.hasPrefix(prefix) { return String(label.dropFirst(prefix.count)).capitalizedFirst }
        return label
    }

    var assistantNote: String? {
        let text = item.session.intent ?? item.plan?.workoutPlan?.rationale
        guard let text, !text.isEmpty else { return nil }
        return text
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
            if let words = picture.words, case .stack = picture.kind { dose += ", \(words.lowercased().capitalizedFirst)" }
            else if let load, load > 0 { dose += ", \(TrainingMath.number(load)) \(unit)" + (it.implement.map { if case .dumbbells = $0 { " each" } else { "" } } ?? "") }
            return SessionLiftRow.Row(name: it.name, dose: dose, picture: picture)
        }
        let cardio = draft.cardio.filter { $0.phase == nil }.map { c in
            SessionLiftRow.Row(name: CardioSection.label(c.modality), dose: c.plan ?? "", picture: nil, incline: c.onTreadmill && (c.incline ?? 0) > 0)
        }
        return lifts + cardio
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
    let pick: (Gym) -> Void

    var body: some View {
        Menu {
            ForEach(model.gyms) { g in
                Button { pick(g) } label: {
                    if g.id == selected?.id { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                }
            }
            Divider()
            Button { model.manageGyms() } label: { Label("Manage gyms…", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 8) {
                Text(selected?.name ?? "Choose gym").foregroundStyle(Palette.text)
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("Gym: \(selected?.name ?? "none")")
        .accessibilityHint("Change gym or manage gyms")
    }
}

/// The first few exercises of a session with their dose.
struct ExerciseLines: View {
    let session: SessionPlan
    var limit = Int.max

    var body: some View {
        let lines = session.lines
        VStack(alignment: .leading, spacing: 10) {
            // The full list shows the optional rounds around the workout; the card stays short.
            if limit == .max, session.hasRound("warmup") { part("Warm-up · optional", session.lines(phase: "warmup")) }
            if limit == .max, session.hasRound("warmup") || session.hasRound("cooldown") { Eyebrow("Workout").padding(.top, 4) }
            ForEach(Array(lines.prefix(limit).enumerated()), id: \.offset) { _, line in row(line) }
            if lines.count > limit {
                Text("+ \(lines.count - limit) more").font(.subheadline).foregroundStyle(Palette.tertiary)
            }
            if limit == .max, session.hasRound("cooldown") { part("Cool-down · optional", session.lines(phase: "cooldown")) }
        }
    }

    @ViewBuilder func part(_ title: String, _ lines: [(name: String, dose: String)]) -> some View {
        Eyebrow(title).padding(.top, 4)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
    }

    func row(_ line: (name: String, dose: String)) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(line.name).foregroundStyle(Palette.text)
            Spacer(minLength: 12)
            Text(line.dose).foregroundStyle(Palette.secondary).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

/// Nothing planned: ask the assistant, with the words ready to copy.
struct EmptyPlanCard: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false
    static let prompt = "Plan this week's workouts with OpenWeights."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.incomingPrograms.isEmpty {
                TapeTag("Nothing planned", .ink)
                Text("Ask your assistant").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Text(model.account?.lastSyncAt == nil ? "Connect it above, then ask it to plan your week."
                     : "It plans your week; new plans arrive when you sync or reopen the app.")
                    .font(.callout.weight(.medium)).foregroundStyle(Palette.secondary)
                if model.account?.lastSyncAt != nil { promptBox }
            } else {
                TapeTag("New program")
                Text("A program is waiting").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Text("Your assistant sent a program. Review it on the Plan tab.").font(.callout.weight(.medium)).foregroundStyle(Palette.secondary)
                Button { model.tab = .plan } label: { Text("Review the program") }
                    .buttonStyle(PrimaryButtonStyle(height: 56))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32

    var promptBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Self.prompt).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
            Button {
                UIPasteboard.general.string = Self.prompt
                copied = true
            } label: { Label(copied ? "Copied" : "Copy prompt", systemImage: copied ? "checkmark" : "doc.on.doc") }
                .buttonStyle(SecondaryButtonStyle(height: 44, emphasized: true))
        }
        .padding(14)
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.stroke, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
        .padding(.top, 4)
    }
}

/// A rest day: today is for recovering; the next session, and what it holds.
struct RestDayCard: View {
    @Environment(AppModel.self) private var model
    let next: Startable
    let open: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34

    var trainedToday: Bool { model.weekDays.first { $0.isToday }?.state == .done }

    var body: some View {
        let day = next.entry?.date ?? next.session.date ?? model.today
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TapeTag(trainedToday ? "Done today" : "Rest day", trainedToday ? .done : .ink)
                if let e = next.entry, let schedule = model.schedule {
                    Text("Week \(e.week) of \(schedule.weeks)").font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                }
            }
            Text(trainedToday ? "Recover" : "Rest").font(.stamped(titleSize)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Text(trainedToday ? "Today's training is in. Sleep and food do the rest." : "Nothing planned today. Sleep and food do the work.")
                .font(.callout.weight(.medium)).foregroundStyle(Palette.secondary)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next: \(next.session.name), \(model.relativeDay(day) == "Tomorrow" ? "tomorrow" : model.relativeDay(day))").font(.headline).foregroundStyle(Palette.text)
                    Text(next.session.summary).font(.subheadline).foregroundStyle(Palette.secondary)
                    ExerciseLines(session: next.session, limit: 3).padding(.top, 6)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole session")
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Week

/// Seven days: done (green tick), today (accent ring), planned (ink ring), rest (a dot).
struct WeekStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.tab = .plan } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("This week").font(.headline).foregroundStyle(Palette.text)
                    Spacer()
                    Text("Plan").font(.body.weight(.semibold)).foregroundStyle(Palette.accentText)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.accentText)
                }
                HStack(spacing: 0) {
                    ForEach(model.weekDays) { d in
                        VStack(spacing: 6) {
                            ZStack {
                                switch d.state {
                                case .done:
                                    Circle().fill(Palette.done)
                                    Image(systemName: "checkmark").font(.footnote.weight(.heavy)).foregroundStyle(Palette.onDone)
                                case .planned:
                                    Circle().strokeBorder(d.isToday ? Palette.accent : Palette.text, lineWidth: d.isToday ? 3 : 2)
                                case .rest:
                                    if d.isToday { Circle().strokeBorder(Palette.accent, lineWidth: 3) }
                                    Circle().fill(Palette.tertiary).frame(width: 5, height: 5)
                                }
                            }
                            .frame(width: 30, height: 30)
                            Text(d.letter).font(.caption.weight(d.isToday ? .heavy : .semibold))
                                .foregroundStyle(d.isToday ? Palette.accentText : Palette.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week")
        .accessibilityValue(model.weekDays.map(\.accessibilityLabel).joined(separator: "; "))
        .accessibilityHint("Opens Plan")
        .accessibilityAddTraits(.isButton)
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

/// The whole session before starting it, with the gym to train at.
struct SessionPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Startable
    @State private var gym: Gym?

    var body: some View {
        let chosen = gym ?? model.gymFor(session: item.session)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.session.name).font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text)
                        Text(model.when(item.session)).font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    if let intent = item.session.intent { Text(intent).font(.callout).foregroundStyle(Palette.secondary) }
                    ExerciseLines(session: item.session).card()
                    if let w = item.session.warmup {
                        VStack(alignment: .leading, spacing: 6) { Eyebrow("Warm-up"); Text(w).font(.callout).foregroundStyle(Palette.text) }
                    }
                    GymMenu(selected: chosen) { gym = $0 }
                }
                .padding(20)
            }
            .screenBackground()
            .safeAreaInset(edge: .bottom) {
                Button { dismiss(); model.start(item, gym: chosen) } label: { Label("Start workout", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
    }
}

struct ConnectCard: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Connect your assistant", systemImage: "link").font(.headline).foregroundStyle(Palette.text)
            Text("In Claude, open Settings → Connectors → Add custom connector, and paste this link. It's private to you; don't share it.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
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
        .card(padding: 20, radius: 28)
    }
}
