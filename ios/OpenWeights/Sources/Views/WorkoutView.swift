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
                    let groups = workout.displayGroups
                    ForEach(groups, id: \.first) { group in
                        if group.count == 1 {
                            ExerciseSection(index: group[0])
                        } else {
                            GroupSection(indices: group, letter: Self.letter(for: group, in: groups, items: workout.items))
                        }
                    }
                    ForEach(workout.cardio.indices, id: \.self) { i in
                        CardioSection(index: i)
                    }
                    Section {
                        Button { adding = true } label: { Label("Add exercise", systemImage: "plus") }
                        Menu {
                            ForEach(CardioSection.modalities, id: \.self) { m in
                                Button(CardioSection.label(m)) { model.addCardio(m) }
                            }
                        } label: { Label("Add cardio", systemImage: "figure.run") }
                    }
                }
                .navigationTitle(workout.name)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) {
                    if let ends = workout.restEndsAt { RestTimerBar(endsAt: ends) }
                }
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
                            Section {
                                Text("\(workout.doneSetCount) of \(workout.plannedSetCount) sets done")
                                if !workout.cardio.isEmpty {
                                    Text("\(workout.cardio.filter(\.done).count) of \(workout.cardio.count) cardio done")
                                }
                            }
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

extension WorkoutView {
    /// Supersets and circuits are lettered A, B, C… in order.
    static func letter(for group: [Int], in groups: [[Int]], items: [WorkoutDraft.Item]) -> String {
        let grouped = groups.filter { $0.count > 1 }
        let n = grouped.firstIndex(of: group) ?? 0
        return String(UnicodeScalar(UInt8(65 + n % 26)))
    }
}

/// A superset or circuit: one card, exercises labeled A1, A2…, sets interleaved by round.
struct GroupSection: View {
    @Environment(AppModel.self) private var model
    let indices: [Int]
    let letter: String

    var body: some View {
        if let w = model.activeWorkout, let first = w.items[safe: indices[0]] {
            let rounds = indices.map { w.items[safe: $0]?.sets.count ?? 0 }.max() ?? 0
            Section {
                ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                    if let item = w.items[safe: i] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(letter)\(n + 1)  \(item.name)").font(.subheadline.bold())
                            if let last = item.lastTime { Text("Last: \(last)").font(.caption).foregroundStyle(.secondary) }
                            if let cue = item.cue { Text(cue).font(.caption).foregroundStyle(.secondary) }
                            if item.calibrate {
                                Text("New exercise: start light and work up to the target effort.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                ForEach(0..<rounds, id: \.self) { r in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Round \(r + 1)").font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                            if let item = w.items[safe: i], r < item.sets.count {
                                SetRow(set: Binding(
                                    get: { model.activeWorkout?.items[safe: i]?.sets[safe: r] ?? .init() },
                                    set: { model.activeWorkout?.items[i].sets[r] = $0 }
                                ), label: "\(letter)\(n + 1)", measure: item.measure, unit: model.units.load.rawValue,
                                   implement: item.implement) {
                                    model.setDone(item: i, set: r)
                                }
                            }
                        }
                    }
                }
                Button("Add round") {
                    for i in indices {
                        guard var last = model.activeWorkout?.items[i].sets.last else { continue }
                        last.id = UUID(); last.done = false
                        model.activeWorkout?.items[i].sets.append(last)
                    }
                }
                .font(.footnote)
            } header: {
                Text(first.groupKind == "circuit" ? "Circuit \(letter)" : "Superset \(letter)")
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
                    ), label: "Set \(j + 1)", measure: item.measure, unit: model.units.load.rawValue, implement: item.implement) {
                        model.setDone(item: index, set: j)
                    }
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
                    if let last = item.lastTime {
                        Text("Last: \(last)").textCase(nil).font(.caption).foregroundStyle(.secondary)
                    }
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
    let label: String
    let measure: Measure
    let unit: String
    var implement: LoadResolver.Implement?
    var onDone: () -> Void = {}

    var plates: String? {
        guard measure == .loadReps, let load = set.load, let implement,
              let p = LoadResolver.platesPerSide(load: load, implement: implement) else { return nil }
        return p.isEmpty ? "Empty bar" : p.map { TrainingMath.number($0) }.joined(separator: " + ") + " per side"
    }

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
            Text("\(label)\(target.isEmpty ? "" : "  ·  \(target)")").font(.caption).foregroundStyle(.secondary)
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
                    if set.done { onDone() }
                } label: {
                    Image(systemName: set.done ? "checkmark.circle.fill" : "circle").imageScale(.large)
                }
                .buttonStyle(.plain)
                .foregroundStyle(set.done ? Color.green : Color.secondary)
            }
            if let plates { Text(plates).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}

/// Counts down to the end of the rest period; buzzes once when it's over.
struct RestTimerBar: View {
    @Environment(AppModel.self) private var model
    let endsAt: Date
    @State private var buzzed = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(endsAt.timeIntervalSince(context.date).rounded(.up)))
            HStack(spacing: 14) {
                Image(systemName: left == 0 ? "bell.fill" : "timer")
                Text(left == 0 ? "Rest's up" : String(format: "Rest %d:%02d", left / 60, left % 60))
                    .font(.headline).monospacedDigit()
                Spacer()
                Button("+15s") { model.extendRest(by: 15) }.buttonStyle(.bordered)
                Button(left == 0 ? "Done" : "Skip") { model.endRest() }.buttonStyle(.borderedProminent)
            }
            .padding(.horizontal).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal).padding(.bottom, 4)
            .onChange(of: left == 0) { _, over in
                if over && !buzzed { buzzed = true; UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
        .onChange(of: endsAt) { _, _ in buzzed = false }
    }
}

struct CardioSection: View {
    @Environment(AppModel.self) private var model
    let index: Int

    static let modalities = ["run", "walk", "bike", "row", "swim", "elliptical", "stair", "ski_erg", "jump_rope", "hike", "other"]
    static func label(_ m: String) -> String {
        ["ski_erg": "Ski Erg", "jump_rope": "Jump Rope", "stair": "Stair Climber"][m] ?? m.capitalized
    }

    var body: some View {
        if let c = model.activeWorkout?.cardio[safe: index] {
            let binding = Binding(get: { model.activeWorkout?.cardio[safe: index] ?? c },
                                  set: { model.activeWorkout?.cardio[index] = $0 })
            let unit = CardioUnits.unit(c.modality, model.units)
            Section {
                if let plan = c.plan { Text(plan).font(.callout).foregroundStyle(.secondary) }
                HStack(spacing: 8) {
                    UnitField(unit: "min", value: binding.minutes)
                    if let unit { UnitField(unit: unit.label, value: binding.distance) }
                    UnitField(unit: "bpm", value: binding.avgHr)
                    Menu {
                        Button("No RPE") { binding.wrappedValue.rpe = nil }
                        ForEach(Array(stride(from: 1.0, through: 10, by: 1)), id: \.self) { v in
                            Button("RPE \(TrainingMath.number(v))") { binding.wrappedValue.rpe = v }
                        }
                    } label: { Text(c.rpe.map { "@\(TrainingMath.number($0))" } ?? "RPE").frame(minWidth: 44) }
                    Spacer()
                    Button { binding.wrappedValue.done.toggle() } label: {
                        Image(systemName: c.done ? "checkmark.circle.fill" : "circle").imageScale(.large)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(c.done ? Color.green : Color.secondary)
                }
            } header: {
                Text(Self.label(c.modality) + (c.indoor == true ? " (indoor)" : ""))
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

/// A short number field with its unit always visible.
struct UnitField: View {
    let unit: String
    @Binding var value: Double?

    var body: some View {
        HStack(spacing: 3) {
            TextField("–", value: $value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 50)
                .textFieldStyle(.roundedBorder)
            Text(unit).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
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
