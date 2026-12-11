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
                Group {
                    switch (g.phase, w.guideStep) {
                    case let (.set, .set(i, j)?): SetStepView(item: i, set: j)
                    case (.rest, _): RestStepView()
                    case let (.ready, .set(i, j)?), let (.hold, .set(i, j)?): ClockStepView(item: i, set: j)
                    case let (.ready, .cardio(k)?), let (.interval, .cardio(k)?): IntervalStepView(index: k)
                    case let (.cardio, .cardio(k)?): CardioStepView(index: k)
                    default: GuideDoneView(finish: finish)
                    }
                }
                .padding(.horizontal, 20)
                .frame(maxHeight: .infinity, alignment: .top)
                .disabled(g.isPaused)
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .background(Palette.ground.ignoresSafeArea())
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
        .task { model.enterGuide() }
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

    var body: some View {
        if let w = model.activeWorkout, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let run = w.displayGroups.first { $0.contains(item) } ?? [item]
            let unit = model.units.load.rawValue
            let picture = LoadPicture(implement: it.implement, load: s.load, unit: unit)
            VStack(alignment: .leading, spacing: 12) {
                if run.count > 1 { SupersetChain(run: run, current: item, round: set) }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TapeTag(w.setLabel(item: item, set: set))
                    Text(it.name).font(.headline).foregroundStyle(Palette.text).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                SetHero(item: it, set: s, unit: unit, hero: w.hero(item: item, set: set))
                if adjusting {
                    Steppers(item: item, set: set).transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        EquipmentHero(picture: picture, kg: unit == "kg", unit: unit)
                            .frame(maxWidth: .infinity, alignment: .center)
                        if let words = picture.words, case .barbell = picture.kind {
                            Text(words).font(.title2.weight(.bold)).monospacedDigit().foregroundStyle(Palette.text)
                        }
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
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let rested: String? = w.guide?.lastLoggedAt.flatMap { since in
                        w.guide?.lastLogged != w.guide?.current
                            ? "Rested \(Duration.seconds(max(0, ctx.date.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))." : nil
                    }
                    let line = [rested, w.restAfterLine(item: item, set: set).map { $0 + "." }].compactMap { $0 }.joined(separator: " ")
                    if !line.isEmpty {
                        Text(line).font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary).frame(maxWidth: .infinity)
                    }
                }
                Button {
                    guard !model.guideGuarded else { return }
                    model.guide { w, now in w.completeStep(now: now) }
                } label: { Text(adjusting ? "Save and set done" : "Set done").font(.title3.weight(.bold)) }
                    .buttonStyle(PrimaryButtonStyle(height: 72))
                    .opacity(model.guideGuarded ? 0.55 : 1)
                StepFooter(adjusting: $adjusting)
            }
            .animation(.snappy, value: adjusting)
            .onChange(of: set) { _, _ in adjusting = false }
        }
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

    var each: Bool { item.implement.map { if case .dumbbells = $0 { true } else { false } } ?? false }
    var reps: String { self.set.reps.map(String.init) ?? self.set.targetReps?.label ?? "–" }

    var body: some View {
        Group {
            if item.measure(of: set) == .loadReps, let load = set.load {
                VStack(alignment: .leading, spacing: 0) {
                    Text(TrainingMath.number(load)).font(.stamped(min(big, 150))).lineLimit(1).minimumScaleFactor(0.4)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { forWords; repsNumber; repsWord }
                        VStack(alignment: .leading, spacing: 0) { forWords; HStack(alignment: .firstTextBaseline, spacing: 8) { repsNumber; repsWord } }
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(hero.main).font(.stamped(min(big * 0.77, 120))).lineLimit(1).minimumScaleFactor(0.4)
                    if let u = hero.unit { Text(u).font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    var forWords: some View { Text(each ? "\(unit) each, for" : "\(unit) for").font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }
    var repsNumber: some View { Text(reps).font(.stamped(mid)) }
    var repsWord: some View { Text(set.reps == 1 ? "rep" : "reps").font(.title2.weight(.medium)).foregroundStyle(Palette.secondary) }

    /// What the screen shows, in words: "280 pounds for 5 reps", "40 pounds each, for 10 reps".
    var spoken: String {
        guard item.measure(of: set) == .loadReps, let load = set.load else { return [hero.main, hero.unit].compactMap { $0 }.joined(separator: " ") }
        let u = model.units.load == .kg ? "kilograms" : "pounds"
        return "\(TrainingMath.number(load)) \(u)\(each ? " each," : "") for \(reps) \(set.reps == 1 ? "rep" : "reps")"
    }
}

/// "A1 ✓ → A2 now"
struct SupersetChain: View {
    @Environment(AppModel.self) private var model
    let run: [Int]
    let current: Int
    let round: Int

    var body: some View {
        if let w = model.activeWorkout {
            let letter = WorkoutView.letter(for: run, in: w.displayGroups)
            HStack(spacing: 6) {
                ForEach(Array(run.enumerated()), id: \.element) { n, i in
                    let done = w.items[i].sets[safe: round]?.done == true
                    if n > 0 { Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Palette.tertiary) }
                    Text("\(letter)\(n + 1)\(done ? " ✓" : i == current ? " now" : "")")
                        .font(.footnote.weight(.heavy))
                        .padding(.horizontal, 10).frame(height: 28)
                        .foregroundStyle(done ? Palette.onDone : Palette.text)
                        .background(done ? Palette.done : .clear, in: Capsule())
                        .overlay { if i == current && !done { Capsule().strokeBorder(Palette.accent, lineWidth: 2) } }
                }
            }
        }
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
                if measure.hasLoad {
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
    enum Options { case set, cardio, none }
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

    /// The set on screen, if it can switch to a hold.
    var holdable: (Int, Int)? {
        guard let w = model.activeWorkout, case let .set(i, j)? = w.guideStep, w.guide?.phase == .set,
              w.items[safe: i]?.canHold == true, w.items[i].sets[safe: j]?.hold != true else { return nil }
        return (i, j)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { model.guide { w, now in w.previousStep(now: now) } } label: {
                Label("Previous", systemImage: "chevron.left").labelStyle(.titleAndIcon).frame(maxWidth: .infinity, minHeight: 52)
            }
            .disabled((model.activeWorkout?.guideIndex ?? 0) == 0)
            divider
            if let adjusting {
                Button(adjusting.wrappedValue ? "Done" : "Adjust") { adjusting.wrappedValue.toggle() }
                    .frame(maxWidth: .infinity, minHeight: 52)
                divider
            }
            switch options {
            case .set: setMenu
            case .cardio: cardioMenu
            case .none:
                if round != nil { roundOnlyMenu } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1).minimumScaleFactor(0.75)
        .foregroundStyle(Palette.text)
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .glassEffect(.regular.interactive(), in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // three equal parts; bigger sizes truncate
        .sheet(isPresented: .init(get: { swapping != nil }, set: { if !$0 { swapping = nil } })) {
            if let i = swapping { SwapSheet(index: i) }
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

    var cardioMenu: some View {
        Menu {
            Button(role: .destructive) { model.guide { w, now in w.skipStep(now: now) } } label: {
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

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide {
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
            RestClock(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft)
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
                    EquipmentThumb(picture: LoadPicture(implement: w.items[i].implement, load: s.load, unit: model.units.load.rawValue),
                                   kg: model.units.load == .kg)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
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
        }
        .padding(20)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
        .padding(.bottom, 4)
    }

    func startLabel(_ w: WorkoutDraft) -> String {
        guard case let .set(i, j)? = w.guideStep, case let .set(k, _)? = w.lastLoggedStep, k == i else { return "Start now" }
        return "Start set \(j + 1) now"
    }

    func isBest(_ w: WorkoutDraft) -> Bool {
        guard case let .set(i, j)? = w.lastLoggedStep, let it = w.items[safe: i], let s = it.sets[safe: j],
              it.measure(of: s) == .loadReps, let load = s.load, let reps = s.reps, reps > 0,
              let mine = TrainingMath.e1rm(load: load, reps: reps, rpe: nil) else { return false }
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

/// "How many more could you have done?" after an exercise's last set: none, 1–2, 3+.
struct RatingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.activeWorkout?.currentRating
        VStack(alignment: .leading, spacing: 8) {
            Text("How many more could you have done?").font(.headline).foregroundStyle(Palette.text)
            HStack(spacing: 8) {
                ForEach(RepsLeft.allCases, id: \.self) { r in
                    let on = current == r
                    Button {
                        model.guide { w, _ in w.rate(on ? nil : r); return [] }
                    } label: {
                        Text(["None", "1–2", "3+"][r.rawValue]).font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(on ? Palette.onAccent : Palette.text)
                            .background(on ? Palette.accent : .clear, in: Capsule())
                            .overlay { if !on { Capsule().strokeBorder(Palette.text, lineWidth: 2) } }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(["None left", "One or two left", "Three or more left"][r.rawValue])
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Text("Optional. Tells your assistant whether to add weight.").font(.footnote).foregroundStyle(Palette.secondary)
        }
    }
}

/// The rest clock: stamped minutes and seconds, and a bar that empties.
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
    @State private var holding = false

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let it = w.items[safe: item], let s = it.sets[safe: set] {
            let ready = g.phase == .ready
            let seconds = s.targetTimeS ?? s.timeS ?? 30
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    TapeTag((ready ? "Get ready: " : "Hold: ") + w.setLabel(item: item, set: set).lowercasedFirst)
                    Text(it.name).font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
                    Text(ready ? "Hold \(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))\(s.load.map { $0 != 0 ? " · \(TrainingMath.number($0)) \(model.units.load.rawValue)" : "" } ?? "")\(it.perSide == true ? " · switch sides halfway" : "")"
                               : (it.cue ?? (it.perSide == true ? "Switch sides halfway" : "Breathe")))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                ClockRing(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, size: 270,
                          tint: ready ? Palette.text : Palette.accent, label: ready ? "Starts in" : nil, secondsOnly: ready)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 8)
                if ready, it.canHold == true, s.hold == true {
                    // Offered only before the hold starts: once it runs, Hold to stop logs the time held.
                    Button { model.setHold(false, item: item, set: set) } label: { Label("Do reps instead", systemImage: "arrow.left.arrow.right") }
                        .buttonStyle(CaptionButtonStyle())
                        .frame(maxWidth: .infinity)
                }
                if ready {
                    HStack(spacing: 10) {
                        Button("+10 s") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(SecondaryButtonStyle(height: 60))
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
}

/// Stops a timed set only after a deliberate press-and-hold.
struct HoldToStop: View {
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.stroke)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.well)
                    .frame(width: pressing ? geo.size.width : 0)
                    .animation(pressing ? .linear(duration: 0.7) : .easeOut(duration: 0.15), value: pressing)
            }
            Text("Hold to stop early").font(.headline).foregroundStyle(Palette.text).frame(maxWidth: .infinity)
        }
        .frame(height: 64)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.7, perform: {
            pressing = false
            action()
        }, onPressingChanged: { pressing = $0 })
        .accessibilityElement()
        .accessibilityLabel("Stop early")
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
            VStack(alignment: .leading, spacing: 16) {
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
                Spacer(minLength: 8)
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

    var body: some View {
        if let w = model.activeWorkout {
            let skipped = w.items.reduce(0) { $0 + $1.sets.filter { $0.skipped == true }.count }
            VStack(spacing: 16) {
                Image(systemName: "checkmark").font(.system(size: 44, weight: .heavy)).foregroundStyle(Palette.onAccent)
                    .frame(width: 96, height: 96).background(Palette.accent, in: Circle())
                    .padding(.top, 28)
                Text("Workout done").font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text)
                Text([w.name, model.gyms.first { $0.id == w.gymId }?.name].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                HStack(spacing: 8) {
                    StatTile(value: "\(max(1, Int(Date.now.timeIntervalSince(w.startedAt) / 60)))", label: "Minutes")
                    StatTile(value: "\(w.doneSetCount)/\(w.plannedSetCount)", label: skipped > 0 ? "Sets · \(skipped) skipped" : "Sets")
                    StatTile(value: "\(w.items.filter { $0.sets.contains(where: \.done) }.count)", label: "Exercises")
                }
                Spacer()
                Button("Rate and save", action: finish).buttonStyle(PrimaryButtonStyle(height: 68))
                Button("Add more") { model.showingList = true }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).frame(minHeight: 44)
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
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(eyebrow(w, list: list, ready: ready))
                        .font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Palette.accentText)
                    Label(modality, systemImage: CardioSection.symbol(c.modality))
                        .font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                    if !ready, let now {
                        Text([now.label, now.targetText].compactMap { $0 }.joined(separator: " · "))
                            .font(.largeTitle.weight(.heavy)).foregroundStyle(now.kind == "work" ? Palette.accentText : Palette.text)
                    } else if let first = list.first {
                        Text((many ? "First: " : "") + [first.label, first.targetText].compactMap { $0 }.joined(separator: " · "))
                            .font(.headline).foregroundStyle(Palette.secondary)
                    }
                }
                ClockRing(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, size: many ? 230 : 250,
                          tint: ready ? Palette.text : (now?.kind == "work" || !many ? Palette.accent : Palette.secondary),
                          label: ready ? "Starts in" : nil, secondsOnly: ready,
                          under: ready ? nil : now.map { (many ? "of " : "left of ") + Duration.seconds($0.seconds).formatted(.time(pattern: .minuteSecond)) })
                    .frame(maxWidth: .infinity)
                if many {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        IntervalStrip(intervals: list, current: ready ? -1 : n,
                                      toGo: toGo(list, current: ready ? 0 : n, left: g.pausedLeft ?? g.endsAt.map { max(0, $0.timeIntervalSince(ctx.date)) }, ready: ready))
                    }
                }
                if many, !ready, let next = list[safe: n + 1] {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Eyebrow("Next")
                            Text([next.label, Duration.seconds(next.seconds).formatted(.time(pattern: .minuteSecond)), next.targetText]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.headline).foregroundStyle(Palette.text)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                Spacer(minLength: 8)
                if ready {
                    HStack(spacing: 10) {
                        Button("+10 s") { model.guide { w, now in w.extendClock(by: 10, now: now); return [] } }
                            .buttonStyle(SecondaryButtonStyle(height: 60))
                        Button("Start now") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(PrimaryButtonStyle(height: 60))
                    }
                } else if many {
                    HStack(spacing: 16) {
                        endMenu(title: "End…", many: true).frame(maxWidth: .infinity)
                        Button {
                            guard !model.guideGuarded else { return }
                            model.nextInterval()
                        } label: { Text("Next interval ›") }
                        .buttonStyle(SecondaryButtonStyle(height: 56, emphasized: true))
                    }
                } else {
                    endMenu(title: "End \(modality.lowercased())…", many: false)
                }
                StepFooter(options: .none)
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

    /// End asks first. Skip (logs nothing) on top in its own section, End now next to the
    /// button: it keeps the time done.
    func endMenu(title: String, many: Bool) -> some View {
        Menu {
            Section {
                Button(role: .destructive) { model.guide { w, now in w.skipStep(now: now) } } label: {
                    Label("Skip this cardio", systemImage: "forward")
                    Text("Logs nothing, moves on")
                }
            }
            Button { model.guide { w, now in w.endIntervals(now: now) } } label: {
                Label(many ? "End intervals now" : "End now", systemImage: "stop.fill")
                Text("Keeps the time done")
            }
        } label: {
            Label { Text(title) } icon: { Image(systemName: "stop.fill").font(.caption) }
                .secondaryCapsule(height: 56, color: Palette.secondary)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(many ? "End intervals" : "End")
        .accessibilityHint("Opens options")
    }
}

/// Every interval as a block, width by time: done ones solid volt, the current one outlined,
/// hard ones taller. A caption says where you are and what's left (#7).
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
                            .fill(k < current ? Palette.accent : Palette.chartMark)
                            .overlay { if k == current { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.text, lineWidth: 2) } }
                            .frame(width: w, height: it.kind == "work" ? 28 : 18)
                            .frame(height: 28, alignment: .bottom)
                    }
                }
            }
            .frame(height: 28)
            HStack {
                Text(current < 0 ? "\(intervals.count) intervals" : "Interval \(current + 1) of \(intervals.count)")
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
