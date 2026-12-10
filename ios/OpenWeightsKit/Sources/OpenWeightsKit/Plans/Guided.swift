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
        case done     // nothing left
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
    /// The set logged last (shown and editable during the rest).
    public var lastLogged: UUID?
    /// Exercises (item ids) to ask "how many more could you have done?" about in this rest.
    public var rate: [UUID]?
    /// The last whole second a countdown cue was sent for.
    public var cued: Int?

    public var isPaused: Bool { pausedAt != nil }

    public init(phase: Phase, current: UUID?, since: Date) {
        self.phase = phase; self.current = current; self.since = since; pausedSeconds = 0
    }
}

public enum GuideEvent: Equatable, Sendable {
    /// A set, hold or cardio block starts. `newExercise`: move to a different station.
    case go(newExercise: Bool)
    /// Rest begins. `roundDone`: the end of a superset or circuit round.
    case rest(seconds: Int, roundDone: Bool)
    /// The 10-second get-ready before a timed set.
    case getReady
    case tenLeft
    /// 3, 2, 1.
    case pip(Int)
    /// Halfway through a hold; `switchSides` for one-sided exercises.
    case halfway(switchSides: Bool)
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

    /// Every set and cardio block in guided order: straight sets in order, supersets and
    /// circuits round by round, then cardio.
    public var guideSteps: [GuideStep] {
        var steps: [GuideStep] = []
        for group in displayGroups {
            let rounds = group.map { items[$0].sets.count }.max() ?? 0
            if group.count == 1 {
                steps += items[group[0]].sets.indices.map { .set(item: group[0], set: $0) }
            } else {
                for r in 0..<rounds { for i in group where r < items[i].sets.count { steps.append(.set(item: i, set: r)) } }
            }
        }
        steps += cardio.indices.map { .cardio($0) }
        return steps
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
        return advance(from: step, at: now)
    }

    /// Passes over the current set without logging it.
    public mutating func skipStep(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, let step = guideStep, g.phase != .rest, g.phase != .done else { return [] }
        switch step {
        case let .set(i, j): items[i].sets[j].skipped = true
        case let .cardio(k): cardio[k].skipped = true
        }
        guard let next = nextPending(after: guideIndex) else { return finishGuide(at: now) }
        return goTo(next, at: now, from: step)
    }

    /// Back one step, to look at or redo it. Nothing is unticked.
    public mutating func previousStep(now: Date) -> [GuideEvent] {
        guard guide?.isPaused == false, let k = guideIndex, k > 0 else { return [] }
        let prev = guideSteps[k - 1]
        let currentId = id(of: prev)
        guide?.current = currentId
        let phase: GuideState.Phase = { if case .cardio = prev { return .cardio } else { return .set } }()
        guide?.phase = phase
        guide?.endsAt = nil; guide?.total = nil; guide?.heldFrom = nil; guide?.rate = nil; guide?.cued = nil
        guide?.since = now
        return []
    }

    /// Rest is over early, or the get-ready is skipped.
    public mutating func skipClock(now: Date) -> [GuideEvent] {
        guard let g = guide, !g.isPaused, g.phase == .rest || g.phase == .ready else { return [] }
        return expire(at: now)
    }

    /// Stop a running hold now and log what was held.
    public mutating func stopHold(now: Date) -> [GuideEvent] {
        guard guide?.phase == .hold else { return [] }
        return completeStep(now: now)
    }

    /// Adds (or with a negative value, takes) seconds from the running clock.
    public mutating func extendClock(by seconds: Double, now: Date) {
        guard let g = guide, let end = g.endsAt, !g.isPaused else { return }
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
        guard let itemId = guide?.rate?.first, let item = items.first(where: { $0.id == itemId }),
              let set = item.sets.last(where: \.done) else { return nil }
        return RepsLeft(rpe: set.rpe)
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
        guard let g = guide, !g.isPaused, let end = g.endsAt else { return events }
        let left = Int(end.timeIntervalSince(now).rounded(.up))
        guard left != g.cued else { return events }
        guide?.cued = left
        if (1...3).contains(left) {
            events.append(.pip(left))
        } else if left == 10, g.phase == .rest {
            events.append(.tenLeft)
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
            guard case let .set(i, j) = step else { return [] }
            let seconds = Double(items[i].sets[j].targetTimeS ?? items[i].sets[j].timeS ?? 30)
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
            return advance(from: step, at: t)
        default:
            guide?.endsAt = nil
            return []
        }
    }

    /// After logging `step`: rest if the plan says so, else straight to the next step.
    mutating func advance(from step: GuideStep, at t: Date) -> [GuideEvent] {
        guard let next = nextPending(after: guideSteps.firstIndex(of: step)) else { return finishGuide(at: t) }
        guard case let .set(i, j) = step else { return goTo(next, at: t, from: step) }
        let rest = restAfter(item: i, set: j) ?? 0
        let run = displayGroups.first { $0.contains(i) } ?? [i]
        let exerciseDone = run.allSatisfy { k in !items[k].sets.indices.contains { isPending(.set(item: k, set: $0)) } }
        let roundDone = run.count > 1 && run.allSatisfy { k in items[k].sets.count <= j || !isPending(.set(item: k, set: j)) }
        let rate = exerciseDone && items[i].measure != .time ? run.map { items[$0].id } : nil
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
        return [.rest(seconds: rest, roundDone: roundDone)]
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
        switch step {
        case let .set(i, j):
            let s = items[i].sets[j]
            if items[i].measure == .time, (s.targetTimeS ?? s.timeS ?? 0) > 0 {
                guide?.phase = .ready
                guide?.endsAt = t.addingTimeInterval(Self.getReadySeconds)
                guide?.total = Self.getReadySeconds
                return [.getReady]
            }
            guide?.phase = .set
        case .cardio:
            guide?.phase = .cardio
        }
        guide?.endsAt = nil
        guide?.total = nil
        return []
    }

    mutating func finishGuide(at t: Date) -> [GuideEvent] {
        guide?.current = nil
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
        case let .stack(step, max)?:
            let v = up ? load + step : load - step
            return Swift.max(step, max.map { Swift.min($0, v) } ?? v)
        case let .free(step)?:
            return Swift.max(0, up ? load + step : load - step)
        case nil:
            return Swift.max(0, up ? load + 5 : load - 5)
        }
        if up { return options.first { $0 > load + 1e-6 } ?? options.last ?? load }
        return options.last { $0 < load - 1e-6 } ?? options.first ?? load
    }
}
