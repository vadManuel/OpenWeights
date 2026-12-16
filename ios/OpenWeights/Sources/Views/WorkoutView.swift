import OpenWeightsKit
import SwiftUI

struct WorkoutView: View {
    @Environment(AppModel.self) private var model
    #if DEBUG
    @State private var finishing = UserDefaults.standard.bool(forKey: "OpenWeightsFinish")
    @State private var adding = UserDefaults.standard.bool(forKey: "OpenWeightsAddExercise")
    #else
    @State private var finishing = false
    @State private var adding = false
    #endif
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            if let workout = model.activeWorkout {
                if !model.showingList && !workout.guideSteps.isEmpty {
                    GuidedView { finishing = true }
                        .toolbar(.hidden, for: .navigationBar)
                        .sheet(isPresented: $finishing) { FinishSheet(workout: workout) }
                } else {
                    list(workout)
                }
            }
        }
        .overlay {
            if let intro = model.intro { IntroView(intro: intro).transition(.opacity) }
        }
        // On an interval, above End… and Next interval so Undo doesn't cover them (#17).
        .toast(bottom: model.activeWorkout?.guide?.phase == .interval && !model.showingList ? 160 : 110)
    }

    @ViewBuilder func list(_ workout: WorkoutDraft) -> some View {
                let groups = workout.displayGroups
                let current = workout.currentSet
                ScrollView {
                    // Lazy: only the cards on screen are built and kept up to date.
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if let intent = workout.intent {
                            Text(intent).font(.subheadline).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
                        }
                        let units = workout.units
                        ForEach(Array(units.enumerated()), id: \.offset) { n, unit in
                            let phase = workout.phase(of: unit)
                            if n == 0 || workout.phase(of: units[n - 1]) != phase {
                                RoundHeader(phase: phase, first: n == 0)
                            }
                            switch unit {
                            case .group(let group):
                                if group.count == 1 {
                                    ExerciseCard(index: group[0], current: current)
                                } else {
                                    GroupCard(indices: group, letter: WorkoutView.letter(for: group, in: groups), current: current)
                                }
                            case .cardio(let k):
                                CardioCard(index: k)
                            }
                        }
                        HStack(spacing: 10) {
                            Button { adding = true } label: { Label("Exercise", systemImage: "plus") }
                                .buttonStyle(SecondaryButtonStyle())
                            Menu {
                                ForEach(CardioSection.modalities, id: \.self) { m in
                                    Button(CardioSection.label(m)) { model.addCardio(m) }
                                }
                            } label: {
                                Label("Cardio", systemImage: "figure.run").secondaryCapsule() // like + Exercise (#16)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 12).padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .setSwipeContainer()
                .screenBackground()
                .safeAreaBar(edge: .top, spacing: 0) { ProgressHeader(done: workout.doneSetCount, total: workout.plannedSetCount) }
                .safeAreaInset(edge: .bottom) {
                    if let ends = workout.restEndsAt {
                        // Tapping the clock (not ±15 or Skip) goes back to guided mode, the rest still running.
                        RestTimerBar(endsAt: ends, next: current.flatMap { workout.describe($0) },
                                     toGuided: workout.guideSteps.isEmpty ? nil : { model.enterGuide() })
                    } else if !workout.guideSteps.isEmpty {
                        Button { model.enterGuide() } label: {
                            Label(workout.guide == nil ? "Guide me through it" : "Back to guided", systemImage: "play.fill")
                                .font(.headline).foregroundStyle(Palette.onAccent).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent).tint(Palette.accent).controlSize(.extraLarge)
                        .padding(.horizontal, 16).padding(.bottom, 4)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { WorkoutTitle(workout: workout) }
                    ToolbarItem(placement: .cancellationAction) {
                        Button { model.workoutOpen = false } label: { Image(systemName: "chevron.down") }
                            .accessibilityLabel("Minimize workout")
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Menu {
                            Button { adding = true } label: { Label("Add exercise", systemImage: "plus") }
                            Menu {
                                ForEach(CardioSection.modalities, id: \.self) { m in Button(CardioSection.label(m)) { model.addCardio(m) } }
                            } label: { Label("Add cardio", systemImage: "figure.run") }
                            Divider()
                            Button(role: .destructive) { confirmDiscard = true } label: { Label("Discard workout", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel("More")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button { finishing = true } label: { Text("Finish").fontWeight(.bold).foregroundStyle(Palette.onAccent) }
                            .buttonStyle(.glassProminent).tint(Palette.accent)
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                            .fontWeight(.semibold)
                    }
                }
                .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                    Button("Discard workout", role: .destructive) { model.discardWorkout() }
                } message: { Text("Nothing from it is saved.") }
                .sheet(isPresented: $adding) { ExercisePicker(gymId: workout.gymId) { model.addExercise($0); adding = false } }
                .sheet(isPresented: $finishing) { FinishSheet(workout: workout) }
    }

    /// Supersets and circuits are lettered A, B, C… in order.
    static func letter(for group: [Int], in groups: [[Int]]) -> String {
        let n = groups.filter { $0.count > 1 }.firstIndex(of: group) ?? 0
        return String(UnicodeScalar(UInt8(65 + n % 26)))
    }
}

/// "Lower A" over "⏱ 12:41 · Home garage".
struct WorkoutTitle: View {
    @Environment(AppModel.self) private var model
    let workout: WorkoutDraft

    var body: some View {
        VStack(spacing: 1) {
            Text(workout.name).font(.headline).foregroundStyle(Palette.text).lineLimit(1)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                HStack(spacing: 4) {
                    Image(systemName: "stopwatch").imageScale(.small)
                    Text(Duration.seconds(max(0, ctx.date.timeIntervalSince(workout.startedAt))).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                    if let g = model.gyms.first(where: { $0.id == workout.gymId }) { Text("· \(g.name)").lineLimit(1) }
                }
                .font(.caption).foregroundStyle(Palette.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ProgressHeader: View {
    let done: Int
    let total: Int

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(Palette.accent)
                .background(Palette.well, in: Capsule())
                .scaleEffect(x: 1, y: 1.6)
            Text("\(done) of \(total) sets").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Straight sets

struct ExerciseCard: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let current: WorkoutDraft.SetRef?
    @State private var expanded: Bool?
    @State private var timing: Int?

    var body: some View {
        if let item = model.activeWorkout?.items[safe: index] {
            let allDone = !item.sets.isEmpty && item.sets.allSatisfy(\.done)
            if allDone && expanded != true {
                CollapsedCard(title: item.name, summary: item.doneSummary(unit: model.units.load.rawValue)) { expanded = true }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ExerciseHeader(item: item, index: index, collapse: allDone ? { expanded = false } : nil)
                    VStack(spacing: 6) {
                        ForEach(Array(item.sets.enumerated()), id: \.element.id) { j, _ in
                            // Assisted: the help is entered as a positive number and stored negative.
                            SetRow(set: item.assisted == true ? model.assistedBinding(item: index, set: j) : model.binding(item: index, set: j),
                                   label: "\(j + 1)", measure: item.measure(of: item.sets[j]),
                                   unit: item.assisted == true ? "\(model.units.load.rawValue) help"
                                       : item.measure == .bodyweight ? "+\(model.units.load.rawValue)" : model.units.load.rawValue,
                                   implement: item.implement,
                                   isCurrent: current == .init(item: index, set: j),
                                   canHold: item.canHold == true,
                                   onHold: { on in model.setHold(on, item: index, set: j) },
                                   onTime: { timing = j }, onRemove: { model.removeSet(item: index, set: j) }) { done in
                                model.toggled(item: index, set: j, done: done)
                            }
                        }
                    }
                    Button("Add set") { model.addSet(item: index) }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .card(padding: 14)
                .sheet(isPresented: .init(get: { timing != nil }, set: { if !$0 { timing = nil } })) {
                    if let j = timing { HoldTimerSheet(item: index, set: j) }
                }
            }
        }
    }
}

struct ExerciseHeader: View {
    @Environment(AppModel.self) private var model
    let item: WorkoutDraft.Item
    let index: Int
    var collapse: (() -> Void)?
    @State private var swapping = false
    @State private var confirmRemove = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.title3.bold()).foregroundStyle(Palette.text)
                // "Last" for the mode the next open set is in (reps or holds).
                let open = item.sets.first { !$0.done } ?? item.sets.last
                if let last = open.flatMap({ item.last(for: $0) }) ?? (open?.hold == true ? nil : item.lastTime) {
                    Text("\(open?.hold == true ? "Last hold" : "Last") · \(last)").font(.footnote).foregroundStyle(Palette.secondary)
                }
                if let original = item.substitutedFor {
                    Label("Swapped in for \(Catalog.shared.exercise(original)?.name ?? original)", systemImage: "arrow.left.arrow.right")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                if let cue = item.cue { Text(cue).font(.footnote).foregroundStyle(Palette.secondary) }
                if item.calibrate {
                    Label("New exercise: start light and work up to the target effort.", systemImage: "scope")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            .padding(.leading, 2)
            Spacer(minLength: 0)
            Menu {
                if item.hasOpenSets {
                    Button { swapping = true } label: { Label("Swap exercise", systemImage: "arrow.left.arrow.right") }
                }
                if item.canHold == true, item.hasOpenSets {
                    let toHold = item.sets.first { !$0.done }?.hold != true
                    Button { model.setRemainingHold(toHold, item: index) } label: {
                        Label(toHold ? "Switch remaining sets to holds" : "Switch remaining sets to reps", systemImage: "arrow.left.arrow.right.circle")
                    }
                }
                // Two of the same machine here: which one this exercise is on.
                if let choices = model.machineChoices(for: item.exerciseId) {
                    let setup = model.setup(for: item.exerciseId)
                    Picker(selection: Binding(get: { setup.machine ?? 0 }, set: { n in
                        var new = setup
                        new.machine = n == 0 ? nil : n
                        new.updatedAt = .now
                        model.saveSetup(new)
                    })) {
                        ForEach(choices.labels.indices, id: \.self) { Text(choices.labels[$0]).tag($0) }
                    } label: { Label("Which \(GymArea.name(choices.id).lowercased())", systemImage: "square.stack.3d.up") }
                    .pickerStyle(.menu)
                }
                if let collapse { Button(action: collapse) { Label("Collapse", systemImage: "chevron.up") } }
                Divider()
                // Logged sets go with it, so that asks first.
                Button(role: .destructive) {
                    if item.sets.contains(where: \.done) { confirmRemove = true } else { model.removeExercise(index) }
                } label: { Label("Remove exercise", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("\(item.name) options")
        }
        .sheet(isPresented: $swapping) { SwapSheet(index: index) }
        .confirmationDialog("Remove \(item.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            let n = item.sets.filter(\.done).count
            Button("Remove it and its \(n) logged set\(n == 1 ? "" : "s")", role: .destructive) { model.removeExercise(index) }
        } message: {
            Text("The sets you've logged for it won't be saved with this workout.")
        }
        .onAppear { if DebugFlags.bool("OpenWeightsSwap"), index == 0 { swapping = true } }
    }
}

/// A finished exercise, folded to one line. Tap to open it again.
struct CollapsedCard: View {
    let title: String
    let summary: String
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark").font(.subheadline.weight(.heavy)).foregroundStyle(Palette.onAccent)
                    .frame(width: 32, height: 32).background(Palette.accent, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(Palette.text)
                    Text(summary).font(.footnote).monospacedDigit().foregroundStyle(Palette.secondary)
                }
                Spacer()
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
            }
            .card(padding: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the sets")
    }
}

// MARK: One set

struct SetRow: View {
    @Binding var set: WorkoutDraft.PlannedSet
    let label: String
    let measure: Measure
    let unit: String
    var implement: LoadResolver.Implement?
    var isCurrent = false
    /// The exercise can switch sets between reps and a hold.
    var canHold = false
    var onHold: (Bool) -> Void = { _ in }
    var onTime: () -> Void = {}
    /// Swipe the row of fields to remove the set (the swipe covers just that row, so the
    /// Remove button is the row's height and lines up with it).
    var onRemove: (() -> Void)? = nil
    var onToggle: (Bool) -> Void = { _ in }
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 52

    var plates: String? {
        guard measure == .loadReps, let load = set.load, let implement,
              let p = LoadResolver.platesPerSide(load: load, implement: implement) else { return nil }
        return p.isEmpty ? "Empty bar" : p.map { TrainingMath.number($0) }.joined(separator: " + ") + " per side"
    }

    var target: String {
        var parts: [String] = []
        if let k = set.kind, k != "working" { parts.append(k.capitalized) }
        if set.hold == true {
            parts.append("Hold" + ((set.targetTimeS ?? set.timeS).map { " · target \(Duration.seconds($0).formatted(.time(pattern: .minuteSecond)))" } ?? ""))
        } else {
            if let r = set.targetReps { parts.append("\(r.label) reps") }
            if let t = set.targetTimeS, measure.isTimed { parts.append("\(t) s") }
        }
        if let rpe = set.targetRpe { parts.append("RPE \(TrainingMath.number(rpe))") }
        // The suggested load is already in the field; say so only once it's been changed.
        if let l = set.suggestedLoad, set.load != l {
            let m = implement?.marked
            parts.append("suggested \(TrainingMath.number(m.map { $0.onStack(l) } ?? l)) \(m?.unit ?? unit)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !target.isEmpty {
                Text(target).font(.caption).foregroundStyle(Palette.secondary).padding(.leading, 40)
            }
            HStack(spacing: 8) {
                Text(label).font(.subheadline.weight(.heavy)).monospacedDigit()
                    .foregroundStyle(set.done ? Palette.accentText : Palette.secondary)
                    .frame(width: 32)
                if measure.hasLoad {
                    // A kg stack in a pound gym takes the number on the stack.
                    if let m = implement?.marked {
                        NumberWell(unit: m.unit, value: Binding(get: { set.load.map { m.onStack($0) } },
                                                                set: { set.load = $0.map { ($0 * m.factor * 1000).rounded() / 1000 } }),
                                   done: set.done, height: height)
                    } else {
                        NumberWell(unit: unit, value: $set.load, done: set.done, height: height)
                    }
                }
                if measure.isTimed {
                    NumberWell(unit: "sec", value: Binding(get: { set.timeS.map(Double.init) }, set: { set.timeS = $0.map { Int($0) } }),
                               done: set.done, height: height, decimals: false)
                } else if measure == .loadDistance {
                    NumberWell(unit: "m", value: $set.distanceM, done: set.done, height: height)
                } else {
                    NumberWell(unit: "reps", value: Binding(get: { set.reps.map(Double.init) }, set: { set.reps = $0.map { Int($0) } }),
                               done: set.done, height: height, decimals: false)
                }
                RPEMenu(rpe: $set.rpe, height: height)
                DoneButton(done: set.done, height: height) {
                    let done = !set.done
                    if done { set.fillFromTarget() }
                    set.done = done
                    onToggle(done)
                }
                .accessibilityLabel("Set \(label) done")
            }
            .removableSet(name: "set \(label)", remove: onRemove)
            // The red lane ends at the row's own edge, not past the card.
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if isCurrent, let plates {
                Label(plates, systemImage: "circle.grid.2x1").font(.footnote).monospacedDigit()
                    .foregroundStyle(Palette.secondary).padding(.leading, 40)
            }
            // Reps or hold: only on the current set, and never once it's done (untick first).
            if canHold, isCurrent, !set.done {
                HStack(spacing: 8) {
                    if set.hold == true {
                        Button(action: onTime) { Label("Time it", systemImage: "play.fill") }
                            .buttonStyle(CaptionButtonStyle())
                    }
                    Button { onHold(set.hold != true) } label: {
                        Label(set.hold == true ? "Reps" : "Hold", systemImage: "arrow.left.arrow.right")
                    }
                    .buttonStyle(CaptionButtonStyle())
                    .accessibilityLabel(set.hold == true ? "Switch set \(label) to reps" : "Switch set \(label) to a hold")
                }
                .padding(.leading, 40)
            }
        }
        .accessibilityAction(named: set.hold == true ? "Switch to reps" : "Switch to a hold") {
            if canHold, !set.done { onHold(set.hold != true) }
        }
        .padding(.vertical, 8).padding(.horizontal, 6)
        .background(isCurrent ? Palette.raised : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
            if isCurrent { Capsule().fill(Palette.accent).frame(width: 4).padding(.vertical, 10) }
        }
    }
}

/// A number field. Tapping it starts a fresh entry: the old value shows faintly until you
/// type, and comes back if you leave without typing. It edits its own text while focused, so
/// "1." survives on the way to "1.23", and the value follows on every keystroke (#1, #25).
struct NumberWell: View {
    let unit: String
    @Binding var value: Double?
    var done = false
    var height: CGFloat = 52
    var decimals = true
    /// A small label in the top corner, for a field whose unit alone doesn't say what it is ("Incline").
    var caption: String? = nil
    @State private var text = ""
    @FocusState private var focused: Bool

    var entry: NumberEntry { NumberEntry(decimals: decimals) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            TextField("", text: $text, prompt: Text(focused ? (entry.format(value).isEmpty ? "–" : entry.format(value)) : "–")
                .foregroundStyle(Palette.tertiary))
                .focused($focused)
                .keyboardType(decimals ? .decimalPad : .numberPad)
                .onAppear { text = entry.format(value) }
                .onChange(of: text) { _, typed in
                    let clean = entry.sanitize(typed)
                    if clean != typed { text = clean; return }
                    // Emptied while typing: keep the old value (leaving puts it back on screen).
                    if focused, !clean.isEmpty, entry.parse(clean) != value { value = entry.parse(clean) }
                }
                // Changes from elsewhere (a swap, a suggested load, cleared after Log) show at once,
                // even while the keyboard is still up.
                .onChange(of: value) { _, new in
                    if !focused { text = entry.format(new) }
                    else if entry.parse(text) != new { text = new == nil ? "" : entry.format(new) }
                }
                .onChange(of: focused) { _, isFocused in
                    // Typing replaces the whole entry, never adds to it (#25).
                    text = isFocused ? "" : entry.format(value)
                }
                .multilineTextAlignment(.trailing)
                .font(.title3.weight(.bold)).monospacedDigit()
                .foregroundStyle(Palette.text)
                .minimumScaleFactor(0.6)
            Text(unit).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: height)
        .overlay(alignment: .topLeading) {
            if let caption {
                Text(caption).font(.caption2.weight(.semibold)).foregroundStyle(Palette.secondary)
                    .padding(.leading, 10).padding(.top, 5).accessibilityHidden(true)
            }
        }
        .background(done ? Color.clear : Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if !done { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(caption.map { "\($0), \(unit == "%" ? "percent" : unit)" } ?? unit)
    }
}

struct RPEMenu: View {
    @Binding var rpe: Double?
    var height: CGFloat = 52
    var values: [Double] = [6, 6.5, 7, 7.5, 8, 8.5, 9, 9.5, 10]

    var body: some View {
        Menu {
            Button("No RPE") { rpe = nil }
            ForEach(values, id: \.self) { v in Button("RPE \(TrainingMath.number(v))") { rpe = v } }
        } label: {
            VStack(spacing: 0) {
                Text("RPE").font(.caption2.weight(.bold)).foregroundStyle(Palette.tertiary)
                Text(rpe.map { TrainingMath.number($0) } ?? "–").font(.subheadline.weight(.bold)).monospacedDigit()
                    .foregroundStyle(Palette.text)
            }
            .frame(width: 48, height: height)
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke) } // 3:1 (#16)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("RPE \(rpe.map { TrainingMath.number($0) } ?? "not set")")
    }
}

struct DoneButton: View {
    let done: Bool
    var height: CGFloat = 52
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "checkmark").font(.title3.weight(.heavy))
                .foregroundStyle(done ? Palette.onDone : Palette.secondary)
                .frame(width: 58, height: height)
                .background(done ? Palette.done : Palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    if !done { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.stroke) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .medium), trigger: done)
        .accessibilityAddTraits(done ? .isSelected : [])
    }
}

// MARK: Supersets and circuits

/// A superset or circuit: one card, exercises labeled A1, A2…, sets interleaved by round.
struct GroupCard: View {
    @Environment(AppModel.self) private var model
    let indices: [Int]
    let letter: String
    let current: WorkoutDraft.SetRef?
    @State private var swapIndex: Int?

    var body: some View {
        if let w = model.activeWorkout, let first = w.items[safe: indices[0]] {
            let rounds = indices.map { w.items[safe: $0]?.sets.count ?? 0 }.max() ?? 0
            let roundsDone = (0..<rounds).filter { r in indices.allSatisfy { w.items[safe: $0]?.sets[safe: r].map { $0.done || $0.standIn == true } ?? true } }.count
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(first.groupKind == "circuit" ? "CIRCUIT \(letter)" : "SUPERSET \(letter)")
                        .font(.caption.weight(.bold)).tracking(0.6).foregroundStyle(Palette.text)
                        .padding(.horizontal, 10).padding(.vertical, 4).background(Palette.well, in: Capsule())
                    Text(roundCaption(done: roundsDone, total: rounds, item: first))
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                    if let item = w.items[safe: i] {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(letter)\(n + 1)").font(.subheadline.weight(.heavy)).foregroundStyle(Palette.accentText).frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.headline).foregroundStyle(Palette.text)
                                if let last = item.lastTime { Text("Last · \(last)").font(.caption).foregroundStyle(Palette.secondary) }
                                if let cue = item.cue { Text(cue).font(.caption).foregroundStyle(Palette.secondary) }
                                if item.calibrate {
                                    Text("New exercise: start light and work up to the target effort.").font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if item.hasOpenSets {
                                Menu {
                                    Button { swapIndex = i } label: { Label("Swap exercise", systemImage: "arrow.left.arrow.right") }
                                } label: {
                                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.secondary)
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .accessibilityLabel("\(item.name) options")
                            }
                        }
                    }
                }
                ForEach(0..<rounds, id: \.self) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        GroupHeading("Round \(r + 1)", inset: false)
                        ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                            if let item = w.items[safe: i], r < item.sets.count, item.sets[r].standIn != true {
                                SetRow(set: model.binding(item: i, set: r), label: "\(letter)\(n + 1)", measure: item.measure,
                                       unit: model.units.load.rawValue, implement: item.implement,
                                       isCurrent: current == .init(item: i, set: r), onRemove: { model.removeSet(item: i, set: r) }) { done in
                                    model.toggled(item: i, set: r, done: done)
                                }
                            }
                        }
                    }
                }
                Button("Add round") { for i in indices { model.addSet(item: i) } }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .card(padding: 14)
            .sheet(isPresented: .init(get: { swapIndex != nil }, set: { if !$0 { swapIndex = nil } })) {
                if let i = swapIndex { SwapSheet(index: i) }
            }
        }
    }

    func roundCaption(done: Int, total: Int, item: WorkoutDraft.Item) -> String {
        let round = done >= total ? "All \(total) rounds done" : "Round \(done + 1) of \(total)"
        guard let rest = item.roundRestS ?? item.restS, rest > 0 else { return round }
        return "\(round) · \(rest) s rest after each round"
    }
}

// MARK: Cardio

struct CardioCard: View {
    @Environment(AppModel.self) private var model
    let index: Int
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 52

    var body: some View {
        if let c = model.activeWorkout?.cardio[safe: index] {
            let binding = Binding(get: { model.activeWorkout?.cardio[safe: index] ?? c },
                                  set: { model.activeWorkout?.cardio[index] = $0 })
            let unit = CardioUnits.unit(c.modality, model.units)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: CardioSection.symbol(c.modality)).font(.title3).foregroundStyle(Palette.accentText)
                    let canTreadmill = WorkoutDraft.CardioItem.treadmillModalities.contains(c.modality)
                    let canIndoor = canTreadmill || c.modality == "bike"
                    Text(CardioSection.label(c.modality) + (c.indoor == true && !canIndoor ? " · indoor" : ""))
                        .font(.title3.bold()).foregroundStyle(Palette.text)
                    if canIndoor {
                        Spacer(minLength: 4)
                        TreadmillChip(indoor: binding.indoor, indoorWord: canTreadmill ? "Treadmill" : "Indoor")
                    }
                }
                if let plan = c.plan { Text(plan).font(.subheadline).foregroundStyle(Palette.secondary) }
                // No heart rate: nobody knows it mid-workout (#10). Incline on a treadmill (#11).
                HStack(spacing: 8) {
                    NumberWell(unit: "min", value: binding.minutes, done: c.done, height: height)
                    if let unit { NumberWell(unit: unit.label, value: binding.distance, done: c.done, height: height) }
                    if c.onTreadmill {
                        NumberWell(unit: "%", value: binding.incline, done: c.done, height: height,
                                   caption: c.inclineVaries == true ? "Avg incline" : "Incline")
                    }
                    if let name = c.resistanceName {
                        NumberWell(unit: "", value: binding.resistance, done: c.done, height: height, caption: name)
                    }
                }
                if c.modality == "climb" { ClimbRoutesEditor(index: index) }
                HStack(spacing: 8) {
                    RPEMenu(rpe: binding.rpe, height: height, values: Array(stride(from: 1.0, through: 10, by: 1)))
                    Spacer()
                    DoneButton(done: c.done, height: height) { binding.wrappedValue.done.toggle() }
                        .accessibilityLabel("\(CardioSection.label(c.modality)) done")
                }
            }
            .card(padding: 14)
        }
    }
}

/// Where a walk, run or hike happens: on a treadmill (it has an incline) or outdoors.
struct TreadmillChip: View {
    @Binding var indoor: Bool?
    /// "Treadmill" for walks, runs and hikes; "Indoor" for a bike.
    var indoorWord = "Treadmill"

    var body: some View {
        Menu {
            Picker("Where", selection: Binding(get: { indoor == true }, set: { indoor = $0 })) {
                Text(indoorWord).tag(true)
                Text("Outdoor").tag(false)
            }
        } label: {
            HStack(spacing: 4) {
                Text(indoor == true ? indoorWord : "Outdoor")
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .overlay { Capsule().strokeBorder(Palette.stroke) }
        }
        .accessibilityLabel("Where: \(indoor == true ? indoorWord.lowercased() : "outdoor")")
    }
}

enum CardioSection {
    static let modalities = ["run", "walk", "bike", "row", "swim", "elliptical", "stair", "ski_erg", "jump_rope", "hike", "climb", "other"]
    static func label(_ m: String) -> String {
        ["ski_erg": "Ski Erg", "jump_rope": "Jump Rope", "stair": "Stair Climber", "climb": "Climbing"][m] ?? m.capitalized
    }
    static func symbol(_ m: String) -> String {
        ["run": "figure.run", "walk": "figure.walk", "bike": "figure.outdoor.cycle", "row": "figure.rower",
         "swim": "figure.pool.swim", "elliptical": "figure.elliptical", "stair": "figure.stair.stepper",
         "ski_erg": "figure.skiing.crosscountry", "jump_rope": "figure.jumprope", "hike": "figure.hiking",
         "climb": "figure.climbing"][m] ?? "heart"
    }
}

// MARK: Rest timer

/// Counts down to the end of the rest period; buzzes once when it's over.
struct RestTimerBar: View {
    @Environment(AppModel.self) private var model
    let endsAt: Date
    let next: String?
    /// Tapping the clock and its words: back to guided mode.
    var toGuided: (() -> Void)? = nil
    @State private var buzzed = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(endsAt.timeIntervalSince(context.date).rounded(.up)))
            let total = max(1, model.restTotal ?? Double(left))
            HStack(spacing: 14) {
              Button { toGuided?() } label: {
               HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Palette.well, lineWidth: 6)
                    Circle().trim(from: 0, to: CGFloat(Double(left) / total))
                        .stroke(Palette.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: left)
                    if left == 0 { Image(systemName: "bell.fill").foregroundStyle(Palette.accentText) }
                }
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(left == 0 ? "Rest's up" : String(format: "%d:%02d", left / 60, left % 60))
                        .font(.title.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(next.map { "Next: \($0)" } ?? "Rest").font(.footnote).foregroundStyle(Palette.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
               }
               .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(toGuided == nil)
              .accessibilityLabel(left == 0 ? "Rest is over" : "Rest, \(left) seconds left")
              .accessibilityHint(toGuided == nil ? "" : "Back to guided")
                Button("+15s") { model.extendRest(by: 15) }
                    .buttonStyle(.glass).controlSize(.large)
                Button(left == 0 ? "Done" : "Skip") { model.endRest() }
                    .buttonStyle(.glass).controlSize(.large)
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 12).padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .onChange(of: left == 0) { _, over in
                if over && !buzzed { buzzed = true; UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
        .onChange(of: endsAt) { _, _ in buzzed = false }
    }
}

// MARK: Finish

struct FinishSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workout: WorkoutDraft
    @State private var rpe: Int?
    @State private var confirmDiscard = false

    /// One label per value: no two share a word.
    static let feel = [1: "Very easy", 2: "Easy", 3: "Moderate", 4: "Somewhat hard", 5: "Hard", 6: "Harder",
                       7: "Very hard", 8: "Very, very hard", 9: "Near max", 10: "Max effort"]

    var body: some View {
        let nothingDone = workout.doneCount == 0
        NavigationStack {
            // Not a scroll view: a tap on a number is never taken for a scroll.
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workout.name).font(.title2.weight(.heavy)).foregroundStyle(Palette.text).lineLimit(2)
                    Text("\(max(1, Int(Date.now.timeIntervalSince(workout.startedAt) / 60))) min · \(workout.doneSetCount) of \(workout.plannedSetCount) sets")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                EffortPicker(rpe: $rpe)
                if nothingDone {
                    Text("Tick at least one set to save this workout, or discard it.")
                        .font(.footnote).foregroundStyle(Palette.warning)
                }
                Spacer(minLength: 0)
                Button("Save") { if let rpe { dismiss(); model.finishWorkout(rpe: Double(rpe)) } }
                    .buttonStyle(PrimaryButtonStyle(height: 68))
                    .disabled(nothingDone || rpe == nil)
            }
            .padding(20)
            .screenBackground()
            .navigationTitle("Finish workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(role: .destructive) { confirmDiscard = true } label: { Label("Discard workout", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Options")
                }
            }
            .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard workout", role: .destructive) { dismiss(); model.discardWorkout() }
            } message: { Text("Nothing from it is saved.") }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(false)
    }
}

/// How hard the whole workout was, 1–10: nothing chosen until a number is tapped (Save waits),
/// then the number big with its word. Plain buttons in a fixed grid, nothing that scrolls.
struct EffortPicker: View {
    @Binding var rpe: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How hard was it?").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(rpe.map(String.init) ?? "–").font(.stamped(44)).monospacedDigit()
                    .foregroundStyle(rpe == nil ? Palette.tertiary : Palette.text)
                if let rpe { Text(FinishSheet.feel[rpe] ?? "").font(.headline).foregroundStyle(Palette.text) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rpe.map { "Effort \($0), \(FinishSheet.feel[$0] ?? "")" } ?? "Effort not chosen")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(1...10, id: \.self) { v in
                    let on = rpe == v
                    Button { rpe = v } label: {
                        Text("\(v)").font(.title3.weight(.bold)).monospacedDigit()
                            .foregroundStyle(on ? Palette.onAccent : Palette.text)
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(on ? Palette.accent : Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(v), \(FinishSheet.feel[v] ?? "")")
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .sensoryFeedback(.selection, trigger: on)
                }
            }
        }
    }
}

// MARK: Picker

/// Adding an exercise: the muscle groups first (Back, Chest, Shoulders, Arms, Legs, Core),
/// each opening its exercises. Searching here searches every exercise; inside a group, that
/// group. Only what this gym's equipment can do.
struct ExercisePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gymId: String?
    let pick: (String) -> Void
    @State private var query = ""
    @State private var available: [Catalog.Exercise] = []

    struct Group: Hashable { let name: String; let ids: [String] }

    /// Each group with its exercises; one can sit in two (a deadlift: Back and Legs).
    var groups: [Group] {
        var out = ProgressStats.groups.map { g in
            Group(name: g.name, ids: available.filter { !g.muscles.isDisjoint(with: $0.primary_muscles) }.map(\.id))
        }
        let grouped = Set(out.flatMap(\.ids))
        out.append(Group(name: "Other", ids: available.filter { !grouped.contains($0.id) }.map(\.id)))
        return out.filter { !$0.ids.isEmpty }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    ForEach(groups, id: \.self) { g in
                        NavigationLink(value: g) {
                            HStack {
                                Text(g.name).font(.headline).foregroundStyle(Palette.text)
                                Spacer()
                                Text("\(g.ids.count)").monospacedDigit().foregroundStyle(Palette.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                } else {
                    ExerciseRows(exercises: Self.search(available, query), pick: pick)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search all exercises")
            .navigationDestination(for: Group.self) { g in
                ExerciseGroupList(title: g.name, exercises: available.filter { g.ids.contains($0.id) }, pick: pick)
            }
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: gymId) {
                let gym = model.gyms.first { $0.id == gymId }
                let owned = Catalog.shared.owned(gym?.items ?? [])
                available = Catalog.shared.exercises
                    .filter { Catalog.shared.canDo(equipment: $0.equipment, alternatives: $0.equipment_alternatives, owned: owned) }
                    .sorted { ($0.staple ? 0 : 1, $0.name) < ($1.staple ? 0 : 1, $1.name) }
            }
        }
    }

    /// By name or alias, the usual ones first.
    static func search(_ list: [Catalog.Exercise], _ query: String) -> [Catalog.Exercise] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.lowercased().contains(q) || $0.aliases.contains { $0.contains(q) } }
    }
}

/// One muscle group's exercises: the usual ones, then the rest; searchable within the group.
struct ExerciseGroupList: View {
    let title: String
    let exercises: [Catalog.Exercise]
    let pick: (String) -> Void
    @State private var query = ""

    var body: some View {
        List {
            if query.isEmpty {
                let common = exercises.filter(\.staple)
                if !common.isEmpty { Section("Common") { ExerciseRows(exercises: common, pick: pick) } }
                Section(common.isEmpty ? "" : "More") { ExerciseRows(exercises: exercises.filter { !$0.staple }, pick: pick) }
            } else {
                ExerciseRows(exercises: ExercisePicker.search(exercises, query), pick: pick)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(title.lowercased())")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ExerciseRows: View {
    let exercises: [Catalog.Exercise]
    let pick: (String) -> Void

    var body: some View {
        ForEach(exercises, id: \.id) { ex in
            Button { pick(ex.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ex.name).foregroundStyle(Palette.text)
                    Text(ex.primary_muscles.joined(separator: ", ").replacingOccurrences(of: "_", with: " "))
                        .font(.caption).foregroundStyle(Palette.secondary)
                }
                .frame(minHeight: 44, alignment: .leading)
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}


/// "WARM-UP · OPTIONAL" above the warm-up round, "WORKOUT" when the main part follows it.
struct RoundHeader: View {
    let phase: String?
    let first: Bool

    var body: some View {
        if let title = phase.map({ $0 == "warmup" ? "Warm-up · optional" : "Cool-down · optional" }) ?? (first ? nil : "Workout") {
            GroupHeading(title, inset: false).padding(.top, first ? 0 : 6)
        }
    }
}

extension WorkoutDraft {
    func phase(of unit: Unit) -> String? {
        switch unit {
        case .group(let g): items[g[0]].phase
        case .cardio(let k): cardio[k].phase
        }
    }
}


/// A small outlined capsule on a set's caption line (Time it, ⇄ Hold), 44 pt tall.
struct CaptionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .overlay { Capsule().strokeBorder(Palette.stroke) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// "Time it": counts a hold for one set in the list view, then logs the seconds held.
struct HoldTimerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Int
    let set: Int
    @State private var started: Date?

    var body: some View {
        let s = model.activeWorkout?.items[safe: item]?.sets[safe: set]
        let target = Double(s?.targetTimeS ?? s?.timeS ?? 30)
        NavigationStack {
            VStack(spacing: 24) {
                Text(model.activeWorkout?.items[safe: item]?.name ?? "").font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                    .multilineTextAlignment(.center)
                TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                    let held = started.map { ctx.date.timeIntervalSince($0) } ?? 0
                    VStack(spacing: 6) {
                        Text(Duration.seconds(Int(held)).formatted(.time(pattern: .minuteSecond)))
                            .font(.system(size: 72, weight: .heavy)).monospacedDigit().foregroundStyle(Palette.text)
                        Text("target \(Duration.seconds(Int(target)).formatted(.time(pattern: .minuteSecond)))")
                            .font(.subheadline).foregroundStyle(held >= target ? Palette.accentText : Palette.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                if let started {
                    Button {
                        let held = max(1, Int(Date.now.timeIntervalSince(started).rounded()))
                        model.logHold(seconds: held, item: item, set: set)
                        dismiss()
                    } label: { Label("Done", systemImage: "checkmark").font(.title3.weight(.heavy)) }
                        .buttonStyle(PrimaryButtonStyle(height: 72))
                } else {
                    Button { started = .now } label: { Label("Start", systemImage: "play.fill").font(.title3.weight(.heavy)) }
                        .buttonStyle(PrimaryButtonStyle(height: 72))
                }
            }
            .padding(24)
            .screenBackground()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(started != nil)
    }
}

extension View {
    /// Swipe a set away (iOS 27: rows in the workout's scroll view). Earlier systems: long-press.
    @ViewBuilder func removableSet(name: String, remove: (() -> Void)?) -> some View {
        if let remove {
            if #available(iOS 27, *) {
                // Words, no icon: it sits centred in the row's 52 pt.
                swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Remove", role: .destructive, action: remove)
                }
                .accessibilityAction(named: "Remove \(name)", remove)
            } else {
                contextMenu { Button(role: .destructive, action: remove) { Label("Remove \(name)", systemImage: "trash") } }
            }
        } else {
            self
        }
    }

    @ViewBuilder func setSwipeContainer() -> some View {
        if #available(iOS 27, *) { swipeActionsContainer() } else { self }
    }
}
