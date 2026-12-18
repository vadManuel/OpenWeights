import Foundation

/// Guided mode: the workout one step at a time. A set, then its rest, then the next set;
/// supersets and circuits round by round; timed sets after a 10-second get-ready.
///
/// All of it is state in the draft, driven by absolute times, so it survives the app being
/// suspended or relaunched: `tick(now:)` catches up on clocks that ran out in the meantime.
/// Mutations return `GuideEvent`s for the app to turn into sounds, speech and haptics.

/// One step in guided order.
public enum GuideStep: Equatable, Sendable {
    case set(item: Int, set: Int)
    case cardio(Int)
}

public struct GuideState: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable {
        case set      // do the set, then tap Set done
        case rest     // rest before `current`
        case ready    // 10-second get-ready before a timed set
        case hold     // a timed set is running
        case cardio   // log a cardio block
        case interval // a cardio interval is running (`interval` says which)
        case done     // nothing left (with `rate` set: the plan's last lift is asked about before Finish)
    }

    /// The set (or cardio block) being done, or coming next during a rest. By id, so
    /// adding or removing exercises in the list doesn't move it.
    public var current: UUID?
    public var phase: Phase
    /// When the clock in front of the user runs out (rest, ready, hold).
    public var endsAt: Date?
    /// The clock's full length, for the ring.
    public var total: Double?
    /// When the current step or rest began ("Rested 2:08").
    public var since: Date
    /// When the running hold began, for stopping early.
    public var heldFrom: Date?
    /// While paused: when, and how much was left on the clock.
    public var pausedAt: Date?
    public var pausedLeft: Double?
    public var pausedSeconds: Double
    /// The set logged last (shown and editable during the rest), and when: the start of
    /// the rest actually taken before the next set ("Rested 2:42").
    public var lastLogged: UUID?
    public var lastLoggedAt: Date?
    /// Exercises (item ids) to ask "how many more could you have done?" about in this rest,
    /// or, when `done`, about the last lift before Finish.
    public var rate: [UUID]?

    /// Done, but still asking about the last lift: the "Plan done" screen, before Finish.
    public var isWrappingUp: Bool { phase == .done && rate != nil }
    /// The last whole second a countdown cue was sent for.
    public var cued: Int?
    /// Which cardio interval is running.
    public var interval: Int?
    /// Before another exercise: the planned rest, counted down on screen. It has no `endsAt`,
    /// so nothing moves on by itself: when it's up the screen says so and keeps counting.
    public var restTarget: Double?

    public var isPaused: Bool { pausedAt != nil }

    /// When the planned rest before another exercise is up (nil for timed rests and no plan).
    public var restUpAt: Date? {
        guard phase == .rest, endsAt == nil, pausedLeft == nil, let restTarget else { return nil }
        return since.addingTimeInterval(restTarget)
    }

    public init(phase: Phase, current: UUID?, since: Date) {
        self.phase = phase; self.current = current; self.since = since; pausedSeconds = 0
    }
}

public enum GuideEvent: Equatable, Sendable {
    /// A set, hold or cardio block starts. `newExercise`: move to a different station.
    case go(newExercise: Bool)
    /// Rest begins. `roundDone`: the end of a superset or circuit round. `seconds` 0: moving
    /// on to another exercise, which waits for the user (no clock).
    case rest(seconds: Int, roundDone: Bool)
    /// The planned rest before another exercise is up. Nothing moves on: it waits for Continue.
    case rested
    /// The 10-second get-ready before a timed set.
    case getReady
    case tenLeft
    /// 3, 2, 1.
    case pip(Int)
    /// Halfway through a hold; `switchSides` for one-sided exercises.
    case halfway(switchSides: Bool)
    /// A one-side stretch's second side starts (after the switch).
    case secondSide
    /// A cardio interval starts. `push`: harder than the one before (or the first).
    case interval(index: Int, push: Bool)
    /// The last cardio interval ended; log the block.
    case intervalsDone
    case done
}

/// The answer to "how many more could you have done?" after an exercise's last set.
public enum RepsLeft: Int, Codable, Sendable, CaseIterable {
    case noneLeft = 0, oneOrTwo, threePlus

    /// Stored as RPE so the strength estimate can use it (RPE = 10 − reps in reserve).
    public var rpe: Double {
        switch self { case .noneLeft: 10; case .oneOrTwo: 8.5; case .threePlus: 7 }
    }

    public init?(rpe: Double?) {
        guard let rpe else { return nil }
        self = rpe >= 9.5 ? .noneLeft : rpe >= 8 ? .oneOrTwo : .threePlus
    }
}

extension WorkoutDraft {
    public static let getReadySeconds: Double = 10
    /// Warm-up and cool-down moves flow quicker: a short lead-in instead.
    public static let roundGetReadySeconds: Double = 5

    /// Every set and cardio block in guided order: the warm-up round, the workout, the
    /// cool-down round; straight sets in order, supersets and circuits round by round.
    public var guideSteps: [GuideStep] {
        var steps: [GuideStep] = []
        for unit in units {
            switch unit {
            case .group(let group):
                let rounds = group.map { items[$0].sets.count }.max() ?? 0
                if group.count == 1 {
                    steps += items[group[0]].sets.indices.map { .set(item: group[0], set: $0) }
                } else {
                    for r in 0..<rounds { for i in group where r < items[i].sets.count { steps.append(.set(item: i, set: r)) } }
                }
            case .cardio(let k):
                steps.append(.cardio(k))
            }
        }
        return steps
    }

    /// The warm-up round or cool-down round a step belongs to, or nil for the workout itself.
    public func phase(of step: GuideStep) -> String? {
        switch step {
        case let .set(i, _): items[i].phase
        case let .cardio(k): cardio[k].phase
        }
    }

    /// Skips what's left of the optional round the current step is in, and moves on.
    public mutating func skipRound(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, let step = guideStep, let round = phase(of: step) else { return [] }
        for s in guideSteps where phase(of: s) == round && isPending(s) {
            switch s {
            case let .set(i, j): items[i].sets[j].skipped = true
            case let .cardio(k): cardio[k].skipped = true
            }
        }
        guard let next = nextPending(after: guideIndex) else { return finishGuide(at: now) }
        return goTo(next, at: now, from: step)
    }

    public func id(of step: GuideStep) -> UUID {
        switch step {
        case let .set(i, j): items[i].sets[j].id
        case let .cardio(k): cardio[k].id
        }
    }

    /// The current guided step, resolved from its id.
    public var guideStep: GuideStep? {
        guard let id = guide?.current else { return nil }
        return guideSteps.first { self.id(of: $0) == id }
    }

    public var guideIndex: Int? {
        guard let id = guide?.current else { return nil }
        return guideSteps.firstIndex { self.id(of: $0) == id }
    }

    public func isPending(_ step: GuideStep) -> Bool {
        switch step {
        case let .set(i, j): !items[i].sets[j].done && items[i].sets[j].skipped != true
        case let .cardio(k): !cardio[k].done && cardio[k].skipped != true
        }
    }

    /// The next step still to do after position `k` (wrapping to earlier ones left behind).
    func nextPending(after k: Int?) -> GuideStep? {
        let steps = guideSteps
        let start = (k ?? -1) + 1
        return steps[min(start, steps.count)...].first(where: isPending) ?? steps.first(where: isPending)
    }

    /// The set logged last, if it still exists.
    public var lastLoggedStep: GuideStep? {
        guard let id = guide?.lastLogged else { return nil }
        return guideSteps.first { self.id(of: $0) == id }
    }

    // MARK: Driving it

    /// Starts guided mode at the first set not done. Does nothing if it's already running.
    public mutating func startGuide(now: Date) -> [GuideEvent] {
        guard guide == nil else { return [] }
        guard let first = nextPending(after: nil) else {
            guide = GuideState(phase: .done, current: nil, since: now)
            return [.done]
        }
        guide = GuideState(phase: .set, current: id(of: first), since: now)
        let events = enter(first, at: now)
        return events.isEmpty ? [.go(newExercise: true)] : events
    }

    /// Set done (or cardio done): log it, then rest or move on.
    public mutating func completeStep(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, let step = guideStep else { return [] }
        switch (g.phase, step) {
        case let (.set, .set(i, j)), let (.ready, .set(i, j)):
            items[i].sets[j].fillFromTarget()
            items[i].sets[j].done = true
        case let (.hold, .set(i, j)):
            let held = Int(now.timeIntervalSince(g.heldFrom ?? now).rounded())
            items[i].sets[j].timeS = max(1, held)
            items[i].sets[j].fillFromTarget()
            items[i].sets[j].done = true
        case let (.cardio, .cardio(k)):
            cardio[k].done = true
        default:
            return []
        }
        let lastLoggedId = id(of: step)
        guide?.lastLogged = lastLoggedId
        guide?.lastLoggedAt = now
        return advance(from: step, at: now)
    }

    /// Passes over the current set without logging it.
    public mutating func skipStep(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, let step = guideStep, g.phase != .rest, g.phase != .done else { return [] }
        switch step {
        case let .set(i, j): items[i].sets[j].skipped = true
        case let .cardio(k): cardio[k].skipped = true
        }
        if let rest = restAfterSkipping(step, at: now) { return rest }
        guard let next = nextPending(after: guideIndex) else { return finishGuide(at: now) }
        return goTo(next, at: now, from: step)
    }

    /// Skips the rest of the current exercise's sets: none of them are logged.
    public mutating func skipExercise(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, let step = guideStep, case let .set(i, _) = step, g.phase != .rest, g.phase != .done else { return [] }
        for j in items[i].sets.indices where isPending(.set(item: i, set: j)) { items[i].sets[j].skipped = true }
        if let rest = restAfterSkipping(step, at: now) { return rest }
        guard let next = nextPending(after: guideIndex) else { return finishGuide(at: now) }
        return goTo(next, at: now, from: step)
    }

    /// A move of a superset or circuit was skipped right after its partner was done in the
    /// same round: rest as if that partner had ended the round.
    mutating func restAfterSkipping(_ step: GuideStep, at t: Date) -> [GuideEvent]? {
        guard case let .set(i, j) = step, items[i].groupKind != nil,
              let run = displayGroups.first(where: { $0.contains(i) }), run.count > 1,
              case let .set(k, r)? = lastLoggedStep, run.contains(k), r == j, items[k].sets[r].done else { return nil }
        return advance(from: .set(item: k, set: r), at: t)
    }

    /// Back one step, to look at or redo it. Nothing is unticked.
    public mutating func previousStep(now: Date) -> [GuideEvent] {
        guard guide?.isPaused == false, let k = guideIndex, k > 0 else { return [] }
        let prev = guideSteps[k - 1]
        let currentId = id(of: prev)
        guide?.current = currentId
        let phase: GuideState.Phase = { if case .cardio = prev { return .cardio } else { return .set } }()
        guide?.phase = phase
        guide?.endsAt = nil; guide?.total = nil; guide?.heldFrom = nil; guide?.rate = nil; guide?.cued = nil; guide?.restTarget = nil
        guide?.since = now
        return []
    }

    /// Rest is over early, or the get-ready is skipped.
    public mutating func skipClock(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, g.phase == .rest || g.phase == .ready || g.phase == .interval else { return [] }
        return expire(at: now)
    }

    /// Undo for Next interval (#17): puts back the interval that was cut short, with the time
    /// it has left now (the clock kept running), and the block as it was. Only while that
    /// interval still has time left and the guide hasn't moved on to another block or paused.
    @discardableResult
    public mutating func restoreInterval(_ before: WorkoutDraft, now: Date) -> Bool {
        guard let old = before.guide, old.phase == .interval, let end = old.endsAt, end > now,
              let g = guide, !g.isPaused, g.current == old.current,
              case let .cardio(k)? = before.guideStep, cardio.indices.contains(k), before.cardio.indices.contains(k) else { return false }
        guide = old
        guide?.cued = nil
        cardio[k] = before.cardio[k]
        return true
    }

    /// Stop a running hold now and log what was held.
    public mutating func stopHold(now: Date) -> [GuideEvent] {
        guard guide?.phase == .hold else { return [] }
        return completeStep(now: now)
    }

    /// Ends a cardio block's intervals now, keeping the time done, and moves on to logging it.
    public mutating func endIntervals(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, g.phase == .interval, case let .cardio(k)? = guideStep else { return [] }
        let minutes = now.timeIntervalSince(g.heldFrom ?? now) / 60
        cardio[k].minutes = (minutes * 10).rounded() / 10
        return toCardioLog(at: now)
    }

    /// How long the cardio block on screen has run, without pauses. Nil on other steps.
    public func cardioElapsed(at now: Date) -> Double? {
        guard let g = guide, g.phase == .cardio else { return nil }
        return max(0, (g.pausedAt ?? now).timeIntervalSince(g.since))
    }

    /// Seconds paused so far, counting a pause still running at `now`.
    public func pausedSeconds(at now: Date) -> Double? {
        guard let g = guide else { return nil }
        let total = g.pausedSeconds + (g.pausedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        return total > 0 ? total : nil
    }

    /// Adds (or with a negative value, takes) seconds from the running clock.
    public mutating func extendClock(by seconds: Double, now: Date) {
        guard let g = guide, !g.isPaused else { return }
        // Before another exercise: move the planned rest. Once it's up, +15 counts on from now.
        if g.phase == .rest, g.endsAt == nil, let target = g.restTarget {
            let elapsed = now.timeIntervalSince(g.since)
            guide?.restTarget = max(elapsed + 1, max(target, elapsed) + seconds)
            guide?.cued = nil
            return
        }
        guard let end = g.endsAt else { return }
        let new = max(now.addingTimeInterval(1), max(end, now).addingTimeInterval(seconds))
        guide?.total = max(1, (g.total ?? 0) + new.timeIntervalSince(end))
        guide?.endsAt = new
        guide?.cued = nil
    }

    public mutating func pauseGuide(now: Date) {
        guard let g = guide, !g.isPaused, g.phase != .done else { return }
        guide?.pausedAt = now
        guide?.pausedLeft = g.endsAt.map { max(0, $0.timeIntervalSince(now)) }
        guide?.endsAt = nil
    }

    public mutating func resumeGuide(now: Date) {
        guard let g = guide, let at = g.pausedAt else { return }
        guide?.pausedSeconds += now.timeIntervalSince(at)
        guide?.endsAt = g.pausedLeft.map { now.addingTimeInterval(max(1, $0)) }
        if let held = g.heldFrom { guide?.heldFrom = held.addingTimeInterval(now.timeIntervalSince(at)) }
        // A cardio block's clock counts up from `since`: the pause doesn't count.
        if g.phase == .cardio || (g.phase == .rest && g.pausedLeft == nil) { guide?.since = g.since.addingTimeInterval(now.timeIntervalSince(at)) }
        guide?.pausedAt = nil
        guide?.pausedLeft = nil
        guide?.cued = nil
    }

    /// Records "how many more could you have done?" on the last logged set of each exercise
    /// being asked about. Nil clears it.
    public mutating func rate(_ left: RepsLeft?) {
        for itemId in guide?.rate ?? [] {
            guard let i = items.firstIndex(where: { $0.id == itemId }),
                  let j = items[i].sets.lastIndex(where: \.done) else { continue }
            items[i].sets[j].rpe = left?.rpe
        }
    }

    /// The answer given so far for this rest's question, if any.
    public var currentRating: RepsLeft? {
        guard let itemId = guide?.rate?.first else { return nil }
        return rating(of: itemId)
    }

    /// Records the answer for one exercise of this rest's question (supersets ask per exercise).
    public mutating func rate(_ left: RepsLeft?, item itemId: UUID) {
        guard let i = items.firstIndex(where: { $0.id == itemId }), let j = items[i].sets.lastIndex(where: \.done) else { return }
        items[i].sets[j].rpe = left?.rpe
    }

    /// The answer given for one exercise, from its last logged set.
    public func rating(of itemId: UUID) -> RepsLeft? {
        guard let item = items.first(where: { $0.id == itemId }), let set = item.sets.last(where: \.done) else { return nil }
        return RepsLeft(rpe: set.rpe)
    }

    public enum StretchSide: Sendable, Equatable { case first, switching, second }

    /// Where a one-side stretch's hold is: the side (or the switch), the seconds left in it, and
    /// how long that part is. Paused: where it stopped.
    public func stretchSide(now: Date) -> (side: StretchSide, left: Double, of: Double)? {
        guard let g = guide, g.phase == .hold, case let .set(i, j)? = guideStep, items[i].twoSides,
              let left = g.pausedLeft ?? g.endsAt.map({ max(0, $0.timeIntervalSince(now)) }) else { return nil }
        let side = Double(items[i].sets[j].targetTimeS ?? items[i].sets[j].timeS ?? 30)
        let gap = Stretching.switchSeconds(items[i].exerciseId)
        if left > side + gap { return (.first, left - side - gap, side) }
        if left > side { return (.switching, left - side, gap) }
        return (.second, left, side)
    }

    /// Runs the clock: transitions whose time has come (even long ago, while the app was
    /// suspended) and countdown cues. Cues for transitions more than 2 s late are dropped.
    public mutating func tick(now: Date) -> [GuideEvent] {
        var events: [GuideEvent] = []
        var guardCount = 0
        while let g = guide, !g.isPaused, let end = g.endsAt, end <= now, guardCount < 500 {
            guardCount += 1
            let happened = expire(at: end)
            if now.timeIntervalSince(end) <= 2 { events += happened }
        }
        if let g = guide, !g.isPaused, let up = g.restUpAt {
            let left = max(0, Int(up.timeIntervalSince(now).rounded(.up)))
            guard left != g.cued else { return events }
            guide?.cued = left
            if left == 0 { if now.timeIntervalSince(up) <= 2 { events.append(.rested) } }
            else if (1...3).contains(left) { events.append(.pip(left)) }
            else if left == 10 { events.append(.tenLeft) }
            return events
        }
        guard let g = guide, !g.isPaused, let end = g.endsAt else { return events }
        let left = Int(end.timeIntervalSince(now).rounded(.up))
        guard left != g.cued else { return events }
        guide?.cued = left
        if (1...3).contains(left) {
            events.append(.pip(left))
        } else if left == 10, g.phase == .rest {
            events.append(.tenLeft)
        } else if g.phase == .hold, case let .set(i, j)? = guideStep, items[i].twoSides {
            // Left, switch, right: "Switch sides" as the first side ends, pips into the second, "Go".
            let side = items[i].sets[j].targetTimeS ?? items[i].sets[j].timeS ?? 30
            let gap = Int(Stretching.switchSeconds(items[i].exerciseId))
            if left == side + gap { events.append(.halfway(switchSides: true)) }
            else if (side + 1...side + 3).contains(left) { events.append(.pip(left - side)) }
            else if left == side { events.append(.secondSide) }
        } else if g.phase == .hold, let total = g.total, total >= 20, left == Int((total / 2).rounded(.up)),
                  case let .set(i, _)? = guideStep {
            events.append(.halfway(switchSides: items[i].perSide == true))
        }
        return events
    }

    /// After sets were ticked, added or removed in the list: move off a step that's no
    /// longer to do, or pick up again if new sets appeared after the end.
    public mutating func resyncGuide(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, g.phase != .hold else { return [] }
        if let step = guideStep, isPending(step) { return [] }
        if g.phase == .rest {
            guard let next = nextPending(after: guideIndex) else { return finishGuide(at: now) }
            let nextId = id(of: next)
            guide?.current = nextId
            return []
        }
        guard let next = nextPending(after: guideIndex) else {
            return g.phase == .done ? [] : finishGuide(at: now)
        }
        return goTo(next, at: now, from: nil)
    }

    /// A set was unticked in the list. If it comes before where guided mode is (or guided
    /// mode is done), guided goes back to it and carries on from there: the way to undo an
    /// accidental Set done. Sets after it that are done stay done and are passed over.
    /// A running hold or interval isn't cut short for it.
    public mutating func rewind(to step: GuideStep, now: Date) -> [GuideEvent] {
        guard let g = guide, g.phase != .hold, g.phase != .interval, isPending(step),
              let k = guideSteps.firstIndex(of: step) else { return [] }
        if g.phase != .done, let current = guideIndex, current <= k { return [] }
        if g.isPaused { resumeGuide(now: now) }
        guide?.rate = nil
        guide?.interval = nil
        return goTo(step, at: now, from: nil)
    }

    /// Back to guided mode from the list while its rest timer runs: the rest carries on here,
    /// then the next set. Only in front of a set of reps (a hold has its own get-ready).
    public mutating func continueRest(until end: Date, total: Double, now: Date) {
        guard let g = guide, !g.isPaused, g.phase == .set, end > now else { return }
        guide?.phase = .rest
        guide?.endsAt = end
        guide?.total = max(total, end.timeIntervalSince(now))
        guide?.since = now
        guide?.heldFrom = nil
        guide?.cued = nil
        guide?.restTarget = nil
    }

    /// A set swiped away in the list. If guided mode was on it (or resting before it), it
    /// moves to the next set still to do.
    public mutating func removeSet(item i: Int, set j: Int, now: Date) -> [GuideEvent] {
        guard items.indices.contains(i), items[i].sets.indices.contains(j) else { return [] }
        let removed = items[i].sets[j].id
        let k = guideSteps.firstIndex(of: .set(item: i, set: j))
        items[i].sets.remove(at: j)
        guard let g = guide, g.current == removed else { return [] }
        let steps = guideSteps
        guard let next = k.flatMap({ steps[min($0, steps.count)...].first(where: isPending) }) ?? steps.first(where: isPending) else {
            return finishGuide(at: now)
        }
        if g.phase == .rest {
            let nextId = id(of: next)
            guide?.current = nextId
            return []
        }
        return goTo(next, at: now, from: nil)
    }

    /// A set ticked in the list counts as the one logged last (the rest screen's Edit).
    public mutating func noteLogged(_ step: GuideStep, at t: Date) {
        guard guide != nil else { return }
        let logged = id(of: step)
        guide?.lastLogged = logged
        guide?.lastLoggedAt = t
    }

    // MARK: Internals

    /// The clock ran out at `t`.
    mutating func expire(at t: Date) -> [GuideEvent] {
        guard let g = guide, let step = guideStep else {
            guide?.endsAt = nil
            return []
        }
        switch g.phase {
        case .rest:
            let from = lastLoggedStep
            let events = enter(step, at: t)
            return events.isEmpty ? [.go(newExercise: !sameExercise(from, step))] : events
        case .ready:
            if case let .cardio(k) = step { return startInterval(0, of: k, at: t, from: t) }
            guard case let .set(i, j) = step else { return [] }
            let side = Double(items[i].sets[j].targetTimeS ?? items[i].sets[j].timeS ?? 30)
            // A one-side stretch: the left side, a switch, then the right side, as one hold.
            let seconds = items[i].twoSides ? 2 * side + Stretching.switchSeconds(items[i].exerciseId) : side
            guide?.phase = .hold
            guide?.heldFrom = t
            guide?.endsAt = t.addingTimeInterval(seconds)
            guide?.total = seconds
            guide?.since = t
            guide?.cued = nil
            return [.go(newExercise: false)]
        case .hold:
            guard case let .set(i, j) = step else { return [] }
            items[i].sets[j].timeS = items[i].sets[j].targetTimeS ?? items[i].sets[j].timeS
            items[i].sets[j].fillFromTarget()
            items[i].sets[j].done = true
            let lastLoggedId = id(of: step)
            guide?.lastLogged = lastLoggedId
            guide?.lastLoggedAt = t
            return advance(from: step, at: t)
        case .interval:
            guard case let .cardio(k) = step, let n = g.interval, let intervals = cardio[k].intervals else { return [] }
            if n + 1 < intervals.count { return startInterval(n + 1, of: k, at: t, from: g.heldFrom ?? t) }
            if cardio[k].minutes == nil || cardio[k].minutes == 0 {
                cardio[k].minutes = Double(intervals.reduce(0) { $0 + $1.seconds }) / 60
            }
            return toCardioLog(at: t)
        default:
            guide?.endsAt = nil
            return []
        }
    }

    mutating func startInterval(_ n: Int, of k: Int, at t: Date, from start: Date) -> [GuideEvent] {
        guard let intervals = cardio[k].intervals, intervals.indices.contains(n) else { return toCardioLog(at: t) }
        guide?.phase = .interval
        guide?.interval = n
        guide?.heldFrom = start
        guide?.endsAt = t.addingTimeInterval(Double(intervals[n].seconds))
        guide?.total = Double(intervals[n].seconds)
        guide?.since = t
        guide?.cued = nil
        let push = n == 0 || intervals[n].effort >= intervals[n - 1].effort
        return [.interval(index: n, push: push)]
    }

    mutating func toCardioLog(at t: Date) -> [GuideEvent] {
        guide?.phase = .cardio
        guide?.interval = nil
        guide?.endsAt = nil
        guide?.total = nil
        guide?.since = t
        return [.intervalsDone]
    }

    /// Switches a set between reps and a hold. On screen, only before it starts: a set
    /// (reps) or its get-ready (hold). A running hold ends with Hold to stop instead.
    public mutating func setHold(_ on: Bool, item i: Int, set j: Int, at t: Date = .now) -> [GuideEvent] {
        guard items.indices.contains(i), items[i].sets.indices.contains(j), !items[i].sets[j].done else { return [] }
        items[i].sets[j].setHold(on)
        guard guideStep == .set(item: i, set: j), let phase = guide?.phase, phase == .ready || phase == .set else { return [] }
        return enter(.set(item: i, set: j), at: t)
    }

    /// After logging `step`: the next set of the same exercise (or the next move of a
    /// superset or circuit) follows the plan's rest clock; moving on to another exercise
    /// waits until the user taps Continue (owner: only circuits and intervals run on timers).
    mutating func advance(from step: GuideStep, at t: Date) -> [GuideEvent] {
        guard let next = nextPending(after: guideSteps.firstIndex(of: step)) else {
            // The last step: its lift is asked about too, on the "Plan done" screen.
            if case let .set(i, _) = step { return finishGuide(at: t, rate: rateAfter(item: i)) }
            return finishGuide(at: t)
        }
        guard case let .set(i, j) = step else { return waitForNext(next, at: t, rate: nil, target: 0) }
        let rest = restAfter(item: i, set: j) ?? 0
        let run = displayGroups.first { $0.contains(i) } ?? [i]
        let nextItem: Int? = { if case let .set(k, _) = next { return k } else { return nil } }()
        // Flowing: the same exercise again, or a superset/circuit partner in the workout itself.
        let flows = nextItem == i || (nextItem.map { run.contains($0) } == true && items[i].groupKind != nil && items[i].phase == nil)
            || (items[i].stretch == true && nextItem.map { items[$0].stretch == true } == true)
        let exerciseDone = run.allSatisfy { k in !items[k].sets.indices.contains { isPending(.set(item: k, set: $0)) } }
        let roundDone = run.count > 1 && run.allSatisfy { k in items[k].sets.count <= j || !isPending(.set(item: k, set: j)) }
        let rate = exerciseDone ? rateAfter(item: i) : nil
        // Before another exercise: the plan's rest shows as a countdown, but it waits for Continue.
        guard flows else { return waitForNext(next, at: t, rate: rate, target: rest) }
        guard rest > 0 else {
            guide?.rate = rate
            return goTo(next, at: t, from: step)
        }
        let currentId = id(of: next)
        guide?.current = currentId
        guide?.phase = .rest
        guide?.endsAt = t.addingTimeInterval(Double(rest))
        guide?.total = Double(rest)
        guide?.since = t
        guide?.heldFrom = nil
        guide?.rate = rate
        guide?.cued = nil
        guide?.restTarget = nil
        return [.rest(seconds: rest, roundDone: roundDone)]
    }

    /// Rest before another exercise: the planned rest counts down, then keeps counting; the
    /// next exercise starts only when the user taps Continue.
    mutating func waitForNext(_ next: GuideStep, at t: Date, rate: [UUID]?, target: Int) -> [GuideEvent] {
        let nextId = id(of: next)
        guide?.current = nextId
        guide?.phase = .rest
        guide?.endsAt = nil
        guide?.total = nil
        guide?.since = t
        guide?.heldFrom = nil
        guide?.rate = rate
        guide?.cued = nil
        guide?.restTarget = target > 0 ? Double(target) : nil
        return [.rest(seconds: 0, roundDone: false)]
    }

    mutating func goTo(_ next: GuideStep, at t: Date, from: GuideStep?) -> [GuideEvent] {
        let currentId = id(of: next)
        guide?.current = currentId
        let events = enter(next, at: t)
        return events.isEmpty ? [.go(newExercise: !sameExercise(from, next))] : events
    }

    /// Make `step` current. Timed sets start with the get-ready clock.
    mutating func enter(_ step: GuideStep, at t: Date) -> [GuideEvent] {
        let currentId = id(of: step)
        guide?.current = currentId
        guide?.since = t
        guide?.heldFrom = nil
        guide?.cued = nil
        guide?.restTarget = nil
        switch step {
        case let .set(i, j):
            let s = items[i].sets[j]
            if items[i].measure(of: s).isTimed, (s.targetTimeS ?? s.timeS ?? 0) > 0 {
                let lead = items[i].phase == nil && items[i].stretch != true ? Self.getReadySeconds : Self.roundGetReadySeconds
                guide?.phase = .ready
                guide?.endsAt = t.addingTimeInterval(lead)
                guide?.total = lead
                return [.getReady]
            }
            guide?.phase = .set
        case let .cardio(k):
            if let intervals = cardio[k].intervals, !intervals.isEmpty {
                guide?.phase = .ready
                guide?.interval = nil
                guide?.endsAt = t.addingTimeInterval(Self.getReadySeconds)
                guide?.total = Self.getReadySeconds
                return [.getReady]
            }
            guide?.phase = .cardio
        }
        guide?.endsAt = nil
        guide?.total = nil
        return []
    }

    /// Who to ask "how many more could you have done?" once item `i`'s exercise (or its
    /// superset) is finished: each of its lifts whose weight the app sets from the answer.
    func rateAfter(item i: Int) -> [UUID]? {
        let run = displayGroups.first { $0.contains(i) } ?? [i]
        let asked = run.filter { items[$0].asksEffort }.map { items[$0].id }
        return asked.isEmpty ? nil : asked
    }

    /// Finish on the "Plan done" screen: on to Workout done (the rating and Save).
    public mutating func finishWrapUp() {
        guard guide?.phase == .done else { return }
        guide?.rate = nil
    }

    mutating func finishGuide(at t: Date, rate: [UUID]? = nil) -> [GuideEvent] {
        guide?.current = nil
        guide?.restTarget = nil
        guide?.rate = rate
        guide?.phase = .done
        guide?.endsAt = nil
        guide?.total = nil
        guide?.since = t
        return [.done]
    }

    func sameExercise(_ a: GuideStep?, _ b: GuideStep?) -> Bool {
        guard case let .set(i, _)? = a, case let .set(k, _)? = b else { return false }
        return i == k
    }
}

extension WorkoutDraft.PlannedSet {
    /// Ticking a set with blank fields logs what was planned. Effort is never filled in:
    /// only the user knows it.
    public mutating func fillFromTarget() {
        if load == nil { load = suggestedLoad }
        if reps == nil { reps = targetReps?.low }
        if timeS == nil { timeS = targetTimeS }
        if distanceM == nil { distanceM = targetDistanceM }
    }
}

extension LoadResolver {
    /// The next load the implement can make above (or below) `load`: the next plate
    /// combination, dumbbell, kettlebell or stack pin.
    public static func nextLoad(after load: Double, up: Bool, implement: Implement?) -> Double {
        let options: [Double]
        switch implement {
        case let .barbell(bar, pairs)?:
            options = subsetSums(pairs).map { bar + 2 * $0 }.sorted()
        case let .dumbbells(list)?, let .kettlebells(list)?:
            options = list.sorted()
        case let .machine(m)?, let .bells(m)?:
            options = m.loads
        case let .stack(step, max)?:
            let v = up ? load + step : load - step
            return Swift.max(step, max.map { Swift.min($0, v) } ?? v)
        case let .free(step)?:
            return Swift.max(0, up ? load + step : load - step)
        case let .plateLoaded(sled, pairs)?:
            options = subsetSums(pairs).map { (sled ?? 0) + 2 * $0 }.sorted()
        case nil:
            return Swift.max(0, up ? load + 5 : load - 5)
        }
        if up { return options.first { $0 > load + 1e-6 } ?? options.last ?? load }
        return options.last { $0 < load - 1e-6 } ?? options.first ?? load
    }
}


/// One timed piece of a cardio block, with repeats unrolled.
public struct CardioInterval: Equatable, Sendable {
    public var kind: String // warmup | steady | work | recover | cooldown
    public var seconds: Int
    public var target: CardioTarget?
    /// Treadmill incline, %.
    public var incline: Double? = nil

    /// "Push", "Ease off", "Warm-up"…
    public var label: String {
        switch kind {
        case "warmup": "Warm-up"
        case "cooldown": "Cool-down"
        case "work": "Push"
        case "recover": "Ease off"
        default: "Steady"
        }
    }

    /// "Zone 4", "Zone 2–3", "5:00 /km", "250 W", "RPE 7", then the incline: "Zone 2 · 12% incline".
    public var targetText: String? {
        let parts = [intensityText, incline.map { "\(TrainingMath.number($0))% incline" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var intensityText: String? {
        guard let t = target else { return nil }
        if let z = t.zone { return "Zone \(z)" }
        if let r = t.zone_range, r.count == 2 { return "Zone \(r[0])–\(r[1])" }
        if let p = t.pace { return p }
        if let w = t.power_w { return "\(TrainingMath.number(w, places: 0)) W" }
        if let rpe = t.rpe { return "RPE \(TrainingMath.number(rpe))" }
        return nil
    }

    /// How hard, for telling a push from an ease-off.
    var effort: Double {
        if let t = target {
            if let z = t.zone { return Double(z) }
            if let r = t.zone_range, let hi = r.max() { return Double(hi) - 0.5 }
            if let rpe = t.rpe { return rpe / 2 }
        }
        switch kind {
        case "work": return 4
        case "steady": return 2
        case "recover": return 1.5
        default: return 1
        }
    }
}

extension WorkoutDraft.CardioItem {
    /// The plan's segments as a list of timed intervals, or nil if any segment isn't timed
    /// (distance-only segments can't be run off a clock).
    public var intervals: [CardioInterval]? {
        guard let segments, !segments.isEmpty else { return nil }
        var out: [CardioInterval] = []
        for s in segments {
            if s.kind == "repeat" {
                let inner = s.segments ?? []
                for _ in 0..<max(1, s.times ?? 1) {
                    for p in inner {
                        guard let d = p.duration_s, d > 0 else { return nil }
                        out.append(.init(kind: p.kind, seconds: d, target: p.target, incline: p.incline_pct))
                    }
                }
            } else {
                guard let d = s.duration_s, d > 0 else { return nil }
                out.append(.init(kind: s.kind, seconds: d, target: s.target, incline: s.incline_pct))
            }
        }
        return out.isEmpty ? nil : out
    }
}
