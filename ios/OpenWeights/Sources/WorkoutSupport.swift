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

extension WorkoutDraft.PlannedSet {
    /// Ticking a set with blank fields logs what was planned rather than nothing.
    mutating func fillFromTarget() {
        if load == nil { load = suggestedLoad }
        if reps == nil { reps = targetReps?.low }
        if timeS == nil { timeS = targetTimeS }
        if distanceM == nil { distanceM = targetDistanceM }
        if rpe == nil { rpe = targetRpe }
    }
}

extension AppModel {
    func binding(item i: Int, set j: Int) -> Binding<WorkoutDraft.PlannedSet> {
        Binding(get: { self.activeWorkout?.items[safe: i]?.sets[safe: j] ?? .init() },
                set: { new in
                    guard self.activeWorkout?.items[safe: i]?.sets[safe: j] != nil else { return }
                    self.activeWorkout?.items[i].sets[j] = new
                })
    }

    /// A set was ticked or unticked. Unticking stops the rest it started.
    func toggled(item: Int, set: Int, done: Bool) {
        if done { setDone(item: item, set: set) } else { endRest() }
    }

    func addSet(item i: Int) {
        guard var last = activeWorkout?.items[safe: i]?.sets.last else { return }
        last.id = UUID(); last.done = false
        activeWorkout?.items[i].sets.append(last)
    }

    func removeLastSet(item i: Int) {
        guard let sets = activeWorkout?.items[safe: i]?.sets, let j = sets.lastIndex(where: { !$0.done }) else { return }
        activeWorkout?.items[i].sets.remove(at: j)
    }

    func removeExercise(_ i: Int) {
        guard activeWorkout?.items[safe: i] != nil else { return }
        activeWorkout?.items.remove(at: i)
    }
}
