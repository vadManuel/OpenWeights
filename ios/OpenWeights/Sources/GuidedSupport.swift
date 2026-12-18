import Foundation
import OpenWeightsKit
import SwiftUI
import UserNotifications

/// Guided mode, app side: applies changes to the draft and turns what happened into cues,
/// notifications and the Live Activity.
extension AppModel {
    /// How long a tap that would move on is ignored after the screen changed (guided mode only;
    /// the list has no guard, owner Dec 18).
    static let guideGuardSeconds = 2.0

    /// Applies a guide change. Any change of screen (a tap or the clock running out) briefly
    /// guards the buttons, so a second tap meant for the old screen (a double tap on Start,
    /// landing on Set done) doesn't act on the new one. A tap that would move on again
    /// while guarded is dropped; pausing, ±15 and rating still go through.
    func guide(automatic: Bool = false, _ change: (inout WorkoutDraft, Date) -> [GuideEvent]) {
        guard var w = activeWorkout else { return }
        let now = Date.now
        let before = w.guide
        let events = change(&w, now)
        let moved = w.guide?.phase != before?.phase || w.guide?.current != before?.current
        if moved, !automatic, guideGuarded, now < guideGuardUntil { return }
        if w != activeWorkout { activeWorkout = w }
        if moved {
            // 2 s: hands shake at the gym, and a second tap must not land on the next screen (#34).
            let until = now.addingTimeInterval(Self.guideGuardSeconds)
            guideGuardUntil = until
            guideGuarded = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.guideGuardSeconds))
                if self?.guideGuardUntil == until { self?.guideGuarded = false } // a later guard keeps its own
            }
        }
        for e in events { cue(e, in: w) }
        if w.guide?.endsAt != before?.endsAt || w.guide?.phase != before?.phase || w.guide?.isPaused != before?.isPaused
            || w.guide?.current != before?.current || w.guide?.restTarget != before?.restTarget {
            scheduleGuideNotification(w)
            GuideActivity.update(w, units: units)
            bridgeClockEnd()
            scheduleLivePush() // asleep (a lock-screen button): the cards ahead changed
        }
        // Guided to the end but not saved: one nudge later, in case the phone went in a pocket.
        if w.guide?.phase != before?.phase { w.guide?.phase == .done ? scheduleUnsavedReminder() : cancelUnsavedReminder() }
    }

    // MARK: Pushed cards (#3)

    /// With the app asleep nothing on the phone can change the lock-screen card when a clock
    /// runs out, so the server pushes the cards ahead at their times (server/src/live.ts).
    /// Only while the app isn't in front: in front, it updates the card itself.
    func scheduleLivePush() {
        guard UIApplication.shared.applicationState != .active else { return }
        guard let w = activeWorkout, w.guide != nil, let body = GuideActivity.liveSchedule(w) else { return cancelLivePush() }
        livePushScheduled = true
        let sync = sync
        Task.detached {
            let task = await UIApplication.shared.beginBackgroundTask(withName: "live-push")
            try? await sync.scheduleLive(body)
            await UIApplication.shared.endBackgroundTask(task)
        }
    }

    func cancelLivePush() {
        guard livePushScheduled else { return }
        livePushScheduled = false
        let sync = sync
        Task.detached { try? await sync.cancelLive() }
    }

    /// In the background the app can be suspended before a clock runs out, and then nothing
    /// tells the Dynamic Island the get-ready (or an interval) is over: it sits at 0:00 (#2).
    /// When a clock ends within the ~30 s iOS grants a background task, stay awake until it
    /// does, move on, and update the island; the next short clock is bridged the same way.
    func bridgeClockEnd() {
        guard UIApplication.shared.applicationState != .active, let g = activeWorkout?.guide, !g.isPaused,
              let end = g.endsAt else { return ClockBridge.finish() }
        let wait = end.timeIntervalSinceNow
        guard wait > 0, wait < 25 else { return ClockBridge.finish() }
        ClockBridge.begin()
        let token = UUID()
        ClockBridge.waiting = token
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait + 0.3))
            guard ClockBridge.waiting == token else { return }
            self?.guideTick() // updates the island, and bridges the next clock if it's short
            if ClockBridge.waiting == token { ClockBridge.finish() }
        }
    }

    /// The clock's tick. Most ticks only note which second has had its pip: that note is kept
    /// aside (cuedShadow), and the workout is written only when something else changes (a
    /// clock runs out), so screens showing the workout (the list) don't redraw every second.
    func guideTick() {
        guard let before = activeWorkout, let g = before.guide else { return }
        var probe = before
        if let shadow = cuedShadow, shadow.end == (g.restUpAt ?? g.endsAt) { probe.guide?.cued = shadow.cued }
        let events = probe.tick(now: .now)
        cuedShadow = (probe.guide?.restUpAt ?? probe.guide?.endsAt, probe.guide?.cued)
        var quiet = probe
        quiet.guide?.cued = before.guide?.cued
        if quiet == before {
            for e in events { cue(e, in: before) }
        } else {
            guide(automatic: true) { w, _ in w = probe; return events }
        }
    }

    /// Next interval, with Undo for a few seconds: one tap cuts an interval short, so a
    /// mis-tap mid-sprint can be taken back with the time that interval has left (#17).
    /// No Undo when there's too little left to be worth it; the toast goes before Undo would.
    func nextInterval() {
        guard let before = activeWorkout, let g = before.guide, g.phase == .interval, let n = g.interval,
              case let .cardio(k)? = before.guideStep, let it = before.cardio[k].intervals?[safe: n] else { return }
        let left = max(0, (g.endsAt ?? .now).timeIntervalSinceNow)
        guide { w, now in w.skipClock(now: now) }
        guard left >= 4 else { return }
        let text = "\(it.label) skipped"
        message = text
        AccessibilityNotification.Announcement(text).post()
        undo = { [weak self] in
            guard let self else { return }
            var restored = false
            self.guide { w, now in restored = w.restoreInterval(before, now: now); return [] }
            self.message = nil
            guard restored, let end = self.activeWorkout?.guide?.endsAt else { return }
            let secs = Int(end.timeIntervalSinceNow.rounded())
            CuePlayer.shared.play(.go, say: "Back to \(it.label.lowercased()), \(Self.spoken(seconds: secs)).")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        // Gone 3 s before the interval would run out, at most the usual 6 s.
        let shown = min(6, left - 3)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(shown))
            if self?.message == text { self?.message = nil }
        }
    }


    /// Ticks the guided clock four times a second for as long as guided mode runs. In the
    /// background it keeps going only while the cue player holds audio open.
    func startGuideTicker() {
        guard guideTicker == nil else { return }
        guideTicker = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.activeWorkout?.guide != nil {
                self.guideTick()
                try? await Task.sleep(for: .seconds(self.nextTickIn()))
            }
            self?.guideTicker = nil
        }
    }

    /// Ticks land on the clock's quarter seconds (counted back from its end), so "2" and
    /// its pip come exactly when the number changes. Near a countdown the cue player
    /// warms up first, so the first pip doesn't wait for the music to dip.
    func nextTickIn() -> Double {
        guard let g = activeWorkout?.guide, !g.isPaused, let end = g.restUpAt ?? g.endsAt else { return 0.25 }
        let left = end.timeIntervalSinceNow
        if left > 3, left < 4.5 { CuePlayer.shared.warmUp() }
        guard left > 0 else { return 0.25 }
        let toQuarter = left.truncatingRemainder(dividingBy: 0.25)
        return toQuarter < 0.02 ? toQuarter + 0.25 + 0.005 : toQuarter + 0.005
    }

    /// Locked or in the background: keep cues playing if there's anyone to hear them.
    func sceneChanged(_ phase: ScenePhase) {
        guard let w = activeWorkout, let g = w.guide, g.phase != .done else {
            CuePlayer.existing?.keepAlive(false) // no workout: don't make a player (it would touch audio)
            return
        }
        let player = CuePlayer.shared
        switch phase {
        case .background:
            player.keepAlive((player.soundsOn || player.voiceOn) && player.canPlayAudio)
            scheduleGuideNotification(w) // silent if the app will cue it itself
            bridgeClockEnd()
            scheduleLivePush()
        case .active:
            ClockBridge.finish()
            cancelLivePush()
            player.keepAlive(false)
            startGuideTicker()
            guideTick()
        default: break
        }
    }

    /// Starts guided mode on the open workout, or picks up where it was. A rest the list
    /// started carries on in guided mode, before the next set.
    func enterGuide() {
        showingList = false
        startGuideTicker()
        let rest = activeWorkout?.restEndsAt.map { ($0, restTotal ?? $0.timeIntervalSinceNow) }
        endRest()
        guide(automatic: true) { w, now in
            if w.guide == nil { return w.startGuide(now: now) }
            let events = w.resyncGuide(now: now)
            if let (end, total) = rest { w.continueRest(until: end, total: total, now: now) }
            return w.guide?.phase == .rest ? [] : events
        }
    }

    /// A set ticked or unticked in the list while guided mode runs. Unticking one before
    /// where guided is takes guided back to it (the undo for an accidental Set done);
    /// ticking one makes it the set the rest screen's Edit opens.
    func listToggled(item i: Int, set j: Int, done: Bool) {
        guard activeWorkout?.guide != nil else { return }
        guide(automatic: true) { w, now in
            if done { w.noteLogged(.set(item: i, set: j), at: now); return [] }
            _ = w.rewind(to: .set(item: i, set: j), now: now)
            return [] // no cue: you're looking at the list
        }
    }

    // MARK: Cues

    func cue(_ event: GuideEvent, in w: WorkoutDraft) {
        let player = CuePlayer.shared
        switch event {
        case .go(let newExercise):
            player.play(.go, say: w.spokenStep(newExercise: newExercise, units: units))
            flashCue(Palette.accent)
        case let .rest(seconds, roundDone):
            if seconds == 0 {
                // On to another exercise: no clock, it waits for Continue.
                player.play(.rest, say: w.nextLine(units: units).map { "Next: \($0). Continue when you're ready." } ?? "Continue when you're ready.")
            } else {
                let rest = Self.spoken(seconds: seconds)
                player.play(.rest, say: roundDone ? "Round done. Rest, \(rest)." : "Rest, \(rest).")
            }
            flashCue(Palette.secondary)
        case .getReady:
            var text: String?
            if case let .set(i, j)? = w.guideStep {
                let secs = w.items[i].sets[j].targetTimeS ?? w.items[i].sets[j].timeS ?? 30
                text = w.items[i].twoSides
                    ? "\(w.items[i].name), \(Self.spoken(seconds: secs)) each side. Left side first. Get ready."
                    : "\(w.items[i].name), \(Self.spoken(seconds: secs)). Get ready."
            }
            player.play(.rest, say: text)
        case .rested:
            // The planned rest before another exercise is up; it still waits for Continue.
            player.play(.go, say: "Rested. Continue when you're ready.")
            flashCue(Palette.accent)
            GuideActivity.update(w, units: units) // the island's countdown turns into Rested
        case .tenLeft: player.play(.tenLeft)
        case .pip: player.play(.pip)
        case .halfway(let sides): player.play(.switchSides, say: sides ? "Switch sides." : "Halfway.")
        case .secondSide:
            player.play(.go, say: "Go.")
            flashCue(Palette.accent)
        case let .interval(index, push):
            var text: String?
            if case let .cardio(k)? = w.guideStep, let it = w.cardio[k].intervals?[safe: index] {
                text = [it.label, it.targetText, Self.spoken(seconds: it.seconds)].compactMap { $0 }.joined(separator: ". ") + "."
            }
            player.play(push ? .go : .rest, say: text)
            flashCue(push ? Palette.accent : Palette.secondary)
        case .intervalsDone:
            let single = { if case let .cardio(k)? = w.guideStep { return w.cardio[k].intervals?.count == 1 }; return false }()
            player.play(.rest, say: single ? "Time. Log it." : "Intervals done.")
        case .done:
            player.play(.done, say: "Workout done.")
            flashCue(Palette.accent)
            CuePlayer.shared.keepAlive(false)
        }
    }

    private func flashCue(_ color: Color) {
        guard UserDefaults.standard.bool(forKey: CueSettings.flash) else { return }
        flash = color
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            self.flash = nil
        }
    }

    /// "90 seconds", "2 minutes", "2 minutes 30".
    static func spoken(seconds s: Int) -> String {
        if s < 60 { return "\(s) seconds" }
        let m = s / 60, r = s % 60
        let min = m == 1 ? "1 minute" : "\(m) minutes"
        return r == 0 ? min : "\(min) \(r)"
    }

    // MARK: Locked phone

    /// When the clock runs out with the app in the background, a notification carries the cue.
    func scheduleGuideNotification(_ w: WorkoutDraft) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["guide"])
        guard let g = w.guide, !g.isPaused, let end = g.endsAt ?? g.restUpAt, end.timeIntervalSinceNow > 1 else { return }
        let content = UNMutableNotificationContent()
        // With audio held open in the background the app plays its own cue; don't double it.
        content.sound = CuePlayer.shared.keepingAlive ? nil : .default
        content.interruptionLevel = .timeSensitive
        switch g.phase {
        case .rest:
            content.title = "Rest's up"
            content.body = w.nextLine(units: units).map { "Next: \($0)" } ?? "Time for your next set."
        case .ready:
            content.title = "Go"
            switch w.guideStep {
            case let .set(i, _)?: content.body = w.items[i].name
            case let .cardio(k)?: content.body = CardioSection.label(w.cardio[k].modality)
            case nil: content.body = "Start."
            }
        case .interval:
            guard case let .cardio(k)? = w.guideStep, let n = g.interval, let list = w.cardio[k].intervals else { return }
            if let next = list[safe: n + 1] {
                content.title = next.label
                content.body = [next.targetText, Duration.seconds(next.seconds).formatted(.time(pattern: .minuteSecond))].compactMap { $0 }.joined(separator: " · ")
            } else if list.count == 1 {
                content.title = "Time's up"
                content.body = "Log your \(CardioSection.label(w.cardio[k].modality).lowercased())."
            } else {
                content.title = "Intervals done"
                content.body = "Log your \(CardioSection.label(w.cardio[k].modality).lowercased())."
            }
        case .hold:
            content.title = "Time"
            content.body = "Set done. Open OpenWeights for what's next."
        default: return
        }
        let interval = end.timeIntervalSinceNow
        Task {
            guard await AppModel.mayNotify() else { return }
            try? await center.add(UNNotificationRequest(identifier: "guide", content: content,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)))
        }
    }

    func clearGuideNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["guide"])
    }
}

// MARK: Words for steps

extension WorkoutDraft {
    /// Which exercise (1-based) a step belongs to, counting a superset as one, and how many.
    func exercisePosition(of step: GuideStep?) -> (Int, Int) {
        let units = self.units
        let n = units.firstIndex { unit in
            switch (unit, step) {
            case let (.group(g), .set(i, _)?): g.contains(i)
            case let (.cardio(k), .cardio(c)?): k == c
            default: false
            }
        }
        return ((n ?? units.count - 1) + 1, units.count)
    }

    /// "Warm-up" or "Cool-down" for a step in an optional round.
    func roundName(of step: GuideStep?) -> String? {
        step.flatMap { phase(of: $0) }.map { $0 == "warmup" ? "Warm-up" : "Cool-down" }
    }

    /// "Set 2 of 4", "Set 4 of 4, last set", "Superset A, round 2 of 3".
    func setLabel(item i: Int, set j: Int) -> String {
        let groups = displayGroups
        if let run = groups.first(where: { $0.contains(i) }), run.count > 1 {
            let letter = WorkoutView.letter(for: run, in: groups)
            let rounds = run.map { items[$0].sets.count }.max() ?? 0
            let kind = roundName(of: .set(item: i, set: j)) ?? (items[i].groupKind == "circuit" ? "Circuit \(letter)" : "Superset \(letter)")
            return "\(kind), round \(j + 1) of \(rounds)"
        }
        let n = items[i].sets.count
        if let round = roundName(of: .set(item: i, set: j)) { return "\(round), \(n > 1 ? "set \(j + 1) of \(n)" : "optional")" }
        let kind = items[i].sets[j].kind.flatMap { $0 == "working" ? nil : $0 }
        return ["Set \(j + 1) of \(n)", kind, j == n - 1 && n > 1 ? "last set" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// "280 × 5", "+20 × 8", "12 reps", "0:45", "100 · 40 m".
    func hero(item i: Int, set j: Int) -> (main: String, unit: String?) {
        let s = items[i].sets[j]
        let load = s.load.map { TrainingMath.number(items[i].shown($0)) }
        switch items[i].measure(of: s) {
        case .loadTime:
            let t = Duration.seconds(s.timeS ?? s.targetTimeS ?? 0).formatted(.time(pattern: .minuteSecond))
            if let l = s.load, l != 0 { return ("\(t) · \(TrainingMath.number(items[i].shown(l)))", nil) }
            return (t, nil)
        case .loadReps: return ("\(load ?? "–") × \(s.reps.map(String.init) ?? "–")", nil)
        case .bodyweight:
            if let l = s.load, l != 0 { return ("\(l > 0 ? "+" : "")\(TrainingMath.number(l)) × \(s.reps.map(String.init) ?? "–")", nil) }
            return ("\(s.reps.map(String.init) ?? "–")", "reps")
        case .reps: return ("\(s.reps.map(String.init) ?? "–")", "reps")
        case .time: return (Duration.seconds(s.timeS ?? s.targetTimeS ?? 0).formatted(.time(pattern: .minuteSecond)), nil)
        case .loadDistance: return ("\(load ?? "–") · \(TrainingMath.number(s.distanceM ?? 0)) m", nil)
        }
    }

    /// The next step in words, for rest screens and notifications: "Back Squat · 280 × 5".
    func nextLine(units: Units) -> String? {
        switch guideStep {
        case let .set(i, j)?: return "\(items[i].name) · \(hero(item: i, set: j).main)"
        case let .cardio(k)?: return CardioSection.label(cardio[k].modality)
        case nil: return nil
        }
    }

    /// A set in words, for the rest screen's "Next": "Hold 40 s with 10 lb dumbbells",
    /// "8 reps with 30 lb dumbbells", "185 lb × 8 · each side 45, 25". Plates only when asked
    /// (the load changes), since an unchanged bar is already loaded.
    func setInWords(item i: Int, set j: Int, unit: String, plates: Bool) -> String {
        let it = items[i], s = it.sets[j]
        let reps = s.reps.map(String.init) ?? s.targetReps?.label ?? "–"
        let repWord = (s.reps == 1 ? "rep" : "reps") + (it.perSide == true ? " each \(it.sideWord)" : "")
        let weight = { (x: Double) in "\(TrainingMath.number(x)) \(unit)" }
        let held = Self.heldWords
        let gear = gearInWords(item: i, set: j, unit: unit)
        let unit = it.shownUnit(unit)
        var line: String
        switch it.measure(of: s) {
        case .time, .loadTime:
            line = "Hold \(held(s.timeS ?? s.targetTimeS ?? 0))" + (gear.map { " with \($0)" } ?? "")
        case .loadReps:
            switch it.implement {
            case .dumbbells?, .kettlebells?, .bells?: line = "\(reps) \(repWord)" + (gear.map { " with \($0)" } ?? "")
            default: line = "\(gear ?? "–") × \(reps)" + (it.perSide == true ? " each \(it.sideWord)" : "")
            }
        case .bodyweight:
            let l = s.load ?? 0
            if it.assisted == true, s.load != nil { line = "\(reps) \(repWord) with \(weight(abs(l))) of help" }
            else if l > 0 { line = "\(reps) \(repWord) with \(weight(l)) on a belt" }
            else { line = "\(reps) \(repWord)" }
        case .reps:
            line = "\(reps) \(repWord)"
        case .loadDistance:
            line = "\(TrainingMath.number(s.distanceM ?? 0)) m" + (gear.map { " with \($0)" } ?? "")
        }
        if plates, let l = s.load, let imp = it.implement, let p = LoadResolver.platesPerSide(load: l, implement: imp), !p.isEmpty {
            line += " · each side " + p.map { TrainingMath.number($0) }.joined(separator: ", ")
        }
        return line
    }

    /// "40 s", "1:30": a hold's length in words.
    static func heldWords(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) s" : Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    /// What's in your hands: "10 lb dumbbells", "a 16 kg kettlebell", "185 lb". Nil with no load.
    func gearInWords(item i: Int, set j: Int, unit: String) -> String? {
        let it = items[i]
        guard let l = it.sets[j].load, l != 0 else { return nil }
        let weight = "\(TrainingMath.number(it.shown(l))) \(it.shownUnit(unit))"
        switch it.implement {
        case .dumbbells?: return it.oneDumbbell ? "a \(weight) dumbbell" : "\(weight) dumbbells"
        case .kettlebells?, .bells?: return "a \(weight) kettlebell"
        case .plateLoaded(nil, _)?: return "\(weight) of plates"
        default: return weight
        }
    }

    /// What the voice says when a step starts.
    func spokenStep(newExercise: Bool, units: Units) -> String? {
        let unit = units.load == .kg ? "kilos" : "pounds"
        switch guideStep {
        case let .set(i, j)?:
            let s = items[i].sets[j]
            var parts: [String] = []
            let grouped = items[i].groupKind != nil
            parts.append(newExercise || grouped ? (grouped ? items[i].name : "Next: \(items[i].name)") : "Set \(j + 1) of \(items[i].sets.count)")
            switch items[i].measure(of: s) {
            case .loadReps, .loadDistance:
                let said = items[i].mark.map { $0.unit == "kg" ? "kilos" : "pounds" } ?? unit
                if let l = s.load { parts.append("\(TrainingMath.number(items[i].shown(l))) \(said)") }
                if let r = s.reps { parts.append("\(r) reps") }
            case .bodyweight, .reps:
                if let r = s.reps { parts.append("\(r) reps") }
            case .time, .loadTime:
                return nil // the get-ready said it
            }
            return parts.joined(separator: ". ") + "."
        case let .cardio(k)?:
            return "\(CardioSection.label(cardio[k].modality))." + (cardio[k].plan.map { " \($0)" } ?? "")
        case nil:
            return nil
        }
    }

    /// The rest that follows a set, in words: "Then 2:00 rest".
    func restAfterLine(item i: Int, set j: Int) -> String? {
        let run = displayGroups.first { $0.contains(i) } ?? [i]
        let lastInRound = run.last { j < items[$0].sets.count } == i
        let rest = run.count > 1 ? (lastInRound ? items[i].roundRestS ?? items[i].restS : items[i].restBetweenS) : items[i].restS
        // In a superset: who's next, so you know where to walk.
        let letter = run.count > 1 ? WorkoutView.letter(for: run, in: displayGroups) : ""
        let nextInRound = run.firstIndex(of: i).flatMap { n in run[(n + 1)...].first { j < items[$0].sets.count } }
        let roundsLeft = run.contains { j + 1 < items[$0].sets.count }
        let firstName = run.first.map { "\(letter)1 \(items[$0].name)" } ?? ""
        guard let rest, rest > 0 else {
            guard run.count > 1 else { return nil }
            if let k = nextInRound, let n = run.firstIndex(of: k) { return "Then straight to \(letter)\(n + 1) \(items[k].name)" }
            return roundsLeft ? "Then straight into round \(j + 2), starting with \(firstName)" : nil
        }
        let clock = Duration.seconds(rest).formatted(.time(pattern: .minuteSecond))
        if run.count > 1 && lastInRound {
            return roundsLeft ? "Then \(clock) rest, and round \(j + 2) starts with \(firstName)" : "Then \(clock) rest: last round done"
        }
        return "Then \(clock) rest"
    }
}

// MARK: Minimized workout

/// The running workout in the tab bar's accessory, like Now Playing: tap to open it.
struct WorkoutAccessory: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let w = model.activeWorkout {
            let g = w.guide
            HStack(spacing: 10) {
                if let end = g?.endsAt, let total = g?.total {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, end.timeIntervalSince(ctx.date))
                        ZStack {
                            Circle().stroke(Palette.text.opacity(0.2), lineWidth: 3)
                            Circle().trim(from: 0, to: min(1, left / max(total, 1)))
                                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        }
                        .frame(width: 26, height: 26)
                    }
                } else {
                    Image(systemName: g?.isPaused == true ? "pause.fill" : "figure.strengthtraining.traditional")
                        .foregroundStyle(Palette.accentText).frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title(w)).font(.subheadline.weight(.bold)).lineLimit(1)
                    if placement != .inline, let sub = subtitle(w) {
                        Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let g, g.phase != .done {
                    Button {
                        model.guide { w, now in
                            if w.guide?.isPaused == true { w.resumeGuide(now: now) } else { w.pauseGuide(now: now) }
                            return []
                        }
                    } label: { Image(systemName: g.isPaused ? "play.fill" : "pause.fill").frame(width: 36, height: 36) }
                    .accessibilityLabel(g.isPaused ? "Resume" : "Pause")
                }
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture { model.workoutOpen = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the workout")
        }
    }

    func title(_ w: WorkoutDraft) -> String {
        guard let g = w.guide else { return w.name }
        if g.isPaused { return "Paused · \(w.name)" }
        switch g.phase {
        case .rest:
            guard let end = g.endsAt else { return "Up next · \(w.name)" } // waits for Continue
            let left = Duration.seconds(Int(max(0, end.timeIntervalSinceNow).rounded(.up))).formatted(.time(pattern: .minuteSecond))
            return "Rest \(left) · \(w.name)"
        case .done: return "Done · \(w.name)"
        default: return w.nextLine(units: .metric) ?? w.name
        }
    }

    func subtitle(_ w: WorkoutDraft) -> String? {
        guard let g = w.guide else { return "\(w.doneSetCount) of \(w.plannedSetCount) sets" }
        switch g.phase {
        case .rest: return w.nextLine(units: .metric).map { "Next: \($0)" }
        default: return "\(w.doneSetCount) of \(w.plannedSetCount) sets"
        }
    }
}


extension String {
    /// "SET 2 OF 3 · LAST SET" → "Set 2 of 3 · last set"
    var sentenceCased: String { prefix(1).uppercased() + dropFirst().lowercased() }
    /// "Set 2 of 4" → "set 2 of 4", for a label after a prefix.
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
    func capitalizedIf(_ yes: Bool) -> String { yes ? prefix(1).uppercased() + dropFirst() : self }
}

/// The background task that keeps the app awake to the end of a short clock (#2).
@MainActor
enum ClockBridge {
    static var task: UIBackgroundTaskIdentifier = .invalid
    static var waiting: UUID?

    static func begin() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "guide-clock") { finish() }
    }

    static func finish() {
        waiting = nil
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
