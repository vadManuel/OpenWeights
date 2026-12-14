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

    /// The gym's machines of an exercise's kind when it has more than one (two lat pulldowns):
    /// the machine's id and each one's name, in order.
    func machineChoices(for exerciseId: String) -> (id: String, labels: [String])? {
        guard let ex = Catalog.shared.exercise(exerciseId), let gym = gyms.first(where: { $0.id == activeWorkout?.gymId }) else { return nil }
        let owned = Catalog.shared.owned(gym.items)
        let ids = ([ex.equipment] + ex.equipment_alternatives).flatMap { $0 }
        guard let id = ids.first(where: { LoadResolver.machineIds.contains($0) && owned.contains($0) }),
              let m = LoadResolver(units: units).machineWeights(id, gym: gym), m.all.count > 1 else { return nil }
        return (id, m.all.indices.map { m.label($0, machine: GymArea.name(id)) })
    }

    /// Saves a setup. A new sled weight changes what open sets of that machine weigh in
    /// total (the plates stay the same), so their loads move by the difference. Another
    /// machine of the kind loads differently: open sets round onto its numbers.
    func saveSetup(_ new: ExerciseSetup) {
        let old = setups[new.exerciseId]?.sledKg
        let oldMachine = setups[new.exerciseId]?.machine ?? 0
        do { try db.saveSetup(new) } catch { message = "Couldn't save the setup: \(error.localizedDescription)"; return }
        if oldMachine != new.machine ?? 0, var w = activeWorkout, let ex = Catalog.shared.exercise(new.exerciseId) {
            let gym = gyms.first { $0.id == w.gymId }
            if let r = try? workouts.resolver(units, gym: gym) {
                let imp = r.implement(for: ex, gym: gym)
                for i in w.items.indices where w.items[i].exerciseId == new.exerciseId {
                    w.items[i].implement = imp
                    for j in w.items[i].sets.indices where !w.items[i].sets[j].done {
                        w.items[i].sets[j].load = w.items[i].sets[j].load.map { r.round($0, with: imp) }
                        w.items[i].sets[j].suggestedLoad = w.items[i].sets[j].suggestedLoad.map { r.round($0, with: imp) }
                    }
                }
                activeWorkout = w
            }
        }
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
    /// Loads as printed on the stack or bell when it's marked in the other unit (a kg stack
    /// in a pound gym): sets show and take this number. Stored loads stay in the user's unit.
    var mark: LoadResolver.MachineStack? { implement?.marked }

    /// A load in the user's unit, as shown: on a marked stack, its own number.
    func shown(_ load: Double) -> Double { mark.map { $0.onStack(load) } ?? load }

    /// The unit sets show: the stack's own when it's marked in the other unit.
    func shownUnit(_ user: String) -> String { mark?.unit ?? user }

    /// A field's binding for a load, typed as shown and stored in the user's unit.
    func shownBinding(_ load: Binding<Double?>) -> Binding<Double?> {
        guard let m = mark else { return load }
        return Binding(get: { load.wrappedValue.map { m.onStack($0) } },
                       set: { load.wrappedValue = $0.map { ($0 * m.factor * 1000).rounded() / 1000 } })
    }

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
