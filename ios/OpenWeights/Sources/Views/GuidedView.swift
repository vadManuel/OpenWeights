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

    /// Controls float in Liquid Glass over solid content: minimize and All sets on the
    /// left, sound and pause grouped on the right.
    func header(_ w: WorkoutDraft) -> some View {
        let (n, total) = w.exercisePosition(of: w.guideStep)
        let finished = w.guide?.phase == .done
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button { model.workoutOpen = false } label: { Image(systemName: "chevron.down").frame(width: 24, height: 30) }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel("Minimize workout")
                Button { model.showingList = true } label: { Image(systemName: "list.bullet").frame(width: 24, height: 30) }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel("All sets")
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(finished ? "All done" : "Exercise \(n) of \(total)").font(.caption.weight(.bold)).foregroundStyle(Palette.text)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            let paused = w.pausedSeconds(at: ctx.date) ?? 0
                            Text("\(max(0, Int((ctx.date.timeIntervalSince(w.startedAt) - paused) / 60))) min")
                                .font(.caption).monospacedDigit().foregroundStyle(Palette.secondary)
                        }
                    }
                    HStack(spacing: 4) {
                        ForEach(1...max(total, 1), id: \.self) { k in
                            Capsule()
                                .fill(k < n || finished ? Palette.volt : k == n ? Color.clear : Palette.well)
                                .overlay { if k == n && !finished { Capsule().strokeBorder(Palette.volt, lineWidth: 2) } }
                                .frame(height: 6)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
                HStack(spacing: 0) {
                    Menu {
                        Toggle(isOn: $sounds) { Label("Sounds", systemImage: "speaker.wave.2") }
                        Toggle(isOn: $voice) { Label("Voice", systemImage: "waveform") }
                        Toggle(isOn: $haptics) { Label("Haptics", systemImage: "iphone.radiowaves.left.and.right") }
                    } label: {
                        Image(systemName: voice ? "speaker.wave.3.fill" : sounds ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .foregroundStyle(sounds || voice ? Palette.voltText : Palette.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Sound, voice and haptics")
                    Button { model.guide { w, now in w.pauseGuide(now: now); return [] } } label: {
                        Image(systemName: "pause.fill").foregroundStyle(Palette.text).frame(width: 44, height: 44)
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
            let hero = w.hero(item: item, set: set)
            let run = w.displayGroups.first { $0.contains(item) } ?? [item]
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    if run.count > 1 { SupersetChain(run: run, current: item, round: set) }
                    Spacer()
                    if let since = w.guide?.lastLoggedAt, w.guide?.lastLogged != w.guide?.current {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("Rested \(Duration.seconds(max(0, ctx.date.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))")
                                .font(.footnote).monospacedDigit().foregroundStyle(Palette.secondary)
                        }
                    }
                }
                .frame(minHeight: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(w.setLabel(item: item, set: set)).font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
                    Text(it.name).font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
                    if let last = it.lastTime { Text("Last time · \(last)").font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(1) }
                    if s.done { Label("Logged. Set done again to update it.", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(Palette.voltText) }
                }
                VStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(hero.main).font(.system(size: 64, weight: .heavy)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                        if let u = hero.unit { Text(u).font(.title3.weight(.bold)).foregroundStyle(Palette.secondary) }
                    }
                    .foregroundStyle(Palette.text)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(spokenHero(it, s))
                    HStack {
                        Text(target(s, unit: model.units.load.rawValue)).font(.subheadline).foregroundStyle(Palette.text.opacity(0.85))
                        Spacer()
                        Button(adjusting ? "Done" : "Adjust") { withAnimation(.snappy) { adjusting.toggle() } }
                            .font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                            .padding(.horizontal, 14).frame(minHeight: 40)
                            .overlay { Capsule().strokeBorder(Palette.stroke) }
                    }
                    if adjusting { Steppers(item: item, set: set) }
                }
                .padding(16)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                PlatesLine(item: it, set: s, unit: model.units.load.rawValue)
                if let cue = it.cue { Text(cue).font(.subheadline).foregroundStyle(Palette.secondary) }
                if it.calibrate {
                    Label("New exercise: start light and work up to the target effort.", systemImage: "scope")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 8)
                if let after = w.restAfterLine(item: item, set: set) {
                    Text(after).font(.subheadline).foregroundStyle(Palette.tertiary).frame(maxWidth: .infinity)
                }
                Button {
                    guard !model.guideGuarded else { return }
                    model.guide { w, now in w.completeStep(now: now) }
                } label: { Label("Set done", systemImage: "checkmark").font(.title3.weight(.heavy)) }
                    .buttonStyle(PrimaryButtonStyle(height: 72))
                    .opacity(model.guideGuarded ? 0.55 : 1)
                StepFooter()
            }
            .onChange(of: set) { _, _ in adjusting = false }
        }
    }

    func target(_ s: WorkoutDraft.PlannedSet, unit: String) -> String {
        var parts: [String] = []
        if let r = s.targetReps { parts.append("\(r.label) reps") }
        if let rpe = s.targetRpe { parts.append("RPE \(TrainingMath.number(rpe))") }
        let t = parts.isEmpty ? "No target" : "Target " + parts.joined(separator: " @ ")
        if let l = s.suggestedLoad, s.load != l { return t + " · suggested \(TrainingMath.number(l)) \(unit)" }
        return t
    }

    func spokenHero(_ it: WorkoutDraft.Item, _ s: WorkoutDraft.PlannedSet) -> String {
        [s.load.map { "\(TrainingMath.number($0)) \(model.units.load == .kg ? "kilograms" : "pounds")" }, s.reps.map { "\($0) reps" }]
            .compactMap { $0 }.joined(separator: ", ")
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
                        .foregroundStyle(done ? Palette.onVolt : Palette.text)
                        .background(done ? Palette.volt : .clear, in: Capsule())
                        .overlay { if i == current && !done { Capsule().strokeBorder(Palette.volt, lineWidth: 2) } }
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

/// Plates per side, drawn and in words, or the dumbbell pair.
struct PlatesLine: View {
    let item: WorkoutDraft.Item
    let set: WorkoutDraft.PlannedSet
    let unit: String

    var body: some View {
        if item.measure == .loadReps, let load = set.load, let imp = item.implement {
            switch imp {
            case .barbell:
                if let plates = LoadResolver.platesPerSide(load: load, implement: imp) {
                    let text = plates.isEmpty ? "Empty bar" : plates.map { TrainingMath.number($0) }.joined(separator: " · ") + " per side"
                    HStack(spacing: 14) {
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 2).fill(Palette.stroke).frame(width: 8, height: 16)
                            ForEach(Array(plates.enumerated()), id: \.offset) { _, p in
                                let big = p >= (unit == "kg" ? 20 : 45)
                                Text(TrainingMath.number(p))
                                    .font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.onVolt)
                                    .rotationEffect(.degrees(-90)).fixedSize()
                                    .frame(width: 20, height: plateHeight(p))
                                    .background(Palette.volt.opacity(big ? 1 : 0.75), in: RoundedRectangle(cornerRadius: 4))
                            }
                            Rectangle().fill(Palette.stroke).frame(width: 20, height: 7)
                        }
                        .accessibilityHidden(true)
                        Text(text).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(Palette.text)
                    }
                }
            case .dumbbells: Text("Pair of \(TrainingMath.number(load))s").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
            case .kettlebells: Text("\(TrainingMath.number(load)) \(unit) kettlebell").font(.title3.weight(.bold)).foregroundStyle(Palette.text)
            default: EmptyView()
            }
        }
    }

    func plateHeight(_ p: Double) -> CGFloat {
        let lb = unit == "kg" ? p * 2.2 : p
        return lb >= 45 ? 62 : lb >= 25 ? 48 : lb >= 10 ? 36 : 28
    }
}

/// ‹ Previous and the ••• menu (skip, swap).
struct StepFooter: View {
    @Environment(AppModel.self) private var model
    @State private var swapping: Int?

    /// The exercise of the step on screen (or coming up, during a rest), if it can be swapped.
    var swapIndex: Int? {
        guard let w = model.activeWorkout, case .set(let i, _)? = w.guideStep, w.items[safe: i]?.hasOpenSets == true else { return nil }
        return i
    }

    var body: some View {
        HStack {
            Button("‹ Previous") { model.guide { w, now in w.previousStep(now: now) } }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary).frame(minHeight: 44)
                .disabled((model.activeWorkout?.guideIndex ?? 0) == 0)
            Spacer()
            // Warm-up and cool-down are optional: one tap skips the rest of the round.
            if let w = model.activeWorkout, let round = w.roundName(of: w.guideStep) {
                Button("Skip \(round.lowercased())") { model.guide { w, now in w.skipRound(now: now) } }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                    .padding(.horizontal, 14).frame(minHeight: 40)
                    .overlay { Capsule().strokeBorder(Palette.stroke) }
                Spacer()
            }
            Menu {
                Button { model.guide { w, now in w.skipStep(now: now) } } label: { Label("Skip this set", systemImage: "forward") }
                if let i = swapIndex {
                    Button { swapping = i } label: { Label("Swap exercise…", systemImage: "arrow.left.arrow.right") }
                }
                if let w = model.activeWorkout, case let .set(i, j)? = w.guideStep, w.guide?.phase == .set,
                   w.items[safe: i]?.canHold == true, w.items[i].sets[safe: j]?.hold != true {
                    Button { model.setHold(true, item: i, set: j) } label: { Label("Do a hold instead", systemImage: "timer") }
                }
                Button { model.showingList = true } label: { Label("All sets", systemImage: "list.bullet") }
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.bold)).frame(width: 52, height: 44)
            }
            .foregroundStyle(Palette.secondary)
            .accessibilityLabel("More: skip set, swap exercise")
        }
        .sheet(isPresented: .init(get: { swapping != nil }, set: { if !$0 { swapping = nil } })) {
            if let i = swapping { SwapSheet(index: i) }
        }
    }
}

// MARK: Rest

struct RestStepView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide {
            VStack(alignment: .leading, spacing: 16) {
                if case let .set(i, j)? = w.lastLoggedStep {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark").font(.footnote.weight(.heavy)).foregroundStyle(Palette.onVolt)
                            .frame(width: 26, height: 26).background(Palette.volt, in: Circle())
                        (Text("Logged ").foregroundStyle(Palette.secondary) + Text("\(w.items[i].name) \(w.hero(item: i, set: j).main)").bold())
                            .font(.subheadline).foregroundStyle(Palette.text).lineLimit(2)
                        Spacer(minLength: 4)
                        Button("Edit") { editing = true }
                            .font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                            .padding(.horizontal, 14).frame(minHeight: 40)
                            .overlay { Capsule().strokeBorder(Palette.stroke) }
                    }
                    .padding(.vertical, 10).padding(.leading, 16).padding(.trailing, 10)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .sheet(isPresented: $editing) {
                        NavigationStack {
                            VStack(spacing: 16) {
                                Text(w.hero(item: i, set: j).main).font(.system(size: 56, weight: .heavy)).monospacedDigit()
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
                HStack(spacing: 18) {
                    ClockRing(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, size: 150, tint: Palette.secondary, label: "REST")
                    VStack(spacing: 8) {
                        Button("+15 s") { model.guide { w, now in w.extendClock(by: 15, now: now); return [] } }
                            .buttonStyle(SecondaryButtonStyle(height: 50))
                        Button("−15 s") { model.guide { w, now in w.extendClock(by: -15, now: now); return [] } }
                            .buttonStyle(SecondaryButtonStyle(height: 50))
                    }
                }
                if g.rate != nil { RatingView() }
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow(nextKind(w))
                    Text(nextTitle(w)).font(.title3.weight(.heavy)).foregroundStyle(Palette.text)
                    if let detail = nextDetail(w) { Text(detail).font(.headline).monospacedDigit().foregroundStyle(Palette.text.opacity(0.85)) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Button("Skip rest") {
                    guard !model.guideGuarded else { return }
                    model.guide { w, now in w.skipClock(now: now) }
                }
                .buttonStyle(SecondaryButtonStyle(height: 56))
                .padding(.bottom, 4)
            }
        }
    }

    func nextKind(_ w: WorkoutDraft) -> String {
        guard case let .set(i, _)? = w.guideStep else { return "Next" }
        guard case let .set(k, _)? = w.lastLoggedStep else { return "Next" }
        if k == i { return "Next · same exercise" }
        let sameGroup = w.displayGroups.first { $0.contains(i) }?.contains(k) == true
        return sameGroup ? "Next round" : "Next · new exercise"
    }

    func nextTitle(_ w: WorkoutDraft) -> String {
        switch w.guideStep {
        case let .set(i, _)?: return w.items[i].name
        case let .cardio(k)?: return CardioSection.label(w.cardio[k].modality)
        case nil: return "Finish"
        }
    }

    func nextDetail(_ w: WorkoutDraft) -> String? {
        guard case let .set(i, j)? = w.guideStep else { return nil }
        let s = w.items[i].sets[j]
        let label = w.setLabel(item: i, set: j).split(separator: "·").first.map { $0.trimmingCharacters(in: .whitespaces).sentenceCased } ?? ""
        var lines = ["\(label) · \(w.hero(item: i, set: j).main)"]
        if let load = s.load, let imp = w.items[i].implement, let plates = LoadResolver.platesPerSide(load: load, implement: imp), !plates.isEmpty {
            lines.append(plates.map { TrainingMath.number($0) }.joined(separator: " · ") + " per side")
        }
        return lines.joined(separator: "\n")
    }
}

/// "How many more could you have done?" after an exercise's last set: 0 · 1–2 · 3+.
struct RatingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.activeWorkout?.currentRating
        let names = (model.activeWorkout?.guide?.rate ?? []).compactMap { id in model.activeWorkout?.items.first { $0.id == id }?.name }
        VStack(alignment: .leading, spacing: 8) {
            Text((names.isEmpty ? "" : ListFormatter.localizedString(byJoining: names) + " done. ") + "How many more could you have done?")
                .font(.headline).foregroundStyle(Palette.text)
            Text("Optional. Tells your assistant whether to add weight.").font(.footnote).foregroundStyle(Palette.secondary)
            HStack(spacing: 8) {
                ForEach(RepsLeft.allCases, id: \.self) { r in
                    let on = current == r
                    Button {
                        model.guide { w, _ in w.rate(on ? nil : r); return [] }
                    } label: {
                        VStack(spacing: 2) {
                            Text(["0", "1–2", "3+"][r.rawValue]).font(.title2.weight(.heavy))
                            Text(["none left", "a rep or two", "could do more"][r.rawValue]).font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .foregroundStyle(on ? Palette.onVolt : Palette.text)
                        .background(on ? Palette.volt : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay { if !on { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.stroke) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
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
                    Text((ready ? "GET READY · " : "HOLD · ") + w.setLabel(item: item, set: set))
                        .font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
                    Text(it.name).font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text).lineLimit(2).minimumScaleFactor(0.7)
                    Text(ready ? "Hold \(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))\(s.load.map { $0 != 0 ? " · \(TrainingMath.number($0)) \(model.units.load.rawValue)" : "" } ?? "")\(it.perSide == true ? " · switch sides halfway" : "")"
                               : (it.cue ?? (it.perSide == true ? "Switch sides halfway" : "Breathe")))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                ClockRing(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, size: 270,
                          tint: ready ? Palette.text : Palette.volt, label: ready ? "STARTS IN" : nil, secondsOnly: ready)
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
                    if let label { Text(label).font(.caption.weight(.bold)).tracking(0.6).foregroundStyle(Palette.tertiary) }
                    Text(secondsOnly ? "\(whole)" : Duration.seconds(whole).formatted(.time(pattern: .minuteSecond)))
                        .font(.system(size: size * (secondsOnly ? 0.36 : 0.28), weight: .heavy)).monospacedDigit()
                        .foregroundStyle(Palette.text)
                        .contentTransition(.numericText(countsDown: true))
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
                    Text("CARDIO").font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
                    Label(CardioSection.label(c.modality), systemImage: CardioSection.symbol(c.modality))
                        .font(.largeTitle.weight(.heavy)).foregroundStyle(Palette.text)
                    if let plan = c.plan { Text(plan).font(.headline).foregroundStyle(Palette.text.opacity(0.85)) }
                }
                Text(c.intervals == nil ? "Do it, then log what you did." : "Intervals done. Check the numbers and log it.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                HStack(spacing: 8) {
                    NumberWell(unit: "min", value: binding.minutes, height: height)
                    if let unit { NumberWell(unit: unit.label, value: binding.distance, height: height) }
                    NumberWell(unit: "bpm", value: binding.avgHr, height: height)
                }
                Spacer(minLength: 8)
                Button { model.guide { w, now in w.completeStep(now: now) } } label: { Label("Done", systemImage: "checkmark").font(.title3.weight(.heavy)) }
                    .buttonStyle(PrimaryButtonStyle(height: 72))
                StepFooter()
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
                Image(systemName: "checkmark").font(.system(size: 44, weight: .heavy)).foregroundStyle(Palette.onVolt)
                    .frame(width: 96, height: 96).background(Palette.volt, in: Circle())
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

/// Get ready, then each interval on its own clock: push or ease off, with the target.
struct IntervalStepView: View {
    @Environment(AppModel.self) private var model
    let index: Int

    var body: some View {
        if let w = model.activeWorkout, let g = w.guide, let c = w.cardio[safe: index], let list = c.intervals {
            let ready = g.phase == .ready
            let n = g.interval ?? 0
            let now = list[safe: n]
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text((w.roundName(of: .cardio(index)).map { $0.uppercased() + " · " } ?? "")
                         + (ready ? "GET READY · \(list.count) \(list.count == 1 ? "INTERVAL" : "INTERVALS")" : "INTERVAL \(n + 1) OF \(list.count)"))
                        .font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Palette.voltText)
                    Label(CardioSection.label(c.modality), systemImage: CardioSection.symbol(c.modality))
                        .font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                    if !ready, let now {
                        Text([now.label, now.targetText].compactMap { $0 }.joined(separator: " · "))
                            .font(.largeTitle.weight(.heavy)).foregroundStyle(now.kind == "work" ? Palette.voltText : Palette.text)
                    } else if let first = list.first {
                        Text("First: " + [first.label, first.targetText].compactMap { $0 }.joined(separator: " · "))
                            .font(.headline).foregroundStyle(Palette.secondary)
                    }
                }
                ClockRing(endsAt: g.endsAt, total: g.total, pausedLeft: g.pausedLeft, size: 240,
                          tint: ready ? Palette.text : (now?.kind == "work" ? Palette.volt : Palette.secondary),
                          label: ready ? "STARTS IN" : nil, secondsOnly: ready)
                    .frame(maxWidth: .infinity)
                IntervalStrip(intervals: list, current: ready ? -1 : n)
                if !ready, let next = list[safe: n + 1] {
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
                } else {
                    HStack(spacing: 10) {
                        Menu {
                            Button(role: .destructive) { model.guide { w, now in w.endIntervals(now: now) } } label: {
                                Label("End intervals now", systemImage: "stop.fill")
                            }
                        } label: {
                            Text("End…").font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.stroke) }
                        }
                        Button("Next interval") {
                            guard !model.guideGuarded else { return }
                            model.guide { w, now in w.skipClock(now: now) }
                        }
                        .buttonStyle(SecondaryButtonStyle(height: 56))
                    }
                }
                StepFooter()
            }
        }
    }
}

/// Every interval as a block, width by time, bright for the hard ones.
struct IntervalStrip: View {
    let intervals: [CardioInterval]
    let current: Int

    var body: some View {
        GeometryReader { geo in
            let total = Double(intervals.reduce(0) { $0 + $1.seconds })
            let gaps = CGFloat(max(0, intervals.count - 1)) * 3
            HStack(spacing: 3) {
                ForEach(Array(intervals.enumerated()), id: \.offset) { k, it in
                    let w = max(4, (geo.size.width - gaps) * CGFloat(Double(it.seconds) / max(total, 1)))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(k < current ? Palette.volt.opacity(0.45) : it.kind == "work" ? Palette.volt : Palette.well)
                        .overlay { if k == current { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.text, lineWidth: 2) } }
                        .frame(width: w, height: it.kind == "work" ? 28 : 18)
                        .frame(height: 28, alignment: .bottom)
                }
            }
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Interval \(max(1, current + 1)) of \(intervals.count)")
    }
}
