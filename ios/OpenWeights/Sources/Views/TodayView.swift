import OpenWeightsKit
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @State private var starting: Starting?
    @State private var startingEmpty = false

    struct Starting { var plan: PlanRecord?; var entry: ProgramSchedule.Entry?; var session: SessionPlan }

    var body: some View {
        NavigationStack {
            List {
                if model.account?.lastSyncAt == nil {
                    Section { ConnectCard() }
                }
                if !model.incomingPrograms.isEmpty {
                    Section("New program from your assistant") {
                        ForEach(model.incomingPrograms) { IncomingProgramRow(record: $0) }
                    }
                }
                ProgramSection { starting = Starting(plan: nil, entry: $0, session: $0.session) }
                Section {
                    if model.inbox.isEmpty {
                        Text("No workouts yet. Ask your assistant to plan one, for example: \u{201C}Plan tomorrow's workout with OpenWeights.\u{201D}")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.inbox) { plan in
                        PlanRows(plan: plan) { starting = Starting(plan: plan, entry: nil, session: $0) }
                    }
                } header: { Text("From your assistant") }
                Section {
                    Button("Start an empty workout") { startingEmpty = true }
                }
            }
            .navigationTitle("Today")
            .refreshable { await model.syncNow() }
            .toolbar {
                if model.syncing { ProgressView() }
            }
            .confirmationDialog("Where are you training?", isPresented: .init(get: { starting != nil }, set: { if !$0 { starting = nil } })) {
                if let s = starting {
                    gymButtons { gym in
                        if let e = s.entry { model.start(entry: e, gym: gym) }
                        else if let p = s.plan { model.start(plan: p, session: s.session, gym: gym) }
                    }
                }
            } message: {
                if let s = starting?.session, let g = model.gymFor(session: s) { Text("Planned for \(g.name)") }
            }
            .confirmationDialog("Where are you training?", isPresented: $startingEmpty) {
                gymButtons { model.startEmpty(gym: $0) }
            } message: {
                if let g = model.todaysGym { Text("Today's gym: \(g.name)") }
            }
        }
    }

    @ViewBuilder func gymButtons(_ action: @escaping (Gym) -> Void) -> some View {
        let suggested = starting.map { model.gymFor(session: $0.session) } ?? model.todaysGym
        let ordered = model.gyms.sorted { a, _ in a.id == suggested?.id }
        ForEach(ordered) { g in Button(g.id == suggested?.id ? "\(g.name) (planned)" : g.name) { action(g) } }
    }
}

struct PlanRows: View {
    @Environment(AppModel.self) private var model
    let plan: PlanRecord
    let start: (SessionPlan) -> Void

    var body: some View {
        if let p = plan.workoutPlan {
            ForEach(p.sessions) { s in
                Button { start(s) } label: { SessionRow(session: s, gym: model.gymFor(session: s)) }
                    .buttonStyle(.plain)
            }
            if !p.rationale.isEmpty {
                Text(p.rationale).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct SessionRow: View {
    let session: SessionPlan
    let gym: Gym?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(session.name).font(.headline)
                Spacer()
                Image(systemName: "play.circle.fill").foregroundStyle(.tint).imageScale(.large)
            }
            Text([session.date, gym?.name, "\(session.estimated_minutes) min"].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
            let names = session.blocks.flatMap { $0.exercises?.map(\.name) ?? ($0.modality.map { [$0.capitalized] } ?? []) }
            Text(names.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct ConnectCard: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Connect your assistant", systemImage: "link").font(.headline)
            Text("In Claude, open Settings → Connectors → Add custom connector, and paste this URL. It's private to you; don't share it.")
                .font(.callout).foregroundStyle(.secondary)
            if let url = model.connectorURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy connector URL", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
            } else {
                ProgressView()
            }
        }
        .padding(.vertical, 6)
    }
}
