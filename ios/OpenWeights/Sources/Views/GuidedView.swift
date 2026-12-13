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
                    case let (.ready, .set(i, j)?), let (.hold, .set(i, j)?): ClockStepView(item: i, set: j)
                    case let (.ready, .cardio(k)?), let (.interval, .cardio(k)?): IntervalStepView(index: k)
                    case let (.cardio, .cardio(k)?): CardioStepView(index: k)
                    default: GuideDoneView(finish: finish)
                    }
                }
                .disabled(g.isPaused)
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
            get: { model.activeWorkout?.guide?.isPaused == true && !confirmEnd },
            set: { shown in if !shown && !confirmEnd && model.activeWorkout?.guide?.isPaused == true {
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
                            Text(finished ? "All done" : "Lift \(n) of \(total)").font(.footnote.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(Palette.text).fixedSize()
                        HStack(spacing: 3) {
                            ForEach(1...max(total, 1), id: \.self) { k in
                                Capsule()
                                    .fill(finished || k < n ? Palette.text : k == n ? Palette.accent : Palette.chartMark)
                                    .frame(height: 5)
                            }
                        }
                    }
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityLabel(finished ? "All done" : "Lift \(n) of \(total)")
                .accessibilityHint("Shows all lifts")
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
                    .disabled(finished)
                }
                .padding(.horizontal, 2)
                .glassEffect(.regular.interactive(), in: .capsule)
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
            Button { confirmEnd = true } label: { Text("Finish early…").frame(maxWidth: .infinity) }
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
    @State private var editingSetup = false

    var body: some View {
        if let w = model.activeWorkout, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let run = w.displayGroups.first { $0.contains(item) } ?? [item]
            let unit = model.units.load.rawValue
            let picture = LoadPicture(implement: it.implement, load: it.assisted == true ? s.load.map(abs) : s.load, unit: unit,
                                      barKind: it.barKind, bodyweight: it.measure == .bodyweight && it.assisted != true, oneDumbbell: it.oneDumbbell)
            StepLayout(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TapeTag(w.setLabel(item: item, set: set))
                    Text(it.name).font(.headline).foregroundStyle(Palette.text).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                if run.count > 1 { SupersetChain(run: run, current: item, round: set) }
                SetHero(item: it, set: s, unit: unit, hero: w.hero(item: item, set: set))
                if adjusting {
                    Steppers(item: item, set: set).transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        EquipmentHero(picture: picture, kg: unit == "kg", unit: unit)
                            .frame(maxWidth: .infinity, alignment: .center)
                        if let words = picture.words {
                            switch picture.kind {
                            case .barbell, .plateLoaded:
                                Text(words).font(.title2.weight(.bold)).monospacedDigit().foregroundStyle(Palette.text)
                            default: EmptyView()
                            }
                        }
                        if case let .plateLoaded(_, sled) = picture.kind {
                            Text(sled == nil ? "Sled not counted. Add its weight in Setup to count it."
                                 : "Includes the \(TrainingMath.number(sled!)) \(unit) sled.")
                                .font(.subheadline).foregroundStyle(Palette.secondary)
                        }
                        if it.assisted == true {
                            Text(s.load == nil ? "Pick a counterweight in Adjust: enough help to finish the reps with a couple left."
                                 : "Set the counterweight to \(TrainingMath.number(abs(s.load ?? 0))). More help is easier; less help is progress.")
                                .font(.subheadline.weight(.medium)).foregroundStyle(Palette.text)
                        }
                        if it.hasSetup { SetupCard(item: it) { editingSetup = true } }
                    }
                    .frame(maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if s.done { Label("Logged. Set done again to update it.", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.done) }
                    if let last = it.lastTime { Text("Last time: \(last)").foregroundStyle(Palette.secondary).lineLimit(1) }
                    if let cue = it.cue { Text(cue).foregroundStyle(Palette.secondary) }
                    if it.calibrate { Text("New exercise: start light and work up to the target effort.").foregroundStyle(Palette.secondary) }
                }
                .font(.subheadline)
            } bottom: {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let rested: String? = w.guide?.lastLoggedAt.flatMap { since in
                        w.guide?.lastLogged != w.guide?.current
                            ? "Rested \(Duration.seconds(max(0, ctx.date.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))." : nil
                    }
                    let line = [rested, w.restAfterLine(item: item, set: set).map { $0 + "." }]
                        .compactMap { $0 }.joined(separator: " ")
                    if !line.isEmpty {
                        Text(line).font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary).frame(maxWidth: .infinity)
                    }
                }
                Button {
                    guard !model.guideGuarded else { return }
                    model.guide { w, now in w.completeStep(now: now) }
                } label: {
                    Text(adjusting ? "Save and set done" : "Set done").font(.title3.weight(.bold))
                }
                .buttonStyle(PrimaryButtonStyle(height: 72))
                .opacity(model.guideGuarded ? 0.55 : 1)
                StepFooter(adjusting: $adjusting)
            }
            .animation(.snappy, value: adjusting)
            .onChange(of: set) { _, _ in adjusting = false }
            .onChange(of: item) { _, _ in adjusting = false }
            .task(id: w.gymId ?? "") { model.loadSetups() }
            .sheet(isPresented: $editingSetup) { SetupSheet(item: it) }
        }
    }
}

/// A step's layout: content, then its buttons at the bottom. At the largest text sizes the
/// content scrolls and the buttons stay pinned, so "Set done" is never scrolled away.
struct StepLayout<Content: View, Bottom: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom
    @Environment(\.dynamicTypeSize) private var type

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content, @ViewBuilder bottom: () -> Bottom) {
        self.spacing = spacing
        self.content = content()
        self.bottom = bottom()
    }

    var body: some View {
        if type.isAccessibilitySize {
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
        Button(action: edit) {
            VStack(alignment: .leading, spacing: 3) {
                if s.isEmpty {
                    Label(item.isCable ? "Save the pulley and attachment" : { if case .plateLoaded? = item.implement { "Save the sled and seat" } else { "Save the seat setting" } }(),
                          systemImage: "slider.horizontal.3").font(.subheadline.weight(.semibold))
                } else {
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
                if item.isCable {
                    Section {
                        Stepper(value: Binding(get: { setup.pulley ?? 0 }, set: { setup.pulley = $0 == 0 ? nil : $0 }), in: 0...40) {
                            Text(setup.pulley.map { "Notch \($0)" } ?? "Not set")
                        }
                        Picker("Attachment", selection: Binding(get: { setup.attachment ?? "" }, set: { setup.attachment = $0.isEmpty ? nil : $0 })) {
                            Text("Not set").tag("")
                            ForEach(ExerciseSetup.attachments, id: \.self) { Text($0).tag($0) }
                        }
                    } header: { Text("Pulley") } footer: { Text("Count notches from the bottom.") }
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
        return (TrainingMath.number(load), each ? "\(unit) each\(item.perSide == true ? " hand" : ""), for" : "\(unit) for")
    }

    var body: some View {
        Group {
            if let parts {
                VStack(alignment: .leading, spacing: 0) {
                    Text(parts.number).font(.stamped(min(big, 150))).lineLimit(1).minimumScaleFactor(0.4)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { words(parts.words); repsNumber; repsWord }
                        VStack(alignment: .leading, spacing: 0) { words(parts.words); HStack(alignment: .firstTextBaseline, spacing: 8) { repsNumber; repsWord } }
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    row("weight", value: "\(TrainingMath.number(s.load ?? 0)) \(model.units.load.rawValue)") { up in
                        let next = LoadResolver.nextLoad(after: s.load ?? 0, up: up, implement: it.measure == .bodyweight ? .free(step: model.units.load == .kg ? 2.5 : 5) : it.implement)
                        binding.wrappedValue.load = next
                    }
                }
                if measure == .loadDistance {
                    row("distance", value: "\(TrainingMath.number(s.distanceM ?? 0)) m") { up in
                        binding.wrappedValue.distanceM = max(0, (s.distanceM ?? 0) + (up ? 5 : -5))
                    }
                } else if !measure.isTimed {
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

struct StepFooter: View {
    enum Options { case set, cardio, intervals(many: Bool), none }
    @Environment(AppModel.self) private var model
    var options: Options = .set
    /// The set screen's Adjust toggle; nil where there's nothing to adjust.
    var adjusting: Binding<Bool>? = nil
    @State private var swapping: Int?

    init(options: Options = .set, adjusting: Binding<Bool>? = nil) {
        self.options = options
        self.adjusting = adjusting
    }

    /// The exercise of the step on screen (or coming up, during a rest), if it can be swapped.
    var swapIndex: Int? {
        guard let w = model.activeWorkout, case .set(let i, _)? = w.guideStep, w.items[safe: i]?.hasOpenSets == true else { return nil }
        return i
    }

    /// Sets of the exercise on screen still to do (this one included).
    var setsLeftHere: Int? {
        guard let w = model.activeWorkout, case .set(let i, _)? = w.guideStep, let item = w.items[safe: i] else { return nil }
        return item.sets.indices.filter { w.isPending(.set(item: i, set: $0)) }.count
    }

    /// The set on screen, if it can switch to a hold.
    var holdable: (Int, Int)? {
        guard let w = model.activeWorkout, case let .set(i, j)? = w.guideStep, w.guide?.phase == .set,
              w.items[safe: i]?.canHold == true, w.items[i].sets[safe: j]?.hold != true else { return nil }
        return (i, j)
    }

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Group {
            if type.isAccessibilitySize {
                // Big text: two rows, so nothing truncates and Swap or skip… stays.
                VStack(spacing: 8) {
                    HStack(spacing: 0) {
                        previous
                        if adjusting != nil { divider; middle }
                    }
                    .padding(.horizontal, 8)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    if hasRight {
                        right.padding(.horizontal, 8).glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.6)
            } else {
                HStack(spacing: 0) {
                    previous
                    divider
                    if adjusting != nil { middle; divider }
                    right
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Palette.text)
        .buttonStyle(.plain)
        .sheet(isPresented: .init(get: { swapping != nil }, set: { if !$0 { swapping = nil } })) {
            if let i = swapping { SwapSheet(index: i) }
        }
    }

    var previous: some View {
        Button { model.guide { w, now in w.previousStep(now: now) } } label: {
            Label("Previous", systemImage: "chevron.left").labelStyle(.titleAndIcon).frame(maxWidth: .infinity, minHeight: 52)
        }
        .disabled((model.activeWorkout?.guideIndex ?? 0) == 0)
    }

    @ViewBuilder var middle: some View {
        if let adjusting {
            Button(adjusting.wrappedValue ? "Done" : "Adjust") { adjusting.wrappedValue.toggle() }
                .frame(maxWidth: .infinity, minHeight: 52)
        }
    }

    var hasRight: Bool {
        if case .none = options { return round != nil }
        return true
    }

    @ViewBuilder var right: some View {
        switch options {
        case .set: setMenu
        case .cardio: cardioMenu
        case let .intervals(many): intervalsMenu(many: many)
        case .none:
            if round != nil { roundOnlyMenu } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
    }

    var divider: some View { Rectangle().fill(Palette.hairline).frame(width: 1, height: 22) }

    /// "Warm-up" or "Cool-down" while in one of the optional rounds.
    var round: String? { model.activeWorkout.flatMap { $0.roundName(of: $0.guideStep) } }

    /// Warm-up and cool-down are optional, but skipping the rest of one is never a single
    /// tap: it sits in the skip menu, after skipping just this step.
    @ViewBuilder var roundSection: some View {
        if let round {
            Section {
                Button { model.guide { w, now in w.skipRound(now: now) } } label: {
                    Label("Skip the rest of the \(round.lowercased())", systemImage: "forward.end")
                    Text("Goes straight to the \(round == "Warm-up" ? "workout" : "end")")
                }
            }
        }
    }

    var roundOnlyMenu: some View {
        Menu { roundSection } label: { Text("Skip…").frame(maxWidth: .infinity, minHeight: 52) }
            .menuOrder(.fixed)
            .foregroundStyle(Palette.text)
            .accessibilityLabel("Skip")
            .accessibilityHint("Opens options")
    }

    var setMenu: some View {
        let canSwap = swapIndex != nil || holdable != nil
        return Menu {
            Section {
                Button { model.guide { w, now in w.skipStep(now: now) } } label: {
                    Label("Skip this set", systemImage: "forward")
                    Text("Not logged; counts as skipped")
                }
                if let n = setsLeftHere, n > 1 {
                    Button { model.guide { w, now in w.skipExercise(now: now) } } label: {
                        Label("Skip this exercise", systemImage: "forward.end")
                        Text("Its \(n) sets left aren't logged")
                    }
                }
            }
            roundSection
            if let i = swapIndex {
                Button { swapping = i } label: { Label("Swap exercise…", systemImage: "arrow.left.arrow.right") }
            }
            if let (i, j) = holdable {
                Button { model.setHold(true, item: i, set: j) } label: { Label("Do a hold instead", systemImage: "timer") }
            }
        } label: {
            Text(canSwap ? "Swap or skip…" : "Skip…").frame(maxWidth: .infinity, minHeight: 52)
        }
        .menuOrder(.fixed)
        .foregroundStyle(Palette.text)
        .accessibilityLabel(canSwap ? "Swap or skip" : "Skip")
        .accessibilityHint("Opens options")
    }

    /// Running intervals: ending this one, ending them all, or skipping the cardio, all a
    /// menu away (skipping is never one tap).
    func intervalsMenu(many: Bool) -> some View {
        Menu {
            if many {
                Section {
                    Button { guard !model.guideGuarded else { return }; model.nextInterval() } label: {
                        Label("End this interval", systemImage: "forward")
                        Text("Starts the next one")
                    }
                }
            }
            Section {
                Button { model.guide { w, now in w.endIntervals(now: now) } } label: {
                    Label(many ? "End intervals now" : "End now", systemImage: "stop.fill")
                    Text("Keeps the time done")
                }
            }
            Section {
                Button { model.guide { w, now in w.skipStep(now: now) } } label: {
                    Label("Skip this cardio", systemImage: "xmark")
                    Text("Logs nothing, moves on")
                }
            }
            roundSection
        } label: { Text("Skip…").frame(maxWidth: .infinity, minHeight: 52) }
            .menuOrder(.fixed)
            .foregroundStyle(Palette.text)
            .accessibilityLabel("Skip or end")
            .accessibilityHint("Opens options")
    }

    var cardioMenu: some View {
        Menu {
            Button { model.guide { w, now in w.skipStep(now: now) } } label: {
                Label("Skip this cardio", systemImage: "forward")
                Text("Logs nothing, moves on")
            }
            roundSection
        } label: {
            Text("Skip…").frame(maxWidth: .infinity, minHeight: 52)
        }
        .menuOrder(.fixed)
        .foregroundStyle(Palette.text)
        .accessibilityLabel("Skip")
        .accessibilityHint("Opens options")
    }
}

// MARK: Rest

struct RestStepView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false
    /// The set just logged beats every earlier one of the exercise (estimated 1RM).
    @State private var best = false

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, type.isAccessibilitySize {
            // Largest text: no glass over the next set; the rest scrolls, its buttons stay pinned.
            StepLayout(spacing: 14) { panelContent(w, g) } bottom: { restButtons(w) }
                .task(id: w.guide?.lastLogged.map { "\($0)" } ?? "") { best = isBest(w) }
        } else if let w = model.activeWorkout, let g = w.guide {
            ZStack(alignment: .bottom) {
                // Behind the glass: the set that comes next, as it will look.
                if case let .set(i, j)? = w.guideStep, let it = w.items[safe: i], let s = it.sets[safe: j] {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            TapeTag(w.setLabel(item: i, set: j))
                            Text(it.name).font(.headline).foregroundStyle(Palette.text).lineLimit(1)
                        }
                        SetHero(item: it, set: s, unit: model.units.load.rawValue, hero: w.hero(item: i, set: j))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityHidden(true)
                }
                panel(w, g)
            }
            .task(id: w.guide?.lastLogged.map { "\($0)" } ?? "") { best = isBest(w) }
        }
    }

    func panel(_ w: WorkoutDraft, _ g: GuideState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            panelContent(w, g)
            restButtons(w)
        }
        .padding(20)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
        .padding(.bottom, 4)
    }

    @ViewBuilder func restButtons(_ w: WorkoutDraft) -> some View {
        if w.guide?.endsAt == nil, w.guide?.pausedLeft == nil {
            // Another exercise next: no clock to nudge, one button to go on.
            Button("Continue") {
                guard !model.guideGuarded else { return }
                model.guide { w, now in w.skipClock(now: now) }
            }
            .buttonStyle(PrimaryButtonStyle(height: 60))
            .accessibilityHint("Starts the next exercise")
        } else if type.isAccessibilitySize {
            // Big text: Start on its own row, the clock buttons under it.
            VStack(spacing: 8) {
                Button(startLabel(w)) {
                    guard !model.guideGuarded else { return }
                    model.guide { w, now in w.skipClock(now: now) }
                }
                .buttonStyle(PrimaryButtonStyle(height: 60))
                HStack(spacing: 8) { minus; plus }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
        } else {
            restRow(w)
        }
    }

    var minus: some View {
        Button("−15 s") { model.guide { w, now in w.extendClock(by: -15, now: now); return [] } }
            .buttonStyle(InkOutlineButtonStyle()).frame(maxWidth: .infinity)
            .accessibilityLabel("15 seconds less")
    }

    var plus: some View {
        Button("+15 s") { model.guide { w, now in w.extendClock(by: 15, now: now); return [] } }
            .buttonStyle(InkOutlineButtonStyle()).frame(maxWidth: .infinity)
            .accessibilityLabel("15 seconds more")
    }

    func restRow(_ w: WorkoutDraft) -> some View {
        HStack(spacing: 8) {
            Button("−15 s") { model.guide { w, now in w.extendClock(by: -15, now: now); return [] } }
                .buttonStyle(InkOutlineButtonStyle())
                .accessibilityLabel("15 seconds less")
            Button("+15 s") { model.guide { w, now in w.extendClock(by: 15, now: now); return [] } }
                .buttonStyle(InkOutlineButtonStyle())
                .accessibilityLabel("15 seconds more")
            Button(startLabel(w)) {
                guard !model.guideGuarded else { return }
                model.guide { w, now in w.skipClock(now: now) }
            }
            .buttonStyle(PrimaryButtonStyle(height: 60))
            .layoutPriority(1)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }

    @ViewBuilder func panelContent(_ w: WorkoutDraft, _ g: GuideState) -> some View {
            if g.endsAt == nil, g.pausedLeft == nil { BetweenExercises(since: g.since, target: g.restTarget, pausedAt: g.pausedAt) }
            else { RestClock(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft) }
            if case let .set(i, j)? = w.lastLoggedStep {
                HStack(spacing: 10) {
                    if best { TapeTag("Best", .best) }
                    (Text(best ? "" : "Logged ").foregroundStyle(Palette.secondary) + Text("\(w.items[i].name) \(w.hero(item: i, set: j).main)").bold())
                        .font(.subheadline).foregroundStyle(Palette.text).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Edit") { editing = true }
                        .font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .overlay { Capsule().strokeBorder(Palette.text, lineWidth: 1.5) }
                }
                .accessibilityElement(children: .combine)
                .sheet(isPresented: $editing) {
                    NavigationStack {
                        VStack(spacing: 16) {
                            Text(w.hero(item: i, set: j).main).font(.stamped(56)).monospacedDigit()
                            Steppers(item: i, set: j)
                            Spacer()
                        }
                        .padding(20)
                        .navigationTitle("Edit \(w.items[i].name)")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { editing = false } } }
                    }
                    .presentationDetents([.medium])
                }
            }
            if g.rate != nil { RatingView() }
            Divider().overlay(Palette.hairline)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next: \(nextKind(w))").font(.headline).foregroundStyle(Palette.text)
                    if let detail = nextDetail(w) { Text(detail).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.text) }
                }
                Spacer(minLength: 8)
                if case let .set(i, j)? = w.guideStep, let s = w.items[i].sets[safe: j] {
                    EquipmentThumb(picture: LoadPicture(implement: w.items[i].implement, load: w.items[i].assisted == true ? s.load.map(abs) : s.load,
                                                        unit: model.units.load.rawValue, barKind: w.items[i].barKind,
                                                        bodyweight: w.items[i].measure == .bodyweight && w.items[i].assisted != true,
                                                        oneDumbbell: w.items[i].oneDumbbell),
                                   kg: model.units.load == .kg)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
    }

    func startLabel(_ w: WorkoutDraft) -> String {
        guard case let .set(i, j)? = w.guideStep, case let .set(k, _)? = w.lastLoggedStep, k == i else { return "Start now" }
        return "Start set \(j + 1) now"
    }

    func isBest(_ w: WorkoutDraft) -> Bool {
        guard case let .set(i, j)? = w.lastLoggedStep, let it = w.items[safe: i], let s = it.sets[safe: j],
              it.measure(of: s) == .loadReps, let load = s.load, let reps = s.reps, reps > 0,
              let mine = TrainingMath.e1rm(load: load, reps: reps, rpe: s.rpe) else { return false }
        let earlier = it.sets.enumerated().filter { $0.offset != j && $0.element.done }.compactMap { _, x -> Double? in
            guard let l = x.load, let r = x.reps, r > 0 else { return nil }
            return TrainingMath.e1rm(load: l, reps: r, rpe: nil)
        }
        guard earlier.allSatisfy({ mine > $0 + 0.01 }) else { return false }
        let toKg = model.units.load == .kg ? 1.0 : 0.45359237
        guard let history = try? model.workouts.bestE1rmKg(it.exerciseId) else { return false } // never done before: no record to beat
        return mine * toKg > history + 0.01
    }

    func nextKind(_ w: WorkoutDraft) -> String {
        guard case let .set(i, j)? = w.guideStep else { return nextTitle(w) }
        guard case let .set(k, _)? = w.lastLoggedStep else { return w.items[i].name }
        if k == i { return "set \(j + 1), same \(sameWord(w.items[i]))" }
        let sameGroup = w.displayGroups.first { $0.contains(i) }?.contains(k) == true
        return sameGroup ? "\(w.items[i].name), next round" : w.items[i].name
    }

    func nextTitle(_ w: WorkoutDraft) -> String {
        switch w.guideStep {
        case let .set(i, _)?: return w.items[i].name
        case let .cardio(k)?: return CardioSection.label(w.cardio[k].modality)
        case nil: return "Finish"
        }
    }

    func sameWord(_ it: WorkoutDraft.Item) -> String {
        switch it.implement {
        case .barbell?: "bar"
        case .dumbbells?: "dumbbells"
        case .kettlebells?: "kettlebell"
        case .stack?: "pin"
        default: "exercise"
        }
    }

    /// "280 × 5" and, when the load changes on a bar, what goes on each side.
    func nextDetail(_ w: WorkoutDraft) -> String? {
        guard case let .set(i, j)? = w.guideStep else { return nil }
        let s = w.items[i].sets[j]
        var lines = [w.hero(item: i, set: j).main]
        var sameLoad = false
        if case let .set(k, m)? = w.lastLoggedStep, k == i { sameLoad = w.items[k].sets[m].load == s.load }
        if !sameLoad, let load = s.load, let imp = w.items[i].implement, let plates = LoadResolver.platesPerSide(load: load, implement: imp), !plates.isEmpty {
            lines.append("Each side: " + plates.map { TrainingMath.number($0) }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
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
        VStack(alignment: .leading, spacing: 8) {
            Text(ids.count == 1 ? "\(names[0]): how many more could you have done?" : "How many more could you have done?")
                .font(.headline).foregroundStyle(Palette.text)
            ForEach(Array(ids.enumerated()), id: \.element) { n, id in
                if ids.count > 1 { Text(names[n]).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).padding(.top, n == 0 ? 0 : 4) }
                choices(for: id, current: w?.rating(of: id), name: names[n])
            }
            Text("Optional. Tells your assistant whether to add weight.").font(.footnote).foregroundStyle(Palette.secondary)
        }
    }

    func choices(for id: UUID, current: RepsLeft?, name: String) -> some View {
            HStack(spacing: 8) {
                ForEach(RepsLeft.allCases, id: \.self) { r in
                    let on = current == r
                    Button {
                        model.guide { w, _ in w.rate(on ? nil : r, item: id); return [] }
                    } label: {
                        Text(["None", "1–2", "3+"][r.rawValue]).font(.headline)
                            .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(on ? Palette.onAccent : Palette.text)
                            .background(on ? Palette.accent : .clear, in: Capsule())
                            .overlay { if !on { Capsule().strokeBorder(Palette.text, lineWidth: 2) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(name): " + ["none left", "one or two left", "three or more left"][r.rawValue])
                    .accessibilityAddTraits(on ? .isSelected : [])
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

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let elapsed = Int(max(0, (pausedAt ?? ctx.date).timeIntervalSince(since)))
            if let target, target > 0 { planned(elapsed: elapsed, target: Int(target)) } else { open(elapsed: elapsed) }
        }
    }

    @ViewBuilder func planned(elapsed: Int, target: Int) -> some View {
        let left = target - elapsed
        let mmss = { (s: Int) in Duration.seconds(s).formatted(.time(pattern: .minuteSecond)) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if left > 0 {
                    Text("Rest").font(.headline).foregroundStyle(Palette.text)
                } else {
                    Label("Rested enough", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Palette.done)
                }
                Spacer()
                Text("of \(mmss(target))").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.text)
            }
            Text(mmss(left > 0 ? left : elapsed))
                .font(.stamped(84)).monospacedDigit().foregroundStyle(left > 0 ? Palette.text : Palette.secondary)
                .lineLimit(1).minimumScaleFactor(0.5)
                .contentTransition(.numericText(countsDown: left > 0))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.well)
                    Capsule().fill(left > 0 ? Palette.text : Palette.done)
                        .frame(width: geo.size.width * (left > 0 ? Double(left) / Double(target) : 1))
                }
            }
            .frame(height: 8)
            Text(left > 0 ? "Then continue when you're ready." : "Continue when you're ready.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(left > 0
            ? "Rest, \(Duration.seconds(left).formatted(.units(allowed: [.minutes, .seconds], width: .wide))) left of \(Duration.seconds(target).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))."
            : "Rested enough, \(Duration.seconds(elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .wide))). Continue when you're ready.")
    }

    func open(elapsed: Int) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rest, then continue when you're ready").font(.headline).foregroundStyle(Palette.text)
                Text(Duration.seconds(elapsed).formatted(.time(pattern: .minuteSecond)))
                    .font(.stamped(56)).monospacedDigit().foregroundStyle(Palette.secondary)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Resting, \(Duration.seconds(elapsed).formatted(.units(allowed: [.minutes, .seconds], width: .wide))). Continue when you're ready.")
    }
}

struct RestClock: View {
    let endsAt: Date?
    let total: Double?
    let pausedLeft: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let left = pausedLeft ?? endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) } ?? 0
            let whole = Int(left.rounded(.up))
            let fraction = total.map { $0 > 0 ? min(1, left / $0) : 0 } ?? 0
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Rest").font(.headline)
                    Spacer()
                    if let total { Text("of \(Duration.seconds(Int(total)).formatted(.time(pattern: .minuteSecond)))").font(.subheadline.weight(.semibold)).monospacedDigit() }
                }
                .foregroundStyle(Palette.text)
                Text(Duration.seconds(whole).formatted(.time(pattern: .minuteSecond)))
                    .font(.stamped(84)).monospacedDigit().foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText(countsDown: true))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.well)
                        Capsule().fill(Palette.accent).frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rest, \(Duration.seconds(whole).formatted(.units(allowed: [.minutes, .seconds], width: .wide))) left")
        }
    }
}

/// An outlined button for the glass rest panel: ink edge, 2 pt, so it holds on any blur.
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

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let ready = g.phase == .ready
            let seconds = s.targetTimeS ?? s.timeS ?? 30
            let unit = model.units.load.rawValue
            let total = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
            let holding = s.load.flatMap { $0 > 0 ? "holding \(TrainingMath.number($0))\u{00A0}\(unit)\(isPair(it) ? "\u{00A0}each" : "")" : nil }
            let switchAt = Duration.seconds((seconds + 1) / 2).formatted(.time(pattern: .minuteSecond))
            StepLayout(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TapeTag((ready ? "Get ready: " : "Hold: ") + w.setLabel(item: item, set: set).lowercasedFirst)
                    Text(it.name).font(.headline).foregroundStyle(Palette.text).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                CountdownHero(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, secondsOnly: ready,
                              under: ready ? "to get set. Then \(total)\(holding.map { ", " + $0 } ?? "")."
                                           : "left of \(total)\(holding.map { ", " + $0 } ?? "")")
                EquipmentHero(picture: LoadPicture(implement: it.implement, load: s.load, unit: unit, barKind: it.barKind,
                                                   bodyweight: it.measure == .bodyweight),
                              kg: unit == "kg", unit: unit)
                    .scaleEffect(0.85)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(ready ? (it.perSide == true ? "\(total) in all: switch sides at \(switchAt)." : "It starts by itself.")
                     : [it.cue, it.perSide == true ? "Switch sides at \(switchAt)." : nil, "Ending early logs the time you held."].compactMap { $0 }.joined(separator: " "))
                    .font(.subheadline).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity)
                if ready, it.canHold == true, s.hold == true {
                    // Offered only before the hold starts: once it runs, ending it logs the time held.
                    Button { model.setHold(false, item: item, set: set) } label: { Label("Do reps instead", systemImage: "arrow.left.arrow.right") }
                        .buttonStyle(CaptionButtonStyle())
                        .frame(maxWidth: .infinity)
                }
            } bottom: {
                if ready {
                    HStack(spacing: 8) {
                        Button("+10 s") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(InkOutlineButtonStyle())
                            .accessibilityLabel("10 seconds more")
                        Button("Start now") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                    }
                } else {
                    HoldToStop { model.guide { w, now in w.stopHold(now: now) } }
                }
                StepFooter()
            }
        }
    }

    func isPair(_ it: WorkoutDraft.Item) -> Bool { if case .dumbbells? = it.implement { true } else { false } }
}

/// A countdown stamped big, a line under it, and a bar that empties.
struct CountdownHero: View {
    let endsAt: Date?
    let total: Double?
    let pausedLeft: Double?
    var secondsOnly = false
    let under: String
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 104

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let left = pausedLeft ?? endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) } ?? 0
            let whole = Int(left.rounded(.up))
            let fraction = total.map { $0 > 0 ? min(1, left / $0) : 0 } ?? 0
            VStack(alignment: .leading, spacing: 6) {
                Text(secondsOnly ? "\(whole)" : Duration.seconds(whole).formatted(.time(pattern: .minuteSecond)))
                    .font(.stamped(min(big, 150))).monospacedDigit().foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText(countsDown: true))
                Text(under).font(.title3.weight(.medium)).foregroundStyle(Palette.secondary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.well)
                        Capsule().fill(secondsOnly ? Palette.text : Palette.accent).frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 10)
                .padding(.top, 6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Duration.seconds(whole).formatted(.units(allowed: [.minutes, .seconds], width: .wide))) \(under)")
        }
    }
}

/// Ends a timed set only after a deliberate press-and-hold; what was held is logged.
struct HoldToStop: View {
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        ZStack(alignment: .leading) {
            GeometryReader { geo in
                Capsule().fill(Palette.well)
                    .frame(width: pressing ? geo.size.width : 0)
                    .animation(pressing ? .linear(duration: 0.7) : .easeOut(duration: 0.15), value: pressing)
            }
            Text("Press and hold to end the set").font(.headline).foregroundStyle(Palette.text)
                .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 16).frame(maxWidth: .infinity)
        }
        .frame(height: 72)
        .overlay { Capsule().strokeBorder(Palette.text, lineWidth: 2) }
        .clipShape(Capsule())
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: 0.7, perform: {
            pressing = false
            action()
        }, onPressingChanged: { pressing = $0 })
        .accessibilityElement()
        .accessibilityLabel("End the set early")
        .accessibilityHint("Logs the time held")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// A countdown ring that keeps time from the end date, so it's right after a relaunch.
struct ClockRing: View {
    let endsAt: Date?
    let total: Double?
    let pausedLeft: Double?
    let size: CGFloat
    let tint: Color
    var label: String?
    var secondsOnly = false
    /// Under the time: "left of 25:00", "of 1:00".
    var under: String? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let left = pausedLeft ?? endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) } ?? 0
            let whole = Int(left.rounded(.up))
            let fraction = total.map { $0 > 0 ? min(1, left / $0) : 0 } ?? 0
            ZStack {
                Circle().stroke(Palette.well, lineWidth: size / 16)
                Circle().trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: size / 16, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    if let label { Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary) }
                    Text(secondsOnly ? "\(whole)" : Duration.seconds(whole).formatted(.time(pattern: .minuteSecond)))
                        .font(.system(size: size * (secondsOnly ? 0.36 : 0.28), weight: .heavy)).monospacedDigit()
                        .foregroundStyle(Palette.text)
                        .contentTransition(.numericText(countsDown: true))
                    if let under { Text(under).font(.subheadline).foregroundStyle(Palette.secondary) }
                }
            }
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(whole) seconds left")
        }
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
                    TapeTag("Cardio")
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
                }
            } bottom: {
                Button { model.guide { w, now in w.completeStep(now: now) } } label: { Label("Done", systemImage: "checkmark").font(.title3.weight(.heavy)) }
                    .buttonStyle(PrimaryButtonStyle(height: 72))
                StepFooter(options: .cardio)
            }
        }
    }
}

struct GuideDoneView: View {
    @Environment(AppModel.self) private var model
    let finish: () -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34

    var body: some View {
        if let w = model.activeWorkout {
            let skipped = w.items.reduce(0) { $0 + $1.sets.filter { $0.skipped == true }.count }
            StepLayout(spacing: 14) {
                Image(systemName: "checkmark").font(.system(size: 34, weight: .heavy)).foregroundStyle(Palette.onDone)
                    .frame(width: 72, height: 72).background(Palette.done, in: Circle())
                    .padding(.top, 20)
                    .accessibilityHidden(true)
                Text("Workout done").font(.stamped(titleSize)).foregroundStyle(Palette.text)
                    .lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Text([ExerciseName.plain(w.name), model.gyms.first { $0.id == w.gymId }?.name].compactMap { $0 }.joined(separator: ", "))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                StatsRow {
                    HistoryStat(value: "\(max(1, Int(Date.now.timeIntervalSince(w.startedAt) / 60)))", label: "min")
                    HistoryStat(value: "\(w.doneSetCount) of \(w.plannedSetCount)", label: "sets")
                    HistoryStat(value: "\(w.items.filter { $0.sets.contains(where: \.done) }.count)", label: "exercises")
                }
                .padding(.top, 6)
                if skipped > 0 {
                    Text("\(skipped) \(skipped == 1 ? "set" : "sets") skipped").font(.subheadline).foregroundStyle(Palette.secondary)
                }
            } bottom: {
                Button("Rate and save", action: finish).buttonStyle(PrimaryButtonStyle(height: 68))
                Button("Add more") { model.showingList = true }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}

// MARK: Cardio intervals

/// Get ready, then each interval on its own clock: push or ease off, with the target. The
/// interval UI (strip, "Interval n of N", Next) only for 2 or more; one timed segment is a
/// countdown with End (#7).
struct IntervalStepView: View {
    @Environment(AppModel.self) private var model
    let index: Int

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let c = w.cardio[safe: index], let list = c.intervals {
            let ready = g.phase == .ready
            let many = list.count > 1
            let n = g.interval ?? 0
            let now = list[safe: n]
            let modality = CardioSection.label(c.modality)
            StepLayout(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TapeTag(ready || !many ? eyebrow(w, list: list, ready: ready) : "Interval \(n + 1) of \(list.count)")
                    Text(modality).font(.headline).foregroundStyle(Palette.text)
                }
                .accessibilityElement(children: .combine)
                if let shown = ready ? list.first : now {
                    Text((ready && many ? "First: " : "") + [shown.label, shown.targetText].compactMap { $0 }.joined(separator: ", "))
                        .font(.title.weight(.heavy)).foregroundStyle(Palette.text)
                }
                CountdownHero(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, secondsOnly: ready,
                              under: ready ? "to get set" : now.map { "left of " + Duration.seconds($0.seconds).formatted(.time(pattern: .minuteSecond)) } ?? "")
                if many {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        IntervalStrip(intervals: list, current: ready ? -1 : n,
                                      toGo: toGo(list, current: ready ? 0 : n, left: g.pausedLeft ?? g.endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) }, ready: ready))
                    }
                    .padding(.top, 8)
                }
                if many, !ready, let next = list[safe: n + 1] {
                    Text("Next: " + [next.label, Duration.seconds(next.seconds).formatted(.time(pattern: .minuteSecond)), next.targetText]
                        .compactMap { $0 }.joined(separator: ", "))
                        .font(.headline).foregroundStyle(Palette.text)
                        .padding(.top, 6)
                }
            } bottom: {
                if ready {
                    HStack(spacing: 8) {
                        Button("+10 s") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(InkOutlineButtonStyle())
                            .accessibilityLabel("10 seconds more")
                        Button("Start now") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                    }
                } else {
                    // Nothing to tap: the clock moves on. Ending early is in Skip… (never one tap).
                    Text(many ? "Moves on by itself at 0:00. To end it early: Skip…" : "Ends by itself at 0:00. To end it early: Skip…")
                        .font(.subheadline).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity)
                }
                StepFooter(options: .intervals(many: many))
            }
        }
    }

    func eyebrow(_ w: WorkoutDraft, list: [CardioInterval], ready: Bool) -> String {
        let round = w.roundName(of: .cardio(index)).map { $0 + ": " } ?? ""
        if list.count > 1 { return round + (ready ? "get ready, \(list.count) intervals" : "intervals").capitalizedIf(round.isEmpty) }
        let minutes = Int((Double(list[0].seconds) / 60).rounded())
        return round + (ready ? "get ready" : "cardio, \(minutes) min").capitalizedIf(round.isEmpty)
    }

    /// Seconds left in the whole block: what's left of this interval and all after it.
    func toGo(_ list: [CardioInterval], current n: Int, left: Double?, ready: Bool) -> Int {
        let later = list.dropFirst(n + 1).reduce(0) { $0 + $1.seconds }
        return ready ? list.reduce(0) { $0 + $1.seconds } : later + Int((left ?? 0).rounded(.up))
    }
}

/// Every interval as a block, width by time: done ones grey, the current one solid ink, the rest
/// outlined; hard ones taller. A caption says where you are and what's left (#7).
struct IntervalStrip: View {
    let intervals: [CardioInterval]
    let current: Int
    var toGo: Int = 0

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let total = Double(intervals.reduce(0) { $0 + $1.seconds })
                let gaps = CGFloat(max(0, intervals.count - 1)) * 3
                HStack(spacing: 3) {
                    ForEach(Array(intervals.enumerated()), id: \.offset) { k, it in
                        let w = max(4, (geo.size.width - gaps) * CGFloat(Double(it.seconds) / max(total, 1)))
                        RoundedRectangle(cornerRadius: 5)
                            .fill(k < current ? Palette.chartMark : k == current ? Palette.accent : Color.clear)
                            .overlay { if k > current { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.stroke, lineWidth: 1.5) } }
                            .frame(width: w, height: it.kind == "work" ? 28 : 18)
                            .frame(height: 28, alignment: .bottom)
                    }
                }
            }
            .frame(height: 28)
            HStack {
                // The tag above says which interval; the strip says what's left.
                if current < 0 { Text("\(intervals.count) intervals") }
                Spacer()
                Text(Duration.seconds(toGo).formatted(.time(pattern: .minuteSecond)) + (current < 0 ? " in all" : " to go"))
                    .foregroundStyle(Palette.secondary).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current < 0 ? "\(intervals.count) intervals" : "Interval \(current + 1) of \(intervals.count), \(intervals[safe: current]?.label ?? "")")
        .accessibilityValue("\(toGo / 60) minutes \(toGo % 60) seconds to go")
    }
}
