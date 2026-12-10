import OpenWeightsKit
import SwiftUI

struct WorkoutView: View {
    @Environment(AppModel.self) private var model
    @State private var finishing = false
    @State private var adding = false
    @State private var sessionRpe = 7.0

    var body: some View {
        NavigationStack {
            if let workout = model.activeWorkout {
                List {
                    if let intent = workout.intent {
                        Section { Text(intent).font(.callout).foregroundStyle(.secondary) }
                    }
                    ForEach(workout.items.indices, id: \.self) { i in
                        ExerciseSection(index: i)
                    }
                    Section {
                        Button { adding = true } label: { Label("Add exercise", systemImage: "plus") }
                    }
                }
                .navigationTitle(workout.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Menu("More") {
                            Button("Discard workout", role: .destructive) { model.discardWorkout() }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Finish") { finishing = true }.bold()
                    }
                }
                .sheet(isPresented: $adding) { ExercisePicker(gymId: workout.gymId) { model.addExercise($0); adding = false } }
                .sheet(isPresented: $finishing) {
                    NavigationStack {
                        Form {
                            Section("How hard was it overall?") {
                                VStack {
                                    Text("RPE \(TrainingMath.number(sessionRpe))").font(.title2.bold())
                                    Slider(value: $sessionRpe, in: 1...10, step: 0.5)
                                }
                            }
                            Section { Text("\(workout.doneSetCount) of \(workout.plannedSetCount) sets done") }
                        }
                        .navigationTitle("Finish workout")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") { finishing = false; model.finishWorkout(rpe: sessionRpe) }
                            }
                            ToolbarItem(placement: .cancellationAction) { Button("Back") { finishing = false } }
                        }
                    }
                    .presentationDetents([.medium])
                }
            }
        }
    }
}

struct ExerciseSection: View {
    @Environment(AppModel.self) private var model
    let index: Int

    var body: some View {
        @Bindable var model = model
        if let item = model.activeWorkout?.items[safe: index] {
            Section {
                if item.calibrate {
                    Label("New exercise: start light and work up to the target effort.", systemImage: "scope")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let cue = item.cue { Text(cue).font(.footnote).foregroundStyle(.secondary) }
                ForEach(item.sets.indices, id: \.self) { j in
                    SetRow(set: Binding(
                        get: { model.activeWorkout?.items[safe: index]?.sets[safe: j] ?? .init() },
                        set: { model.activeWorkout?.items[index].sets[j] = $0 }
                    ), number: j + 1, measure: item.measure, unit: model.units.load.rawValue)
                }
                Button("Add set") {
                    var last = item.sets.last ?? .init()
                    last.id = UUID(); last.done = false
                    model.activeWorkout?.items[index].sets.append(last)
                }
                .font(.footnote)
            } header: {
                VStack(alignment: .leading) {
                    Text(item.name)
                    if let original = item.substitutedFor {
                        Text("Swapped in for \(Catalog.shared.exercise(original)?.name ?? original)").textCase(nil).font(.caption)
                    }
                }
            }
        }
    }
}

struct SetRow: View {
    @Binding var set: WorkoutDraft.PlannedSet
    let number: Int
    let measure: Measure
    let unit: String

    var target: String {
        var parts: [String] = []
        if let r = set.targetReps { parts.append("\(r.label) reps") }
        if let t = set.targetTimeS { parts.append("\(t)s") }
        if let rpe = set.targetRpe { parts.append("RPE \(TrainingMath.number(rpe))") }
        if let l = set.suggestedLoad { parts.append("\(TrainingMath.number(l)) \(unit)") }
        if let k = set.kind, k != "working" { parts.insert(k, at: 0) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Set \(number)\(target.isEmpty ? "" : "  ·  \(target)")").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if measure == .loadReps || measure == .bodyweight || measure == .loadDistance {
                    NumberField(measure == .bodyweight ? "+\(unit)" : unit, value: $set.load)
                }
                if measure == .time {
                    NumberField("sec", value: Binding(get: { set.timeS.map(Double.init) }, set: { set.timeS = $0.map { Int($0) } }))
                } else if measure == .loadDistance {
                    NumberField("m", value: $set.distanceM)
                } else {
                    NumberField("reps", value: Binding(get: { set.reps.map(Double.init) }, set: { set.reps = $0.map { Int($0) } }))
                }
                Menu {
                    Button("No RPE") { set.rpe = nil }
                    ForEach([6.0, 6.5, 7, 7.5, 8, 8.5, 9, 9.5, 10], id: \.self) { v in Button("RPE \(TrainingMath.number(v))") { set.rpe = v } }
                } label: {
                    Text(set.rpe.map { "@\(TrainingMath.number($0))" } ?? "RPE").frame(minWidth: 44)
                }
                Spacer()
                Button {
                    set.done.toggle()
                    if set.done && set.rpe == nil { set.rpe = set.targetRpe }
                } label: {
                    Image(systemName: set.done ? "checkmark.circle.fill" : "circle").imageScale(.large)
                }
                .buttonStyle(.plain)
                .foregroundStyle(set.done ? Color.green : Color.secondary)
            }
        }
    }
}

struct NumberField: View {
    let label: String
    @Binding var value: Double?

    init(_ label: String, value: Binding<Double?>) {
        self.label = label
        _value = value
    }

    var body: some View {
        TextField(label, value: $value, format: .number)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .textFieldStyle(.roundedBorder)
    }
}

struct ExercisePicker: View {
    @Environment(AppModel.self) private var model
    let gymId: String?
    let pick: (String) -> Void
    @State private var query = ""

    var results: [Catalog.Exercise] {
        let gym = model.gyms.first { $0.id == gymId }
        let owned = Catalog.shared.owned(gym?.items ?? [])
        let q = query.lowercased()
        return Catalog.shared.exercises
            .filter { Catalog.shared.canDo(equipment: $0.equipment, alternatives: $0.equipment_alternatives, owned: owned) }
            .filter { q.isEmpty ? $0.staple : ($0.name.lowercased().contains(q) || $0.aliases.contains { $0.contains(q) }) }
            .prefix(60).map { $0 }
    }

    var body: some View {
        NavigationStack {
            List(results) { ex in
                Button { pick(ex.id) } label: {
                    VStack(alignment: .leading) {
                        Text(ex.name)
                        Text(ex.primary_muscles.joined(separator: ", ").replacingOccurrences(of: "_", with: " "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
