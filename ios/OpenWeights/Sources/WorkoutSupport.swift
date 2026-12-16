import Foundation
import OpenWeightsKit
import SwiftUI

extension WorkoutDraft {
    /// One set: item index and set index.
    struct SetRef: Equatable { var item: Int; var set: Int }

    /// The next set to do, in the order the screen shows them (rounds for supersets).
    var currentSet: SetRef? {
        for group in displayGroups {
            if group.count == 1 {
                let i = group[0]
                if let j = items[i].sets.firstIndex(where: { !$0.done }) { return SetRef(item: i, set: j) }
            } else {
                let rounds = group.map { items[$0].sets.count }.max() ?? 0
                for r in 0..<rounds {
                    for i in group where r < items[i].sets.count && !items[i].sets[r].done { return SetRef(item: i, set: r) }
                }
            }
        }
        return nil
    }

    /// "Back Squat · set 3"
    func describe(_ ref: SetRef) -> String? {
        guard let item = items[safe: ref.item] else { return nil }
        return "\(item.name) · set \(ref.set + 1)"
    }
}

extension WorkoutDraft.Item {
    /// "4 sets · top 205 × 5 @ 8"
    func doneSummary(unit: String) -> String {
        let done = sets.filter(\.done)
        let count = "\(done.count) \(done.count == 1 ? "set" : "sets")"
        // Holds (or a timed exercise): the longest one.
        let held = done.filter { self.measure(of: $0).isTimed }.compactMap(\.timeS)
        if !held.isEmpty, held.count == done.count || !measure.hasLoad {
            return "\(count) · longest \(Duration.seconds(held.max() ?? 0).formatted(.time(pattern: .minuteSecond)))"
        }
        guard measure == .loadReps || measure == .bodyweight,
              let top = done.max(by: { ($0.load ?? 0, $0.reps ?? 0) < ($1.load ?? 0, $1.reps ?? 0) }) else {
            if let reps = done.compactMap(\.reps).max() { return "\(count) · best \(reps) reps" }
            return count
        }
        var s = "\(count) · top "
        if let l = top.load { s += "\(TrainingMath.number(l)) \(unit)" }
        if let r = top.reps { s += top.load == nil ? "\(r) reps" : " × \(r)" }
        if let rpe = top.rpe { s += " @ \(TrainingMath.number(rpe))" }
        return s
    }
}

extension AppModel {
    func binding(item i: Int, set j: Int) -> Binding<WorkoutDraft.PlannedSet> {
        Binding(get: { self.activeWorkout?.items[safe: i]?.sets[safe: j] ?? .init() },
                set: { new in
                    guard self.activeWorkout?.items[safe: i]?.sets[safe: j] != nil else { return }
                    // Load and reps changes carry down to the open sets below (not up, not logged ones).
                    self.activeWorkout?.items[i].update(set: j, to: new)
                })
    }

    /// A set was ticked or unticked. Unticking stops the rest it started.
    func toggled(item: Int, set: Int, done: Bool) {
        if done { setDone(item: item, set: set) } else { endRest() }
        listToggled(item: item, set: set, done: done)
    }

    /// Switches one set between reps and a hold (also in guided mode, before the set starts).
    func setHold(_ on: Bool, item i: Int, set j: Int) {
        guide { w, now in w.setHold(on, item: i, set: j, at: now) }
    }

    /// "Switch remaining sets to holds / reps": done sets stay as they were logged.
    func setRemainingHold(_ on: Bool, item i: Int) {
        guard let sets = activeWorkout?.items[safe: i]?.sets else { return }
        for j in sets.indices where !sets[j].done { setHold(on, item: i, set: j) }
    }

    /// "Time it" finished: the set is a hold of `seconds`, done.
    func logHold(seconds: Int, item i: Int, set j: Int) {
        guard activeWorkout?.items[safe: i]?.sets[safe: j] != nil else { return }
        activeWorkout?.items[i].sets[j].setHold(true)
        activeWorkout?.items[i].sets[j].timeS = seconds
        activeWorkout?.items[i].sets[j].fillFromTarget()
        activeWorkout?.items[i].sets[j].done = true
        toggled(item: i, set: j, done: true)
    }

    func addSet(item i: Int) {
        guard var last = activeWorkout?.items[safe: i]?.sets.last else { return }
        last.id = UUID(); last.done = false
        activeWorkout?.items[i].sets.append(last)
    }

    /// A set swiped away in the list. Guided mode, if it was on that set, moves to the next.
    func removeSet(item i: Int, set j: Int) {
        guard activeWorkout?.items[safe: i]?.sets[safe: j] != nil else { return }
        guide(automatic: true) { w, now in _ = w.removeSet(item: i, set: j, now: now); return [] }
    }

    func removeExercise(_ i: Int) {
        guard activeWorkout?.items[safe: i] != nil else { return }
        activeWorkout?.items.remove(at: i)
        if activeWorkout?.guide != nil { guide { w, now in w.resyncGuide(now: now) } }
    }
}
