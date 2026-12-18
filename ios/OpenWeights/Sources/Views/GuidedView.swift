import AVFoundation
import OpenWeightsKit
import SwiftUI

/// Guided mode: one step at a time, with the clock, cues and voice doing the watching.
struct GuidedView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(CueSettings.sounds) private var sounds = true
    @AppStorage(CueSettings.voice) private var voice = false
    @AppStorage(CueSettings.haptics) private var haptics = true
    @State private var confirmEnd = false
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let w = model.activeWorkout, let g = w.guide {
                header(w)
                stepScroller {
                    switch (g.phase, w.guideStep) {
                    case let (.set, .set(i, j)?): SetStepView(item: i, set: j)
                    case (.rest, _): RestStepView()
                    case (.done, _) where g.isWrappingUp: RestStepView()
                    case let (.ready, .set(i, j)?), let (.hold, .set(i, j)?): ClockStepView(item: i, set: j)
                    case let (.ready, .cardio(k)?), let (.interval, .cardio(k)?): IntervalStepView(index: k)
                    case let (.cardio, .cardio(k)?): CardioStepView(index: k)
                    default: GuideDoneView(finish: finish)
                    }
                }
                .disabled(g.isPaused && !model.adjustingStep)
            } else {
                // Only for an instant: with no opening words on screen, start the guide now, so
                // the screen can never stay on this circle (it did after the intro on a phone).
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: model.intro == nil) { if model.intro == nil { model.enterGuide() } }
            }
        }
        .background { RubberFloor().ignoresSafeArea() }
        .overlay {
            if let c = model.flash { c.opacity(0.25).ignoresSafeArea().allowsHitTesting(false).transition(.opacity) }
        }
        // Paused: a system sheet at half height, which iOS draws as Liquid Glass.
        // Swiping it away resumes.
        .sheet(isPresented: Binding(
            get: { model.activeWorkout?.guide?.isPaused == true && !confirmEnd && !model.adjustingStep },
            set: { shown in if !shown && !confirmEnd && !model.adjustingStep && model.activeWorkout?.guide?.isPaused == true {
                model.guide { w, now in w.resumeGuide(now: now); return [] } } })) {
            pauseSheet.presentationDetents([.medium])
        }
        // After the opening words (#20), so a timed first step doesn't count down under them.
        .task(id: model.intro == nil) { if model.intro == nil { model.enterGuide() } }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .confirmationDialog("Finish now?", isPresented: $confirmEnd, titleVisibility: .visible) {
            let done = model.activeWorkout?.doneSetCount ?? 0
            Button(done > 0 ? "Finish and save \(done) \(done == 1 ? "set" : "sets")" : "Finish") { finish() }
            Button("Discard workout", role: .destructive) { model.discardWorkout() }
        } message: {
            if let w = model.activeWorkout { Text("\(w.doneSetCount) of \(w.plannedSetCount) sets done. The rest stay unlogged.") }
        }
    }

    @Environment(\.dynamicTypeSize) private var type

    /// The step fills the screen. At the largest text sizes each step scrolls its content
    /// and keeps its buttons pinned (StepLayout).
    func stepScroller<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        // Held to the screen's width: anything too wide is cut at the right edge instead of
        // pushing the whole step sideways off both edges.
        let built = content()
        return GeometryReader { geo in
            built.padding(.horizontal, 20)
                .frame(width: geo.size.width, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        }
    }

    // MARK: Header

    /// Controls float in Liquid Glass over solid content: minimize on the left, where you are
    /// in the middle (tap it for all lifts), sound and pause on the right.
    func header(_ w: WorkoutDraft) -> some View {
        let (n, total) = w.exercisePosition(of: w.guideStep)
        let finished = w.guide?.phase == .done
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button { model.workoutOpen = false } label: { Image(systemName: "chevron.down").frame(width: 24, height: 30) }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel("Minimize workout")
                Button { model.showingList = true } label: {
                    HStack(spacing: 10) {
                        HStack(spacing: 3) {
                            Text(finished ? "All done" : "\(n) of \(total)").font(.footnote.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(Palette.text).fixedSize()
                        HStack(spacing: 3) {
                            ForEach(1...max(total, 1), id: \.self) { k in
                                Capsule()
                                    .fill(finished || k < n ? Palette.accent : k == n ? Palette.text : Palette.chartMark)
                                    .frame(height: 5)
                            }
                        }
                    }
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityLabel(finished ? "All done" : "Exercise \(n) of \(total)")
                .accessibilityHint("Shows all exercises")
                // Once it's done nothing is timed: no sound or pause to offer.
                if !finished {
                HStack(spacing: 0) {
                    Menu {
                        Toggle(isOn: $sounds) { Label("Sounds", systemImage: "speaker.wave.2") }
                        Toggle(isOn: $voice) { Label("Voice", systemImage: "waveform") }
                        Toggle(isOn: $haptics) { Label("Haptics", systemImage: "iphone.radiowaves.left.and.right") }
                    } label: {
                        Image(systemName: voice ? "speaker.wave.3.fill" : sounds ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .foregroundStyle(Palette.text)
                            .frame(width: 44, height: 46)
                    }
                    .accessibilityLabel("Sound, voice and haptics")
                    Button { model.guide { w, now in w.pauseGuide(now: now); return [] } } label: {
                        Image(systemName: "pause.fill").foregroundStyle(Palette.text).frame(width: 44, height: 46)
                    }
                    .accessibilityLabel("Pause")
                }
                .padding(.horizontal, 2)
                .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 14)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // bar controls stay one row
    }

    // MARK: Paused

    var pauseSheet: some View {
        let g = model.activeWorkout?.guide
        return VStack(alignment: .leading, spacing: 10) {
            Text("Paused").font(.title.weight(.heavy)).foregroundStyle(Palette.text)
            Text(g?.pausedLeft.map { "\(Duration.seconds(Int($0.rounded())).formatted(.time(pattern: .minuteSecond))) left on the clock. Paused time isn't counted." }
                 ?? "Your place is kept. Nothing is timed on a set.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
                .padding(.bottom, 6)
            Button { model.guide { w, now in w.resumeGuide(now: now); return [] } } label: { Label("Resume", systemImage: "play.fill") }
                .buttonStyle(PrimaryButtonStyle(height: 64))
            Button { model.showingList = true } label: { Text("All sets").frame(maxWidth: .infinity) }
                .buttonStyle(.glass).controlSize(.extraLarge)
            Button { confirmEnd = true } label: { Text("Finish early").frame(maxWidth: .infinity) }
                .buttonStyle(.glass).controlSize(.extraLarge)
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: A set

struct SetStepView: View {
    @Environment(AppModel.self) private var model
    let item: Int
    let set: Int
    @State private var adjusting = false
    /// The set as it was when Adjust opened: the back arrow puts it back.
    @State private var before: WorkoutDraft.PlannedSet?
    @State private var editingSetup = false

    var body: some View {
        if let w = model.activeWorkout, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let run = w.displayGroups.first { $0.contains(item) } ?? [item]
            let unit = model.units.load.rawValue
            let picture = LoadPicture(implement: it.implement, load: it.assisted == true ? s.load.map(abs) : s.load, unit: unit,
                                      barKind: it.barKind, bodyweight: it.measure == .bodyweight && it.assisted != true, oneDumbbell: it.oneDumbbell)
            StepLayout(spacing: 0) {
                StepStateLine(w.setLabel(item: item, set: set)) {
                    if s.done { Label("Logged", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText) }
                }
                if run.count > 1 { SupersetChain(run: run, current: item, round: set).padding(.top, 4) }
                SetHero(item: it, set: s, unit: unit, hero: w.hero(item: item, set: set), centered: true)
                    .padding(.top, 8)
                // The bar comes in from the screen's edge, so the drawing runs edge to edge.
                EquipmentHero(picture: picture, kg: unit == "kg", unit: unit)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, -20)
                    .padding(.top, 18)
                NameBlock(name: it.name, note: adjusting ? nil : note(it, s, picture, unit: unit))
                    .padding(.top, 16)
                if adjusting {
                    Steppers(item: item, set: set).padding(.top, 16).transition(.opacity)
                } else if it.hasSetup {
                    SetupCard(item: it) { editingSetup = true }.padding(.top, 14)
                }
            } bottom: {
                if adjusting {
                    AdjustButtons(height: 72) {
                        if let before { model.binding(item: item, set: set).wrappedValue = before }
                        adjusting = false
                    } apply: { adjusting = false }
                } else {
                    HStack(spacing: 10) {
                        Button {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.completeStep(now: now) }
                        } label: {
                            Text("Set done").font(.title3.weight(.bold))
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 72))
                        .opacity(model.guideGuarded ? 0.55 : 1)
                        StepOptions(kind: .set, size: 72) { before = s; adjusting = true }
                    }
                }
            }
            .animation(.snappy, value: adjusting)
            .onChange(of: set) { _, _ in adjusting = false }
            .onChange(of: item) { _, _ in adjusting = false }
            .task(id: w.gymId ?? "") { model.loadSetups() }
            .sheet(isPresented: $editingSetup) { SetupSheet(item: it) }
            #if DEBUG
            .task(id: set) { // simulator checks
                try? await Task.sleep(for: .milliseconds(300))
                if UserDefaults.standard.bool(forKey: "OpenWeightsAdjust") { before = s; adjusting = true }
            }
            #endif
        }
    }

    /// One grey line under the name, only what's needed: the counterweight, the sled, the
    /// assistant's cue, a first try at a new exercise.
    func note(_ it: WorkoutDraft.Item, _ s: WorkoutDraft.PlannedSet, _ picture: LoadPicture, unit: String) -> String? {
        var parts: [String] = []
        if it.assisted == true, s.load == nil { parts.append("Pick a counterweight in Adjust: enough help to finish the reps with a couple left.") }
        if case let .plateLoaded(_, sled) = picture.kind {
            parts.append(sled.map { "Includes the \(TrainingMath.number($0)) \(unit) sled." } ?? "Sled not counted. Add its weight in Setup to count it.")
        }
        if let cue = it.cue { parts.append(cue) }
        if it.calibrate { parts.append("New exercise: start light and work up to the target effort.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// The line under the header on every step: what's happening on the left, and an action
/// or a mark on the right when there is one.
struct StepStateLine<Trailing: View>: View {
    let text: String
    let trailing: Trailing

    init(_ text: String, @ViewBuilder trailing: () -> Trailing) {
        self.text = text
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(text).font(.headline).foregroundStyle(Palette.accentText).lineLimit(2)
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
    }
}

extension StepStateLine where Trailing == EmptyView {
    init(_ text: String) { self.init(text) { EmptyView() } }
}

/// Under the big number: a small grey label when it helps, the name in white, what to do
/// in grey, and a quieter note.
struct NameBlock: View {
    var label: String? = nil
    let name: String
    var detail: String? = nil
    var note: String? = nil

    var body: some View {
        VStack(spacing: 4) {
            if let label { Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary) }
            Text(name).font(.title2.weight(.bold)).foregroundStyle(Palette.text).lineLimit(2)
            if let detail, !detail.isEmpty {
                Text(detail).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary).lineLimit(3)
            }
            if let note, !note.isEmpty {
                Text(note).font(.subheadline).foregroundStyle(Palette.secondary).padding(.top, 2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// While Adjust is open: a round back arrow (leave it as it was) and Apply.
struct AdjustButtons: View {
    var height: CGFloat = 72
    let back: () -> Void
    let apply: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "arrow.left").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
                    .frame(width: height, height: height).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Back, without changes")
            Button("Apply", action: apply).buttonStyle(PrimaryButtonStyle(height: height))
        }
    }
}

/// The one Options button on a guided step: a round glass button with a short menu of what's
/// useful mid-set. Everything else is in the list.
struct StepOptions: View {
    enum Kind { case set, hold, cardio, intervals(many: Bool) }
    @Environment(AppModel.self) private var model
    let kind: Kind
    var size: CGFloat = 72
    var adjust: (() -> Void)? = nil
    @State private var swapping: Int?

    init(kind: Kind, size: CGFloat = 72, adjust: (() -> Void)? = nil) {
        self.kind = kind
        self.size = size
        self.adjust = adjust
    }

    /// The exercise on screen, if it can be swapped.
    var swapIndex: Int? {
        guard let w = model.activeWorkout, case .set(let i, _)? = w.guideStep, w.items[safe: i]?.hasOpenSets == true else { return nil }
        return i
    }

    /// "Warm-up" or "Cool-down" while in one of the optional rounds.
    var round: String? { model.activeWorkout.flatMap { $0.roundName(of: $0.guideStep) } }

    var body: some View {
        Menu {
            switch kind {
            case .set:
                if let adjust { Button(action: adjust) { Label("Adjust", systemImage: "slider.horizontal.3") } }
                if let i = swapIndex { Button { swapping = i } label: { Label("Swap exercise", systemImage: "arrow.left.arrow.right") } }
                skip("Skip this set")
            case .hold:
                skip("Skip this set")
            case .cardio:
                skip("Skip this cardio")
            case let .intervals(many):
                if many {
                    Button { guard !model.guideGuarded else { return }; model.nextInterval() } label: { Label("End this interval", systemImage: "forward") }
                }
                Button { model.guide { w, now in w.endIntervals(now: now) } } label: {
                    Label(many ? "End intervals now" : "End now", systemImage: "stop.fill")
                }
                skip("Skip this cardio")
            }
            // Skipping the rest of a warm-up or cool-down: in the menu, never one tap.
            if let round {
                Button { model.guide { w, now in w.skipRound(now: now) } } label: {
                    Label("Skip the \(round.lowercased())", systemImage: "forward.end")
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
                .frame(width: size, height: size).contentShape(Circle())
        }
        .menuOrder(.fixed)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Options")
        .sheet(isPresented: .init(get: { swapping != nil }, set: { if !$0 { swapping = nil } })) {
            if let i = swapping { SwapSheet(index: i) }
        }
    }

    func skip(_ title: String) -> some View {
        Button { model.guide { w, now in w.skipStep(now: now) } } label: { Label(title, systemImage: "forward") }
    }
}

/// A step's layout: content, then its buttons at the bottom. At the largest text sizes the
/// content scrolls and the buttons stay pinned, so "Set done" is never scrolled away.
struct StepLayout<Content: View, Bottom: View>: View {
    var spacing: CGFloat = 12
    /// Scroll the content above the buttons (big text, or more than fits: a superset's questions).
    var scrolls = false
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom
    @Environment(\.dynamicTypeSize) private var type

    init(spacing: CGFloat = 12, scrolls: Bool = false, @ViewBuilder content: () -> Content, @ViewBuilder bottom: () -> Bottom) {
        self.spacing = spacing
        self.scrolls = scrolls
        self.content = content()
        self.bottom = bottom()
    }

    var body: some View {
        if type.isAccessibilitySize || scrolls {
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 12)
            }
            .scrollIndicators(.visible)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) { bottom }
                    .padding(.top, 10)
                    .background { RubberFloor() }
            }
        } else {
            VStack(alignment: .leading, spacing: spacing) {
                content
                Spacer(minLength: 4)
                bottom
            }
        }
    }
}

/// What's saved for this machine at this gym, and a button to change it.
struct SetupCard: View {
    @Environment(AppModel.self) private var model
    let item: WorkoutDraft.Item
    let edit: () -> Void

    var body: some View {
        let s = model.setup(for: item.exerciseId)
        let choices = model.machineChoices(for: item.exerciseId)
        Button(action: edit) {
            VStack(alignment: .leading, spacing: 3) {
                if s.isEmpty, let choices {
                    Label("\(choices.labels[0]), or another", systemImage: "slider.horizontal.3").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.accentText)
                } else if s.isEmpty {
                    Label(item.isCable ? "Save the pulley and attachment" : { if case .plateLoaded? = item.implement { "Save the sled and seat" } else { "Save the seat setting" } }(),
                          systemImage: "slider.horizontal.3").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.accentText)
                } else {
                    if let choices, let m = s.machine, choices.labels.indices.contains(m) {
                        Text(choices.labels[m]).font(.subheadline.weight(.bold))
                    }
                    if let p = s.pulley { Text("Pulley: notch \(p) from the bottom").font(.subheadline.weight(.bold)) }
                    if let a = s.attachment, !a.isEmpty { Text("Attachment: \(a.lowercased())").font(.subheadline) }
                    if let n = s.note, !n.isEmpty { Text(n).font(.subheadline.weight(s.pulley == nil ? .bold : .regular)) }
                    if let kg = s.sledKg { Text("Sled: \(TrainingMath.number(model.units.load(fromKg: kg))) \(model.units.load.rawValue)").font(.subheadline) }
                    Text("Saved for this gym").font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            .foregroundStyle(Palette.text)
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke) }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edits the setup saved for this machine")
    }
}

/// Edit what's saved for a machine at this gym.
struct SetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: WorkoutDraft.Item
    @State private var setup = ExerciseSetup(gymId: "", exerciseId: "")
    @State private var sled: Double?

    var body: some View {
        NavigationStack {
            Form {
                if let choices = model.machineChoices(for: item.exerciseId) {
                    Section {
                        Picker("Machine", selection: Binding(get: { setup.machine ?? 0 }, set: { setup.machine = $0 == 0 ? nil : $0 })) {
                            ForEach(choices.labels.indices, id: \.self) { Text(choices.labels[$0]).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    } header: { Text("Which \(GymArea.name(choices.id).lowercased())") }
                }
                if item.isCable {
                    Section {
                        Stepper(value: Binding(get: { setup.pulley ?? 0 }, set: { setup.pulley = $0 == 0 ? nil : $0 }), in: 0...40) {
                            Text(setup.pulley.map { "Notch \($0)" } ?? "Not set")
                        }
                        Picker("Attachment", selection: Binding(get: { setup.attachment ?? "" }, set: { setup.attachment = $0.isEmpty ? nil : $0 })) {
                            Text("Not set").tag("")
                            ForEach(ExerciseSetup.attachments, id: \.self) { Text($0).tag($0) }
                        }
                    } header: { Text("Pulley") }
                }
                if case .plateLoaded? = item.implement {
                    Section {
                        HStack {
                            Text("Sled")
                            Spacer()
                            NumberWell(unit: model.units.load.rawValue, value: $sled, height: 44).frame(width: 140)
                        }
                    } header: { Text("Plate-loaded machine") } footer: {
                        Text("What the sled or carriage weighs, often printed on the machine. Loads then include it.")
                    }
                }
                Section {
                    TextField("Seat on notch 4, pad at the ankles", text: Binding(get: { setup.note ?? "" }, set: { setup.note = $0.isEmpty ? nil : $0 }), axis: .vertical)
                } header: { Text("Seat and pads") }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        setup.sledKg = sled.flatMap { $0 > 0 ? model.units.kg(fromLoad: $0) : nil }
                        setup.updatedAt = .now
                        model.saveSetup(setup)
                        dismiss()
                    }
                }
            }
            .onAppear {
                setup = model.setup(for: item.exerciseId)
                sled = setup.sledKg.map { model.units.load(fromKg: $0) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The load, stamped big, and what to do with it: "280" over "lb for 5 reps".
struct SetHero: View {
    @Environment(AppModel.self) private var model
    let item: WorkoutDraft.Item
    let set: WorkoutDraft.PlannedSet
    let unit: String
    let hero: (main: String, unit: String?)
    var centered = false
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 104
    @ScaledMetric(relativeTo: .title2) private var mid: CGFloat = 44

    var each: Bool { !item.oneDumbbell && (item.implement.map { if case .dumbbells = $0 { true } else { false } } ?? false) }
    var reps: String { self.set.reps.map(String.init) ?? self.set.targetReps?.label ?? "–" }
    var repWord: String {
        let one = self.set.reps == 1
        guard item.perSide == true else { return one ? "rep" : "reps" }
        return (one ? "rep each " : "reps each ") + item.sideWord
    }

    /// The big number and the words before the reps.
    var parts: (number: String, words: String)? {
        let measure = item.measure(of: self.set)
        if measure == .bodyweight {
            let l = self.set.load ?? 0
            if item.assisted == true {
                return self.set.load == nil ? ("—", "\(unit) of help (set it in Adjust), for") : ("−" + TrainingMath.number(abs(l)), "\(unit) of help, for")
            }
            if l > 0 { return ("+" + TrainingMath.number(l), "\(unit) on a belt, for") }
            return nil
        }
        guard measure == .loadReps, let load = self.set.load else { return nil }
        if case .plateLoaded(nil, _)? = item.implement { return (TrainingMath.number(load), "\(unit) of plates, for") }
        // A kg stack in a pound gym: the number on the stack, in its unit.
        let unit = item.shownUnit(unit)
        return (TrainingMath.number(item.shown(load)), each ? "\(unit) each\(item.perSide == true ? " hand" : ""), for" : "\(unit) for")
    }

    var body: some View {
        Group {
            if let parts {
                VStack(alignment: centered ? .center : .leading, spacing: 0) {
                    Text(parts.number).font(.stamped(min(big, 150))).lineLimit(1).minimumScaleFactor(0.4)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { words(parts.words); repsNumber; repsWord }
                        VStack(alignment: centered ? .center : .leading, spacing: 0) { words(parts.words); HStack(alignment: .firstTextBaseline, spacing: 8) { repsNumber; repsWord } }
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(hero.main).font(.stamped(min(big * 0.77, 120))).lineLimit(1).minimumScaleFactor(0.4)
                    if let u = hero.unit { Text(u == "reps" ? repWord : u).font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    func words(_ t: String) -> some View { Text(t).font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }
    var repsNumber: some View { Text(reps).font(.stamped(mid)) }
    var repsWord: some View { Text(repWord).font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }

    /// What the screen shows, in words: "280 pounds for 5 reps", "40 pounds of help, for 8 reps".
    var spoken: String {
        guard let parts else { return [hero.main, hero.unit].compactMap { $0 }.joined(separator: " ") }
        let u = model.units.load == .kg ? "kilograms" : "pounds"
        let number = parts.number.replacingOccurrences(of: "−", with: "").replacingOccurrences(of: "+", with: "plus ")
        let words = parts.words.replacingOccurrences(of: unit, with: u)
        return "\(number) \(words) \(reps) \(repWord)"
    }
}

/// "A1 Bench press ✓ → A2 Row now"
struct SupersetChain: View {
    @Environment(AppModel.self) private var model
    let run: [Int]
    let current: Int
    let round: Int

    var body: some View {
        if let w = model.activeWorkout {
            let letter = WorkoutView.letter(for: run, in: w.displayGroups)
            ViewThatFits(in: .horizontal) {
                chain(w, letter, names: true)
                chain(w, letter, names: false)
                compact(w, letter) // always fits: never widens the screen
            }
        }
    }

    func chain(_ w: WorkoutDraft, _ letter: String, names: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(run.enumerated()), id: \.element) { n, i in
                let done = w.items[i].sets[safe: round]?.done == true
                let name = names ? " " + (w.items[i].name.split(separator: " ").prefix(2).joined(separator: " ")) : ""
                if n > 0 { Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary) }
                Text("\(letter)\(n + 1)\(name)\(done ? " ✓" : i == current ? " now" : "")")
                    .font(.footnote.weight(.bold)).lineLimit(1)
                    .padding(.horizontal, 10).frame(height: 28)
                    .foregroundStyle(done ? Palette.onDone : i == current ? Palette.text : Palette.secondary)
                    .background(done ? Palette.done : .clear, in: Capsule())
                    .overlay {
                        if !done { Capsule().strokeBorder(i == current ? Palette.accent : Palette.stroke, lineWidth: i == current ? 2 : 1) }
                    }
            }
        }
        .fixedSize()
    }

    /// "A2 now, 1 of 3 done": for supersets too long to draw as a chain.
    func compact(_ w: WorkoutDraft, _ letter: String) -> some View {
        let n = (run.firstIndex(of: current) ?? 0) + 1
        let done = run.filter { w.items[$0].sets[safe: round]?.done == true }.count
        return Text("\(letter)\(n) now, \(done) of \(run.count) done")
            .font(.footnote.weight(.bold)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 10).frame(height: 28)
            .overlay { Capsule().strokeBorder(Palette.accent, lineWidth: 2) }
    }
}

/// − / + for load (to the next load the gym can make) and reps.
struct Steppers: View {
    @Environment(AppModel.self) private var model
    let item: Int
    let set: Int

    var body: some View {
        if let it = model.activeWorkout?.items[safe: item], let s = it.sets[safe: set] {
            let binding = model.binding(item: item, set: set)
            let measure = it.measure(of: s)
            VStack(spacing: 8) {
                if it.assisted == true {
                    row("help", value: "\(TrainingMath.number(abs(s.load ?? 0))) \(model.units.load.rawValue) of help") { up in
                        let step: Double = if case let .stack(st, _)? = it.implement { st } else { model.units.load == .kg ? 2.5 : 5 }
                        let top: Double = if case let .stack(_, m?)? = it.implement { m } else { .infinity }
                        binding.wrappedValue.load = -min(top, max(0, abs(s.load ?? 0) + (up ? step : -step)))
                    }
                } else if measure.hasLoad {
                    row("weight", value: "\(TrainingMath.number(it.shown(s.load ?? 0))) \(it.shownUnit(model.units.load.rawValue))") { up in
                        let next = LoadResolver.nextLoad(after: s.load ?? 0, up: up, implement: it.measure == .bodyweight ? .free(step: model.units.load == .kg ? 2.5 : 5) : it.implement)
                        binding.wrappedValue.load = next
                    }
                }
                if measure == .loadDistance {
                    row("distance", value: "\(TrainingMath.number(s.distanceM ?? 0)) m") { up in
                        binding.wrappedValue.distanceM = max(0, (s.distanceM ?? 0) + (up ? 5 : -5))
                    }
                } else if measure.isTimed {
                    let t = s.targetTimeS ?? s.timeS ?? 30
                    row("time", value: "Hold " + WorkoutDraft.heldWords(t)) { up in
                        binding.wrappedValue.targetTimeS = max(5, t + (up ? 5 : -5))
                    }
                } else {
                    row("reps", value: "\(s.reps ?? 0) reps") { up in binding.wrappedValue.reps = max(0, (s.reps ?? 0) + (up ? 1 : -1)) }
                }
            }
        }
    }

    func row(_ label: String, value: String, change: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 10) {
            Button { change(false) } label: { Image(systemName: "minus").font(.title3.weight(.bold)).frame(width: 64, height: 52) }
                .accessibilityLabel("Less \(label)")
            Text(value).font(.headline).monospacedDigit().frame(maxWidth: .infinity)
            Button { change(true) } label: { Image(systemName: "plus").font(.title3.weight(.bold)).frame(width: 64, height: 52) }
                .accessibilityLabel("More \(label)")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .background {
            HStack {
                RoundedRectangle(cornerRadius: 14).fill(Palette.well).overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.stroke) }.frame(width: 64)
                Spacer()
                RoundedRectangle(cornerRadius: 14).fill(Palette.well).overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.stroke) }.frame(width: 64)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: Rest

struct RestStepView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var editing = false

    // One clock, the only big number; the next set in two quiet lines under it, there to
    // get the equipment ready while you rest. No achievements here: they wait for the end.
    var body: some View {
        if let w = model.activeWorkout, let g = w.guide {
            let asked = g.rate?.count ?? 0
            // Three or more lifts to ask about don't fit above the buttons: the step scrolls.
            StepLayout(spacing: 0, scrolls: asked > 2) {
                topLine(w, title: g.isWrappingUp ? (w.planId != nil ? "Plan done" : "Last set done") : "Rest")
                // After the last set the clock is only the time since it: small, the question leads.
                RestFace(guide: g, size: g.isWrappingUp ? 56 : asked > 1 ? 110 : 150)
                    .padding(.top, 16)
                Spacer(minLength: 24)
                if g.rate != nil { RatingView().padding(.bottom, 28) }
                nextBlock(w)
            } bottom: {
                if g.isWrappingUp { wrapUpButtons() } else { restButtons(w, g) }
            }
        }
    }

    // MARK: Top line

    func topLine(_ w: WorkoutDraft, title: String) -> some View {
        HStack {
            StepStateLine(title) { EmptyView() }
            if case let .set(i, j)? = w.lastLoggedStep, let it = w.items[safe: i] {
                // "Edit set 1" while the same exercise goes on; "Edit last set" once it moves on.
                let same: Bool = { if case let .set(k, _)? = w.guideStep { return k == i }; return false }()
                Button(same ? "Edit set \(j + 1)" : "Edit last set") { editing = true }
                    .buttonStyle(SmallButtonStyle(accent: true))
                    .accessibilityLabel("Edit \(it.name), set \(j + 1)")
                    .sheet(isPresented: $editing) {
                        NavigationStack {
                            VStack(spacing: 16) {
                                Text(w.hero(item: i, set: j).main).font(.stamped(56)).monospacedDigit()
                                Steppers(item: i, set: j)
                                Spacer()
                            }
                            .padding(20)
                            .navigationTitle("Edit \(it.name)")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editing = false } } }
                        }
                        .presentationDetents([.medium])
                    }
            }
        }
        .frame(minHeight: 44)
    }

    // MARK: Next

    /// The exercise's name leads; what you'll do with it follows in grey.
    @ViewBuilder func nextBlock(_ w: WorkoutDraft) -> some View {
        switch w.guideStep {
        case let .set(i, j)? where w.items.indices.contains(i) && w.items[i].sets.indices.contains(j):
            // Where the next set sits in its exercise: "Next · Set 3 of 4, last set".
            next(label: "Next · " + w.setLabel(item: i, set: j), name: w.items[i].name, detail: setDetail(w, i, j))
        case let .cardio(k)? where w.cardio.indices.contains(k):
            next(label: "Next", name: CardioSection.label(w.cardio[k].modality), detail: w.cardio[k].plan)
        default:
            EmptyView()
        }
    }

    func next(label: String, name: String, detail: String?) -> some View {
        NameBlock(label: label, name: name, detail: detail).padding(.bottom, 20)
    }

    /// "Hold 40 s with 10 lb dumbbells"; plates only when the load changes.
    func setDetail(_ w: WorkoutDraft, _ i: Int, _ j: Int) -> String {
        var sameLoad = false
        if case let .set(k, m)? = w.lastLoggedStep, k == i, w.items[k].sets.indices.contains(m) { sameLoad = w.items[k].sets[m].load == w.items[i].sets[j].load }
        // "Warm-up" is already in the label above (setLabel).
        return w.setInWords(item: i, set: j, unit: model.units.load.rawValue, plates: !sameLoad)
    }

    // MARK: Buttons

    /// After the plan's last set: add something, or Finish (on to the rating and Save).
    func wrapUpButtons() -> some View {
        HStack(spacing: 10) {
            Button("Add exercise") { model.showingList = true }
                .buttonStyle(SecondaryButtonStyle(height: 64, emphasized: true))
            Button("Finish") { model.guide(automatic: true) { w, _ in w.finishWrapUp(); return [] } }
                .buttonStyle(PrimaryButtonStyle(height: 64))
        }
    }

    @ViewBuilder func restButtons(_ w: WorkoutDraft, _ g: GuideState) -> some View {
        let timed = g.endsAt != nil || g.pausedLeft != nil
        let label = timed ? startLabel(w) : "Continue"
        if !timed, g.restTarget == nil {
            // No planned rest: nothing to nudge, one button to go on.
            go(label, w)
        } else if type.isAccessibilitySize {
            VStack(spacing: 8) {
                go(label, w)
                HStack(spacing: 8) { minus.frame(maxWidth: .infinity); plus.frame(maxWidth: .infinity) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
        } else {
            HStack(spacing: 8) { minus; go(label, w).layoutPriority(1); plus }
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    func go(_ label: String, _ w: WorkoutDraft) -> some View {
        Button(label) {
            guard !model.guideGuarded else { return }
            model.guide { w, now in w.skipClock(now: now) }
        }
        .buttonStyle(PrimaryButtonStyle(height: 60))
        .accessibilityHint(label == "Continue" ? "Starts the next exercise" : "")
    }

    var minus: some View {
        Button("−15") { model.guide { w, now in w.extendClock(by: -15, now: now); return [] } }
            .buttonStyle(InkOutlineButtonStyle())
            .accessibilityLabel("15 seconds less")
    }

    var plus: some View {
        Button("+15") { model.guide { w, now in w.extendClock(by: 15, now: now); return [] } }
            .buttonStyle(InkOutlineButtonStyle())
            .accessibilityLabel("15 seconds more")
    }

    /// "Start set 2"; in a superset, the partner by its letter: "Start A2".
    func startLabel(_ w: WorkoutDraft) -> String {
        guard case let .set(i, j)? = w.guideStep, case let .set(k, _)? = w.lastLoggedStep else { return "Start" }
        if k == i { return "Start set \(j + 1)" }
        let groups = w.displayGroups
        if let run = groups.first(where: { $0.contains(i) }), run.count > 1, run.contains(k), let pos = run.firstIndex(of: i) {
            return "Start \(WorkoutView.letter(for: run, in: groups))\(pos + 1)"
        }
        return "Start"
    }
}

/// The rest clock, centred: a countdown with its bar; before another exercise, the planned
/// rest counts down and then keeps counting how long you've rested; with no plan, it counts up.
struct RestFace: View {
    let guide: GuideState
    var size: CGFloat = 150

    var body: some View {
        if guide.endsAt == nil, guide.pausedLeft == nil {
            BetweenExercises(since: guide.since, target: guide.restTarget, pausedAt: guide.pausedAt, size: size)
        } else {
            RestClock(endsAt: guide.endsAt, total: guide.total, pausedLeft: guide.pausedLeft, size: size)
        }
    }
}

/// The big number and the bar under it.
struct ClockFace: View {
    let seconds: Int
    var fraction: Double? = nil
    var color: Color = Palette.text
    var barColor: Color = Palette.accent
    var countsDown = true
    let size: CGFloat

    var body: some View {
        VStack(spacing: 18) {
            Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                .font(.stamped(size)).monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.4)
                .contentTransition(.numericText(countsDown: countsDown))
                .frame(maxWidth: .infinity)
            if let fraction {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.well)
                        Capsule().fill(barColor).frame(width: geo.size.width * min(1, max(0, fraction)))
                    }
                }
                .frame(height: 10)
                .padding(.horizontal, 8)
            }
        }
    }
}

/// "How many more could you have done?" after an exercise's last set: none, 1–2, 3+. Named,
/// since the rest screen already shows what's next; a superset asks about each exercise.
struct RatingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let w = model.activeWorkout
        let ids = w?.guide?.rate ?? []
        let names = ids.map { id in w?.items.first { $0.id == id }?.name ?? "" }
        VStack(spacing: 8) {
            Text(ids.count == 1 ? "\(names[0]): how many more could you have done?" : "How many more could you have done?")
                .font(.headline).foregroundStyle(Palette.text).multilineTextAlignment(.center)
            ForEach(Array(ids.enumerated()), id: \.element) { n, id in
                if ids.count > 1 { Text(names[n]).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).padding(.top, n == 0 ? 0 : 4) }
                choices(for: id, current: w?.rating(of: id), name: names[n])
            }
        }
    }

    func choices(for id: UUID, current: RepsLeft?, name: String) -> some View {
        ChoiceButtons(options: RepsLeft.allCases.map { r in
            (["None", "1–2", "3+"][r.rawValue], "\(name): " + ["none left", "one or two left", "three or more left"][r.rawValue], r)
        }, selected: current) { r in
            model.guide { w, _ in w.rate(r, item: id); return [] }
        }
    }
}

/// A row of big outlined choices, the picked one solid cyan; tapping it again clears it.
/// The reps-left question and "How did it feel?" after cardio.
struct ChoiceButtons<Value: Hashable>: View {
    let options: [(label: String, spoken: String, value: Value)]
    let selected: Value?
    let pick: (Value?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.value) { o in
                let on = selected == o.value
                Button { pick(on ? nil : o.value) } label: {
                    Text(o.label).font(.headline)
                        .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(on ? Palette.onAccent : Palette.text)
                        .background(on ? Palette.accent : .clear, in: Capsule())
                        .overlay { if !on { Capsule().strokeBorder(Palette.text, lineWidth: 2) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(o.spoken)
                .accessibilityAddTraits(on ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: on)
            }
        }
    }
}

/// Before another exercise: the plan's rest counts down like any rest, but nothing moves on
/// by itself. Once it's up the screen says so and keeps counting how long you've rested.
/// With no planned rest, just the time since the last set, counting up.
struct BetweenExercises: View {
    let since: Date
    var target: Double? = nil
    var pausedAt: Date? = nil
    var size: CGFloat = 150

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let elapsed = Int(max(0, (pausedAt ?? ctx.date).timeIntervalSince(since)))
            if let target, target > 0 { planned(elapsed: elapsed, target: Int(target.rounded())) } else { open(elapsed: elapsed) }
        }
    }

    @ViewBuilder func planned(elapsed: Int, target: Int) -> some View {
        let left = target - elapsed
        let words = { (s: Int) in Duration.seconds(s).formatted(.units(allowed: [.minutes, .seconds], width: .wide)) }
        VStack(spacing: 14) {
            ClockFace(seconds: left > 0 ? left : elapsed, fraction: left > 0 ? Double(left) / Double(target) : 1,
                      color: left > 0 ? Palette.text : Palette.secondary, barColor: Palette.accent,
                      countsDown: left > 0, size: size)
            if left <= 0 {
                Label("Rested enough", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Palette.accentText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(left > 0 ? "Rest, \(words(left)) left of \(words(target))." : "Rested enough, \(words(elapsed)).")
    }

    func open(elapsed: Int) -> some View {
        ClockFace(seconds: elapsed, color: Palette.secondary, countsDown: false, size: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Resting, \(Duration.seconds(elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .wide))).")
    }
}

struct RestClock: View {
    let endsAt: Date?
    let total: Double?
    let pausedLeft: Double?
    var size: CGFloat = 150
    /// What's counting, for VoiceOver: "Rest", "Get ready", "Hold", "Interval".
    var what = "Rest"
    /// Intervals draw their strip instead.
    var showsBar = true

    var body: some View {
        TimelineView(.countdown(to: endsAt, total: total)) { ctx in
            let left = pausedLeft ?? endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) } ?? 0
            let whole = Int(left.rounded(.up))
            ClockFace(seconds: whole, fraction: showsBar ? total.map { $0 > 0 ? min(1, left / $0) : 0 } ?? 0 : nil, size: size)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(what), \(Duration.seconds(whole).formatted(.units(allowed: [.minutes, .seconds], width: .wide))) left"
                                    + (total.map { " of \(Duration.seconds(Int($0)).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))" } ?? ""))
        }
    }
}

/// A one-side stretch's clock: the side's own countdown (or the switch's), and the side in big
/// words under it, readable from the mat (canvas page "Stretching").
struct StretchSideClock: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            if let p = model.activeWorkout?.stretchSide(now: ctx.date) {
                let whole = Int(p.left.rounded(.up))
                let words = switch p.side { case .first: "Left side"; case .switching: "Switch sides"; case .second: "Right side" }
                VStack(spacing: 18) {
                    ClockFace(seconds: whole, fraction: p.of > 0 ? min(1, p.left / p.of) : 0, size: 150)
                    Text(words).font(.largeTitle.weight(.heavy))
                        .foregroundStyle(p.side == .switching ? Palette.accentText : Palette.text)
                        .frame(maxWidth: .infinity)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(words), \(Duration.seconds(whole).formatted(.units(allowed: [.minutes, .seconds], width: .wide))) left")
            }
        }
    }
}

/// An outlined button (rest ±15, holds): ink edge, 2 pt.
struct InkOutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).monospacedDigit()
            .foregroundStyle(Palette.text)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 14)
            .frame(minHeight: 60)
            .overlay { Capsule().strokeBorder(Palette.text, lineWidth: 2) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: Timed sets

struct ClockStepView: View {
    @Environment(AppModel.self) private var model
    let item: Int
    let set: Int
    @State private var adjusting = false
    @State private var before: WorkoutDraft.PlannedSet?

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let ready = g.phase == .ready
            let unit = model.units.load.rawValue
            let seconds = s.targetTimeS ?? s.timeS ?? 30
            let switchAt = Duration.seconds((seconds + 1) / 2).formatted(.time(pattern: .minuteSecond))
            StepLayout(spacing: 0) {
                StepStateLine(ready ? "Get ready" : it.stretch == true ? "Stretch" : "Hold")
                let picture = LoadPicture(implement: it.implement, load: s.load, unit: unit, barKind: it.barKind,
                                          bodyweight: it.measure == .bodyweight, oneDumbbell: it.oneDumbbell)
                let drawn: Bool = { if case .none = picture.kind { return false }; return true }()
                if !ready, it.twoSides {
                    StretchSideClock().padding(.top, 16)
                } else {
                    RestClock(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, what: ready ? "Get ready" : "Hold")
                        .padding(.top, 16)
                }
                Spacer(minLength: 16)
                // What's in your hands, drawn as on the set screen; the words then needn't say it.
                if drawn {
                    EquipmentHero(picture: picture, kg: unit == "kg", unit: unit)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, -20)
                        .padding(.bottom, 16)
                }
                // A stretch's place is in the pill ("3 of 7"); one hold needs no "Set 1 of 1".
                NameBlock(label: it.stretch == true && it.sets.count == 1 ? nil : w.setLabel(item: item, set: set), name: it.name,
                          detail: ready && it.twoSides ? "\(WorkoutDraft.heldWords(seconds)) each side, left first"
                                : ready ? (drawn ? "Hold " + WorkoutDraft.heldWords(seconds) : w.setInWords(item: item, set: set, unit: unit, plates: false))
                                        : (drawn ? nil : w.gearInWords(item: item, set: set, unit: unit).map { "with " + $0 }),
                          note: adjusting ? nil : [it.perSide == true && !it.twoSides ? "Switch sides at \(switchAt)." : nil, ready ? nil : it.cue].compactMap { $0 }.joined(separator: " "))
                    .padding(.bottom, adjusting ? 0 : 20)
                if adjusting { Steppers(item: item, set: set).padding(.top, 16).padding(.bottom, 12).transition(.opacity) }
            } bottom: {
                if adjusting {
                    AdjustButtons(height: 60) {
                        if let before { model.binding(item: item, set: set).wrappedValue = before }
                        endAdjust()
                    } apply: { endAdjust() }
                } else if ready {
                    HStack(spacing: 8) {
                        Button("+10") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(InkOutlineButtonStyle())
                            .accessibilityLabel("10 seconds more")
                        Button("Start now") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                        StepOptions(kind: .set, size: 60) { startAdjust(s) }
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    // A shorter hold is an edit, made in the list: nothing here ends it early.
                    HStack { Spacer(); StepOptions(kind: .hold, size: 60) }
                }
            }
            .animation(.snappy, value: adjusting)
            .onChange(of: set) { _, _ in if adjusting { endAdjust() } }
            .onDisappear { if adjusting { endAdjust() } }
        }
    }

    /// Adjust before a hold: the get-ready clock waits until Apply or back.
    func startAdjust(_ s: WorkoutDraft.PlannedSet) {
        before = s
        adjusting = true
        model.adjustingStep = true
        model.guide { w, now in w.pauseGuide(now: now); return [] }
    }

    func endAdjust() {
        adjusting = false
        model.guide { w, now in w.resumeGuide(now: now); return [] }
        model.adjustingStep = false
    }
}

extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// Quarter seconds counted back from the clock's end: the number turns over on the
    /// same beat as its pip (the guide ticks on the same quarters).
    static func countdown(to end: Date?, total: Double?) -> PeriodicTimelineSchedule {
        .periodic(from: (end ?? .now).addingTimeInterval(-((total ?? 600).rounded(.up) + 1)), by: 0.25)
    }
}

// MARK: Cardio and done

struct CardioStepView: View {
    @Environment(AppModel.self) private var model
    let index: Int
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 56

    var body: some View {
        if let c = model.activeWorkout?.cardio[safe: index] {
            let binding = Binding(get: { model.activeWorkout?.cardio[safe: index] ?? c }, set: { model.activeWorkout?.cardio[index] = $0 })
            let unit = CardioUnits.unit(c.modality, model.units)
            StepLayout(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    StepStateLine([model.activeWorkout?.roundName(of: .cardio(index)), "Cardio"].compactMap { $0 }.joined(separator: " · "))
                    Label(CardioSection.label(c.modality), systemImage: CardioSection.symbol(c.modality))
                        .font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text)
                    if let plan = c.plan { Text(plan).font(.headline).foregroundStyle(Palette.text.opacity(0.85)) }
                }
                Text(c.intervals == nil ? "Do it, then log what you did."
                     : c.intervals?.count == 1 ? "Time's up. Check the numbers and log it." : "Intervals done. Check the numbers and log it.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                // No heart rate (#10); incline on a treadmill, pre-filled from the plan (#11).
                HStack(spacing: 8) {
                    NumberWell(unit: "min", value: binding.minutes, height: height)
                    if let unit { NumberWell(unit: unit.label, value: binding.distance, height: height) }
                    if c.onTreadmill {
                        NumberWell(unit: "%", value: binding.incline, height: height,
                                   caption: c.inclineVaries == true ? "Avg incline" : "Incline")
                    }
                    if let name = c.resistanceName {
                        NumberWell(unit: "", value: binding.resistance, height: height, caption: name)
                    }
                }
                if c.modality == "climb" { ClimbRoutesEditor(index: index) }
                // Blocks that grow on their own: how it went decides next time's length.
                if c.autoProgress == true {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("How did it feel?").font(.headline).foregroundStyle(Palette.text)
                        ChoiceButtons(options: CardioFeel.allCases.map { f in
                            (["Easy", "About right", "Hard"][f.rawValue], ["easy", "about right", "hard"][f.rawValue], f)
                        }, selected: CardioFeel(rpe: c.rpe)) { f in
                            model.activeWorkout?.cardio[index].rpe = f?.rpe
                        }
                    }
                    .padding(.top, 4)
                }
            } bottom: {
                HStack(spacing: 10) {
                    Button { model.guide { w, now in w.completeStep(now: now) } } label: { Label("Done", systemImage: "checkmark").font(.title3.weight(.heavy)) }
                        .buttonStyle(PrimaryButtonStyle(height: 72))
                    StepOptions(kind: .cardio, size: 72)
                }
            }
        }
    }
}

struct GuideDoneView: View {
    @Environment(AppModel.self) private var model
    let finish: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 30
    @State private var rpe: Int?
    @State private var confirmDiscard = false

    var body: some View {
        if let w = model.activeWorkout {
            let stretch = w.isStretch
            let stats = [(value: "\(minutes(w))", label: "min")] + cells(w)
            StepLayout(spacing: 12) {
                HStack(spacing: 12) {
                    DoneMark(size: 44)
                    // A stretch session: Stretched, no effort question (canvas page "Stretching").
                    Text(stretch ? "Stretched" : "Workout done").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                        .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 12)
                Text([ExerciseName.plain(stretch ? Stretching.shortName(w.name) : w.name), stretch ? nil : model.gyms.first { $0.id == w.gymId }?.name].compactMap { $0 }.joined(separator: ", "))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                // Minutes, the one number every session has, then only what applies: one row.
                HStack(alignment: .top, spacing: 22) {
                    ForEach(stats.prefix(3), id: \.label) { st in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(st.value).font(.stamped(30)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.6)
                            Text(st.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 6)
                if !stretch { EffortPicker(rpe: $rpe).padding(.top, 18) }
            } bottom: {
                Button { model.showingList = true } label: { Label("Add exercise", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(TextActionStyle(font: .body.weight(.semibold)))
                HStack(spacing: 10) {
                    Button("Save") {
                        if stretch { model.finishWorkout(rpe: nil) } else if let rpe { model.finishWorkout(rpe: Double(rpe)) }
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 68))
                    .disabled(!stretch && rpe == nil)
                    Menu {
                        Button(role: .destructive) { confirmDiscard = true } label: { Label("Discard workout", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
                            .frame(width: 68, height: 68).contentShape(Circle())
                    }
                    .menuOrder(.fixed)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Options")
                }
                .confirmationDialog("Discard this workout?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                    Button("Discard workout", role: .destructive) { model.discardWorkout() }
                } message: { Text("Nothing from it is saved.") }
            }
        }
    }

    /// Minutes until the last step ended (not until Save), less any pause.
    func minutes(_ w: WorkoutDraft) -> Int {
        let end = w.guide?.phase == .done ? (w.guide?.since ?? .now) : .now
        return max(1, Int((end.timeIntervalSince(w.startedAt) - (w.pausedSeconds(at: end) ?? 0)) / 60))
    }

    /// Sets and weight moved for strength; distance for cardio (per unit, if they differ).
    func cells(_ w: WorkoutDraft) -> [(value: String, label: String)] {
        var out: [(value: String, label: String)] = []
        if w.isStretch {
            let done = w.items.filter { $0.sets.contains(where: \.done) }.count
            return [(done == w.items.count ? "\(done)" : "\(done) of \(w.items.count)", w.items.count == 1 ? "stretch" : "stretches")]
        }
        if w.plannedSetCount > 0 {
            out.append(("\(w.doneSetCount) of \(w.plannedSetCount)", "sets"))
            let moved = w.weightMoved
            if moved > 0 { out.append((moved.rounded().formatted(.number.precision(.fractionLength(0))), "\(model.units.load.rawValue) moved")) }
        }
        var distances: [(label: String, value: Double)] = []
        for c in w.cardio where c.done {
            guard let d = c.distance, d > 0, let unit = CardioUnits.unit(c.modality, model.units) else { continue }
            if let k = distances.firstIndex(where: { $0.label == unit.label }) { distances[k].value += d } else { distances.append((unit.label, d)) }
        }
        for d in distances {
            let rowed = d.label == "m" && w.cardio.filter { $0.done && ($0.distance ?? 0) > 0 && CardioUnits.unit($0.modality, model.units)?.label == "m" }
                .allSatisfy { $0.modality == "row" }
            out.append(((d.label == "m" || d.label == "yd" ? d.value.rounded().formatted(.number.precision(.fractionLength(0))) : d.value.formatted(.number.precision(.fractionLength(0...1)))),
                        rowed ? "m rowed" : d.label))
        }
        return out
    }
}

// MARK: Cardio intervals

struct IntervalStepView: View {
    @Environment(AppModel.self) private var model
    let index: Int

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let c = w.cardio[safe: index], let list = c.intervals {
            let ready = g.phase == .ready
            let many = list.count > 1
            let n = g.interval ?? 0
            let shown = ready ? list.first : list[safe: n]
            let modality = CardioSection.label(c.modality)
            StepLayout(spacing: 0) {
                StepStateLine(state(w, list: list, ready: ready, n: n))
                RestClock(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, what: ready ? "Get ready" : "Interval", showsBar: !many)
                    .padding(.top, 16)
                if many {
                    // The strip is the bar: where you are in the whole block.
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        IntervalStrip(intervals: list, current: ready ? -1 : n,
                                      toGo: toGo(list, current: ready ? 0 : n, left: g.pausedLeft ?? g.endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) }, ready: ready))
                    }
                    .padding(.top, 18).padding(.horizontal, 8)
                }
                Spacer(minLength: 24)
                // What you're doing now leads; what comes next is one quiet line.
                NameBlock(label: ready && many ? "First" : nil,
                          name: many ? (shown?.label ?? modality) : modality,
                          detail: shown?.targetText ?? (many ? nil : shown?.label),
                          note: many && !ready ? list[safe: n + 1].map { "Next: \($0.label) · " + Duration.seconds($0.seconds).formatted(.time(pattern: .minuteSecond)) } : nil)
                    .padding(.bottom, 20)
            } bottom: {
                if ready {
                    HStack(spacing: 8) {
                        Button("+10") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(InkOutlineButtonStyle())
                            .accessibilityLabel("10 seconds more")
                        Button("Start now") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                        StepOptions(kind: .intervals(many: many), size: 60)
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    HStack { Spacer(); StepOptions(kind: .intervals(many: many), size: 60) }
                }
            }
        }
    }

    /// "Get ready", "Interval 2 of 10", "Cardio", with the round in front in a warm-up.
    func state(_ w: WorkoutDraft, list: [CardioInterval], ready: Bool, n: Int) -> String {
        let main = ready ? "Get ready" : list.count > 1 ? "Interval \(n + 1) of \(list.count)" : "Cardio"
        return [w.roundName(of: .cardio(index)), main].compactMap { $0 }.joined(separator: " · ")
    }

    /// Seconds left in the whole block: what's left of this interval and all after it.
    func toGo(_ list: [CardioInterval], current n: Int, left: Double?, ready: Bool) -> Int {
        let later = list.dropFirst(n + 1).reduce(0) { $0 + $1.seconds }
        return ready ? list.reduce(0) { $0 + $1.seconds } : later + Int((left ?? 0).rounded(.up))
    }
}

/// Every interval as a block, width by time: done ones grey, the current one solid, the rest
/// outlined; hard ones taller (#7). VoiceOver hears where you are and what's left.
struct IntervalStrip: View {
    let intervals: [CardioInterval]
    let current: Int
    var toGo: Int = 0

    var body: some View {
        GeometryReader { geo in
            let total = Double(intervals.reduce(0) { $0 + $1.seconds })
            let gaps = CGFloat(max(0, intervals.count - 1)) * 3
            HStack(spacing: 3) {
                ForEach(Array(intervals.enumerated()), id: \.offset) { k, it in
                    let w = max(4, (geo.size.width - gaps) * CGFloat(Double(it.seconds) / max(total, 1)))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(k < current ? Palette.accent : k == current ? Palette.text : Color.clear)
                        .overlay { if k > current { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.stroke, lineWidth: 1.5) } }
                        .frame(width: w, height: it.kind == "work" ? 28 : 18)
                        .frame(height: 28, alignment: .bottom)
                }
            }
        }
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current < 0 ? "\(intervals.count) intervals" : "Interval \(current + 1) of \(intervals.count), \(intervals[safe: current]?.label ?? "")")
        .accessibilityValue("\(toGo / 60) minutes \(toGo % 60) seconds to go")
    }
}
