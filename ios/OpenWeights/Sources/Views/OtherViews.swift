import OpenWeightsKit
import GRDB
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List(model.history) { s in
                NavigationLink {
                    SessionDetail(session: s)
                } label: {
                    VStack(alignment: .leading) {
                        Text(s.name ?? (s.source == "healthkit" ? "Imported workout" : "Workout")).font(.headline)
                        Text([s.localDate, model.gyms.first { $0.id == s.gymId }?.name, s.sessionRpe.map { "RPE \(TrainingMath.number($0))" }]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay { if model.history.isEmpty { ContentUnavailableView("No workouts yet", systemImage: "calendar") } }
            .navigationTitle("History")
        }
    }
}

struct SessionDetail: View {
    @Environment(AppModel.self) private var model
    let session: WorkoutSession
    @State private var rows: [(String, [String])] = []

    var body: some View {
        List(rows, id: \.0) { name, sets in
            Section(name) { ForEach(sets, id: \.self) { Text($0).monospacedDigit() } }
        }
        .navigationTitle(session.name ?? "Workout")
        .task {
            let units = model.units
            rows = (try? model.db.writer.read { db in
                try SessionExercise.filter(Column("session_id") == session.id).order(Column("position")).fetchAll(db).map { e in
                    let ex = Catalog.shared.exercise(e.exerciseId)
                    let sets = try SetLog.filter(Column("session_exercise_id") == e.id).order(Column("position")).fetchAll(db).map {
                        TrainingMath.setString(measure: ex?.measure ?? .loadReps, load: $0.loadKg.map { units.load(fromKg: $0) },
                                               reps: $0.reps, timeS: $0.timeS, distanceM: $0.distanceM, rpe: $0.rpe)
                    }
                    return (ex?.name ?? e.exerciseId, sets)
                }
            }) ?? []
        }
    }
}

struct GymsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.gyms) { g in
                    NavigationLink { GymEditor(gym: g) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(g.name).font(.headline)
                                Text(g.items.isEmpty ? "Bodyweight only" : "\(g.items.count) items")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if g.id == model.gymSettings?.default_gym_id { Text("Default").font(.caption).foregroundStyle(.secondary) }
                            if g.updatedBy == "assistant" { Image(systemName: "sparkles").foregroundStyle(.secondary) }
                        }
                    }
                    .swipeActions {
                        if g.id != model.gymSettings?.default_gym_id {
                            Button("Default") { model.makeDefault(g) }.tint(.blue)
                            Button("Archive", role: .destructive) { model.archive(g) }
                        }
                    }
                }
            }
            .navigationTitle("Gyms")
            .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
            .confirmationDialog("Start from", isPresented: $adding) {
                ForEach(Catalog.shared.presets) { p in
                    Button(p.name) {
                        model.save(gym: Gym(name: p.name, items: p.items, weights: p.default_weights?[model.units.load.rawValue], notes: p.notes))
                    }
                }
            }
        }
    }
}

struct GymEditor: View {
    @Environment(AppModel.self) private var model
    @State var gym: Gym

    var body: some View {
        Form {
            Section("Name") { TextField("Name", text: $gym.name) }
            Section {
                TextField("Notes (e.g. racks busy 5–6pm)", text: Binding(get: { gym.notes ?? "" }, set: { gym.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
            }
            Section("Equipment") {
                ForEach(Catalog.shared.vocab.equipment, id: \.id) { item in
                    Toggle(item.label, isOn: Binding(
                        get: { gym.items.contains(item.id) },
                        set: { on in if on { gym.items.append(item.id) } else { gym.items.removeAll { $0 == item.id } } }
                    ))
                }
            }
        }
        .navigationTitle(gym.name)
        .onDisappear { model.save(gym: gym) }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Units") {
                    Picker("Units", selection: Binding(get: { model.units.load == .kg }, set: { model.setUnits($0 ? .metric : .imperial) })) {
                        Text("kg / km").tag(true)
                        Text("lb / mi").tag(false)
                    }.pickerStyle(.segmented)
                }
                Section {
                    Toggle("Body data (weight, sleep, heart rate)", isOn: Binding(get: { model.sharing.body }, set: { model.setSharing(Sharing(body: $0, notes: model.sharing.notes)) }))
                    Toggle("Notes", isOn: Binding(get: { model.sharing.notes }, set: { model.setSharing(Sharing(body: model.sharing.body, notes: $0)) }))
                } header: { Text("Shared with your assistant") } footer: {
                    Text("Workouts, goals, gyms, and injuries are always shared: your assistant needs them to plan.")
                }
                Section {
                    if let url = model.connectorURL {
                        Button(copied ? "Copied" : "Copy connector URL") { UIPasteboard.general.string = url.absoluteString; copied = true }
                    }
                    Button("Sync now") { Task { await model.syncNow() } }.disabled(model.syncing)
                    if let last = model.account?.lastSyncAt {
                        LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Server", value: model.account?.server.host() ?? model.serverURL.host() ?? "")
                } header: { Text("Assistant") }
                Section {
                    Button("Delete my data from the server", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("The server only holds an encrypted summary and items waiting for this phone. Your full history stays here.")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Delete everything the server holds for you?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete server data", role: .destructive) { Task { await model.deleteServerData() } }
            }
        }
    }
}
