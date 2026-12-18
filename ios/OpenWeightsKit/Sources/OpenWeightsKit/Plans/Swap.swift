import Foundation
import GRDB

/// Swapping an exercise mid-workout: what to offer, and how the workout changes.
public struct SwapCandidate: Sendable, Equatable, Identifiable {
    public enum Source: Sendable, Equatable { case plan, similar, search }
    public var id: String { exerciseId }
    public var exerciseId: String
    public var name: String
    public var source: Source
    /// "Last · Jul 8 · 60x5", or nil if never logged.
    public var lastTime: String?
    /// What the first remaining set would suggest, in the user's units (load_reps only).
    public var suggestedLoad: Double?
    public var measure: Measure
}

extension Workouts {
    /// The plan's alternates the gym can do, then similar exercises the gym can do: same
    /// movement pattern and main muscle, ones the user has logged and staples first.
    public func swapCandidates(for item: WorkoutDraft.Item, gym: Gym?, limit: Int = 8) throws -> [SwapCandidate] {
        let owned = catalog.owned(gym?.items ?? [])
        let units = try units()
        let logged = try loggedExerciseIds()
        let doable: (Catalog.Exercise) -> Bool = { catalog.canDo(equipment: $0.equipment, alternatives: $0.equipment_alternatives, owned: owned) }
        let excluded: Set<String> = [item.exerciseId]
        var out: [SwapCandidate] = []

        for id in item.alternates ?? [] where !excluded.contains(id) {
            guard let ex = catalog.exercise(id), doable(ex), !out.contains(where: { $0.exerciseId == ex.id }) else { continue }
            out.append(try candidate(ex, item: item, source: .plan, units: units, gym: gym))
        }

        if let current = catalog.exercise(item.exerciseId) {
            let main = Set(current.primary_muscles)
            let scored: [(Catalog.Exercise, Int)] = catalog.exercises.compactMap { ex in
                guard !excluded.contains(ex.id), !out.contains(where: { $0.exerciseId == ex.id }), doable(ex) else { return nil }
                let samePattern = ex.pattern == current.pattern
                let shared = main.intersection(ex.primary_muscles).count
                let sameFirst = ex.primary_muscles.first == current.primary_muscles.first
                guard (samePattern && shared > 0) || (sameFirst && ex.category == current.category) else { return nil }
                var score = (samePattern ? 10 : 0) + (sameFirst ? 8 : 0) + shared * 2
                if logged.contains(ex.id) { score += 6 }
                if ex.staple { score += 3 }
                if ex.measure == current.measure { score += 2 }
                return (ex, score)
            }
            for (ex, _) in scored.sorted(by: { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }).prefix(max(0, limit - out.count)) {
                out.append(try candidate(ex, item: item, source: .similar, units: units, gym: gym))
            }
        }
        return out
    }

    /// Any exercise the gym can do, by name, for the search field.
    public func swapSearch(_ query: String, for item: WorkoutDraft.Item, gym: Gym?, limit: Int = 40) throws -> [SwapCandidate] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let owned = catalog.owned(gym?.items ?? [])
        let units = try units()
        let matches = catalog.exercises.filter { ex in
            ex.id != item.exerciseId
                && catalog.canDo(equipment: ex.equipment, alternatives: ex.equipment_alternatives, owned: owned)
                && (ex.name.lowercased().contains(q) || ex.aliases.contains { $0.lowercased().contains(q) })
        }
        .sorted { ($0.name.lowercased().hasPrefix(q) ? 0 : 1, $0.staple ? 0 : 1, $0.name) < ($1.name.lowercased().hasPrefix(q) ? 0 : 1, $1.staple ? 0 : 1, $1.name) }
        return try matches.prefix(limit).map { try candidate($0, item: item, source: .search, units: units, gym: gym) }
    }

    func candidate(_ ex: Catalog.Exercise, item: WorkoutDraft.Item, source: SwapCandidate.Source, units: Units, gym: Gym?) throws -> SwapCandidate {
        let next = item.sets.first { !$0.done && $0.skipped != true }
        let load = try next.flatMap { try suggestedLoad(for: ex, set: $0, units: units, gym: gym) }
        return SwapCandidate(exerciseId: ex.id, name: ex.name, source: source,
                             lastTime: try lastTime(ex.id, measure: ex.measure, units: units), suggestedLoad: load, measure: ex.measure)
    }

    /// The load a planned set's reps and effort call for with another exercise, from the
    /// user's history with it. Nil when there's no history (start light) or it isn't loaded.
    func suggestedLoad(for ex: Catalog.Exercise, set: WorkoutDraft.PlannedSet, units: Units, gym: Gym?) throws -> Double? {
        guard ex.measure == .loadReps, let reps = set.targetReps, let e1rm = try currentE1rmKg(ex.id) else { return nil }
        let resolver = try resolver(units, gym: gym)
        let raw = TrainingMath.load(forE1rm: units.load(fromKg: e1rm), reps: reps.low, rpe: set.targetRpe ?? 8)
        return resolver.round(raw, with: resolver.implement(for: ex, gym: gym))
    }

    func loggedExerciseIds() throws -> Set<String> {
        try db.writer.read { db in Set(try String.fetchAll(db, sql: "SELECT DISTINCT exercise_id FROM session_exercise")) }
    }

    /// Replaces an exercise for the sets not yet done. Done sets stay with the old exercise
    /// (it keeps its place); the rest become a new exercise right after it, in the same
    /// superset if any. Set ids are kept, so guided mode stays on the same step.
    public func swap(_ draft: inout WorkoutDraft, item index: Int, to exerciseId: String, gym: Gym?) throws {
        guard draft.items.indices.contains(index), draft.items[index].exerciseId != exerciseId else { return }
        let old = draft.items[index]
        let units = try units()
        let custom = try db.writer.read { db in Dictionary(uniqueKeysWithValues: try CustomExercise.fetchAll(db).map { ($0.id, $0) }) }
        let info = info(exerciseId, custom: custom)
        let resolver = try resolver(units, gym: gym)

        var item = old
        item.exerciseId = exerciseId
        item.name = info.name
        item.measure = info.measure
        item.substitutedFor = old.substitutedFor ?? old.exerciseId
        item.cue = nil
        item.lastTime = try lastTime(exerciseId, measure: info.measure, units: units)
        item.implement = info.ex.map { resolver.implement(for: $0, gym: gym) }
        item.barKind = info.ex.flatMap { resolver.barKind(for: $0, gym: gym) }
        item.assisted = info.measure == .bodyweight && Self.isAssisted(exerciseId) ? true : nil
        let help = item.assisted == true
            ? try startingHelp(exerciseId, gym: gym, units: units, reps: old.sets.first?.targetReps?.low ?? 8,
                               rpe: old.sets.first?.targetRpe, implement: item.implement, resolver: resolver)
            : nil
        item.perSide = info.ex?.unilateral == true ? true : nil
        item.stretch = custom[exerciseId] == nil && Stretching.isStretch(exerciseId, catalog: catalog) ? true : nil
        item.alternates = ([old.substitutedFor ?? old.exerciseId] + (old.alternates ?? [])).filter { $0 != exerciseId }.nilIfEmpty
        let e1rm = info.measure == .loadReps ? try currentE1rmKg(exerciseId) : nil
        item.calibrate = info.measure == .loadReps && e1rm == nil

        func converted(_ s: WorkoutDraft.PlannedSet) -> WorkoutDraft.PlannedSet {
            var s = s
            if info.measure != old.measure {
                // Reps don't carry over to a timed hold (or back): use the app's defaults.
                s.targetReps = info.measure == .time ? nil : (s.targetReps ?? .exact(8))
                s.targetTimeS = info.measure == .time ? (s.targetTimeS ?? 30) : nil
                s.targetDistanceM = info.measure == .loadDistance ? s.targetDistanceM : nil
            }
            var load: Double?
            if item.assisted == true { load = help }
            if info.measure == .loadReps, let e1rm, let reps = s.targetReps {
                let raw = TrainingMath.load(forE1rm: units.load(fromKg: e1rm), reps: reps.low, rpe: s.targetRpe ?? 8)
                load = item.implement.map { resolver.round(raw, with: $0) } ?? TrainingMath.roundedLoad(raw)
            }
            s.suggestedLoad = load
            s.load = load
            s.reps = s.targetReps?.low
            s.timeS = s.targetTimeS
            s.distanceM = s.targetDistanceM
            s.rpe = nil
            return s
        }
        let isOpen: (WorkoutDraft.PlannedSet) -> Bool = { !$0.done && $0.skipped != true }
        guard old.sets.contains(where: isOpen) else { return }
        let finished = old.sets.filter { !isOpen($0) && $0.standIn != true }

        if finished.isEmpty {
            item.sets = old.sets.filter(isOpen).map(converted)
            draft.items[index] = item
        } else if old.groupKind != nil {
            // Superset rounds line up by set position: the new exercise takes the old one's
            // place with stand-ins for the rounds already done, and the done sets go just
            // ahead of the superset as their own exercise.
            item.id = UUID()
            item.sets = old.sets.map { s in
                guard !isOpen(s) else { return converted(s) }
                var stand = WorkoutDraft.PlannedSet(targetReps: s.targetReps, targetTimeS: s.targetTimeS)
                stand.skipped = true
                stand.standIn = true
                return stand
            }
            var done = old
            done.sets = finished
            done.groupKind = nil
            done.restBetweenS = nil
            done.roundRestS = nil
            draft.items[index] = item
            let first = draft.items.firstIndex { $0.group == old.group && $0.groupKind != nil } ?? index
            draft.items.insert(done, at: first)
        } else {
            // Keep the done sets as the old exercise; the swapped one follows it.
            draft.items[index].sets = finished
            item.id = UUID()
            item.sets = old.sets.filter(isOpen).map(converted)
            draft.items.insert(item, at: index + 1)
        }
    }
}
