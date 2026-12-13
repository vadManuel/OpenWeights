import OpenWeightsKit
import SwiftUI

/// Machine setup: what's saved for an exercise at this gym, and saving it from the set screen.
extension AppModel {
    func loadSetups() {
        setups = (try? db.setups(gymId: activeWorkout?.gymId)) ?? [:]
    }

    func setup(for exerciseId: String) -> ExerciseSetup {
        setups[exerciseId] ?? ExerciseSetup(gymId: activeWorkout?.gymId ?? "", exerciseId: exerciseId)
    }

    /// Saves a setup. A new sled weight changes what open sets of that machine weigh in
    /// total (the plates stay the same), so their loads move by the difference.
    func saveSetup(_ new: ExerciseSetup) {
        let old = setups[new.exerciseId]?.sledKg
        do { try db.saveSetup(new) } catch { message = "Couldn't save the setup: \(error.localizedDescription)"; return }
        if old != new.sledKg, var w = activeWorkout {
            let delta = units.load(fromKg: new.sledKg ?? 0) - units.load(fromKg: old ?? 0)
            for i in w.items.indices where w.items[i].exerciseId == new.exerciseId {
                guard case let .plateLoaded(_, pairs)? = w.items[i].implement else { continue }
                w.items[i].implement = .plateLoaded(sled: new.sledKg.map { units.load(fromKg: $0) }, platePairs: pairs)
                // Every set: logged history moves too (AppDatabase.saveSetup).
                for j in w.items[i].sets.indices {
                    w.items[i].sets[j].load = w.items[i].sets[j].load.map { $0 + delta }
                    w.items[i].sets[j].suggestedLoad = w.items[i].sets[j].suggestedLoad.map { $0 + delta }
                }
            }
            activeWorkout = w
        }
        loadSetups()
    }

    /// A set binding for an assisted exercise: the help shows as a positive number and is
    /// stored negative (−40 = 40 of help), as the logs and the assistant expect.
    func assistedBinding(item i: Int, set j: Int) -> Binding<WorkoutDraft.PlannedSet> {
        let base = binding(item: i, set: j)
        return Binding(get: {
            var s = base.wrappedValue
            s.load = s.load.map { abs($0) }
            s.suggestedLoad = s.suggestedLoad.map { abs($0) }
            return s
        }, set: { new in
            var s = new
            s.load = s.load.map { -abs($0) }
            s.suggestedLoad = s.suggestedLoad.map { -abs($0) }
            base.wrappedValue = s
        })
    }
}

extension WorkoutDraft.Item {
    /// One dumbbell, one hand: a one-arm row or press holds a single dumbbell.
    var oneDumbbell: Bool {
        guard case .dumbbells? = implement else { return false }
        return perSide == true && sideWord == "arm"
    }

    /// A cable: the setup asks for pulley and attachment.
    var isCable: Bool {
        Catalog.shared.exercise(exerciseId)?.equipment.contains("cable_machine") == true
    }

    /// Machines with a setup worth saving: weight stacks, cables and plate-loaded machines.
    var hasSetup: Bool {
        switch implement {
        case .stack?, .machine?, .plateLoaded?: true
        default: isCable
        }
    }

    /// "leg" or "arm", for each-side sets: the name says it when it can (one-arm swing),
    /// else the movement does.
    var sideWord: String {
        let id = exerciseId
        if ["one_arm", "single_arm", "_arm_"].contains(where: id.contains) { return "arm" }
        if ["one_leg", "single_leg", "split_squat", "lunge", "step_up", "pistol"].contains(where: id.contains) { return "leg" }
        let pattern = Catalog.shared.exercise(exerciseId)?.pattern ?? ""
        return ["squat", "lunge", "hinge", "knee_extension", "knee_flexion", "hip_abduction", "hip_adduction", "glute_isolation", "calf_raise"]
            .contains(pattern) ? "leg" : "arm"
    }
}
