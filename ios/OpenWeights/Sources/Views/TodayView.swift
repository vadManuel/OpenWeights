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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.account?.lastSyncAt == nil { ConnectCard() }
                    if let next = model.upNext {
                        UpNextCard(item: next) { preview = next }
                    } else {
                        EmptyPlanCard()
                    }
                    // The rest of the week, programs and new plans live on the Plan tab.
                    WeekStrip()
                    Button { startingEmpty = true } label: { Label("Empty workout", systemImage: "plus") }
                        .buttonStyle(SecondaryButtonStyle())
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Today")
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

struct UpNextCard: View {
    @Environment(AppModel.self) private var model
    let item: Startable
    let open: () -> Void
    @State private var gym: Gym?

    var body: some View {
        let session = item.session
        let chosen = gym ?? model.gymFor(session: session)
        VStack(alignment: .leading, spacing: 16) {
            // Where you're training sits with when: one row, wrapping at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) {
                    eyebrow
                    Spacer(minLength: 8)
                    GymMenu(selected: chosen) { gym = $0 }
                }
                VStack(alignment: .leading, spacing: 10) {
                    eyebrow
                    GymMenu(selected: chosen) { gym = $0 }
                }
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.name).font(.title.weight(.heavy)).foregroundStyle(Palette.text)
                            .multilineTextAlignment(.leading)
                        Text(session.summary).font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    ExerciseLines(session: session, limit: 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole session")
            Button { model.start(item, gym: chosen) } label: { Label("Start workout", systemImage: "play.fill") }
                .buttonStyle(PrimaryButtonStyle())
        }
        .card(padding: 20, radius: 28)
    }

    var eyebrow: some View {
        Text(model.upNextLabel(item)).font(.caption.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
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
                Image(systemName: "mappin.and.ellipse").foregroundStyle(Palette.secondary)
                Text(selected?.name ?? "Choose gym").foregroundStyle(Palette.text)
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .overlay { Capsule().strokeBorder(Palette.stroke) } // 3:1 (#16)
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

struct EmptyPlanCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "sparkles").font(.title2).foregroundStyle(Palette.voltText)
            if model.incomingPrograms.isEmpty {
                Text("Nothing planned yet").font(.title3.bold()).foregroundStyle(Palette.text)
                Text("Ask your assistant: \u{201C}Plan tomorrow's workout with OpenWeights.\u{201D} It shows up here after the next sync.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
            } else {
                Text("A new program is waiting").font(.title3.bold()).foregroundStyle(Palette.text)
                Text("Review it on the Plan tab.").font(.subheadline).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20, radius: 28)
    }
}

// MARK: Week

struct WeekStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.tab = .plan } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("This week").font(.title3.bold()).foregroundStyle(Palette.text)
                    Spacer()
                    Text("Plan").font(.body.weight(.semibold)).foregroundStyle(Palette.voltText)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.voltText)
                }
                .padding(.horizontal, 4)
                HStack(spacing: 6) {
                    ForEach(model.weekDays) { d in
                        VStack(spacing: 8) {
                            Text(d.letter).font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
                            ZStack {
                                switch d.state {
                                case .done:
                                    Circle().fill(Palette.volt)
                                    Image(systemName: "checkmark").font(.caption.weight(.heavy)).foregroundStyle(Palette.onVolt)
                                case .planned:
                                    Circle().strokeBorder(Palette.secondary, lineWidth: 2)
                                case .rest:
                                    // A dash and a solid ring: the old dashed ring vanished from a meter away.
                                    Circle().strokeBorder(Palette.tertiary, lineWidth: 2)
                                    Image(systemName: "minus").font(.caption.weight(.heavy)).foregroundStyle(Palette.tertiary)
                                }
                                if d.isToday && d.state != .done { Circle().fill(Palette.voltText).frame(width: 8, height: 8) }
                            }
                            .frame(width: 30, height: 30)
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(d.isToday ? Palette.raised : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    .buttonStyle(PrimaryButtonStyle(height: 50))
            } else {
                ProgressView()
            }
        }
        .card(padding: 20, radius: 28)
    }
}
