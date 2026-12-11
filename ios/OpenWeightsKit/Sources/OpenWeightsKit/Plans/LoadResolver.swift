import Foundation

/// Turns a prescription ("5 @ RPE 8") into a load the gym can actually make, from the
/// user's current estimated 1RM (docs/plan-schema.md → "the phone resolves numbers").
/// Loads round **down**, so the set is never harder than prescribed.
public struct LoadResolver: Sendable {
    public var units: Units
    public var catalog: Catalog

    public init(units: Units, catalog: Catalog = .shared) {
        self.units = units
        self.catalog = catalog
    }

    public enum Implement: Codable, Equatable, Hashable, Sendable {
        case barbell(bar: Double, platePairs: [Double])
        case dumbbells([Double])
        case kettlebells([Double])
        case stack(step: Double, max: Double?)
        case free(step: Double)
        /// A plate-loaded machine (leg press): plates go on each horn; the sled counts toward
        /// the load once its weight is known (saved per machine), and isn't counted until then.
        case plateLoaded(sled: Double?, platePairs: [Double])
    }

    /// Sled weights for this gym's plate-loaded machines, by exercise id, in the user's units.
    public var sleds: [String: Double] = [:]

    /// Target load in the user's units, before rounding. Nil when it can't be known yet
    /// (no history for an RPE target: the app runs calibration sets instead).
    public func target(_ intensity: Intensity, reps: Reps?, measure: Measure, e1rmKg: Double?, topSet: Double?) -> Double? {
        if let fixed = intensity.load { return fixed }
        guard measure == .loadReps else { return nil }
        if let pct = intensity.pct_of_top { return topSet.map { $0 * pct } }
        guard let e1rm = e1rmKg.map({ units.load(fromKg: $0) }) else { return nil }
        if let pct = intensity.pct_e1rm { return e1rm * pct }
        if let rpe = intensity.rpe, let reps { return TrainingMath.load(forE1rm: e1rm, reps: reps.low, rpe: rpe) }
        return nil
    }

    /// Which implement an exercise uses at this gym, with the gym's weights or sensible defaults.
    public func implement(for exercise: Catalog.Exercise, gym: Gym?) -> Implement {
        let owned = catalog.owned(gym?.items ?? [])
        let options = [exercise.equipment] + exercise.equipment_alternatives
        let usable = options.first { $0.allSatisfy(owned.contains) } ?? exercise.equipment
        let w = gym?.weights
        let lb = units.load == .lb
        let plates = w?.plates ?? (lb ? [45, 45, 45, 45, 25, 10, 5, 5, 2.5] : [20, 20, 20, 20, 10, 5, 2.5, 2.5, 1.25])
        if usable.contains("leg_press") {
            return .plateLoaded(sled: sleds[exercise.id], platePairs: plates)
        }
        if let kind = Self.barKind(usable) {
            let main = w?.barbell ?? (lb ? 45 : 20)
            let bar: Double = switch kind {
            case "ez_bar": w?.ez_bar ?? (lb ? 25 : 10)
            case "trap_bar": w?.trap_bar ?? (lb ? 55 : 25)
            case "smith_machine": w?.smith_bar ?? main
            default: main
            }
            return .barbell(bar: bar, platePairs: plates)
        }
        if usable.contains(where: { $0 == "dumbbells" || $0 == "adjustable_dumbbells" }) {
            let list = w?.dumbbells?.available ?? (lb ? Array(stride(from: 5.0, through: 100, by: 5)) : Array(stride(from: 2.0, through: 50, by: 2)))
            return .dumbbells(list)
        }
        if usable.contains("kettlebells") {
            return .kettlebells(w?.kettlebells ?? (lb ? [18, 26, 35, 44, 53, 62, 70] : [8, 12, 16, 20, 24, 28, 32]))
        }
        if usable.contains(where: { ["cable_machine", "lat_pulldown", "machines", "leg_press"].contains($0) }) {
            return .stack(step: w?.machine_step ?? (lb ? 10 : 5), max: w?.machine_max)
        }
        return .free(step: lb ? 5 : 2.5)
    }

    /// Which bar an exercise uses at this gym: "barbell", "ez_bar", "trap_bar" or
    /// "smith_machine"; nil when it isn't a bar exercise.
    public func barKind(for exercise: Catalog.Exercise, gym: Gym?) -> String? {
        let owned = catalog.owned(gym?.items ?? [])
        let options = [exercise.equipment] + exercise.equipment_alternatives
        let usable = options.first { $0.allSatisfy(owned.contains) } ?? exercise.equipment
        return usable.contains("leg_press") ? nil : Self.barKind(usable)
    }

    static func barKind(_ equipment: [String]) -> String? {
        ["smith_machine", "trap_bar", "ez_bar", "barbell"].first { equipment.contains($0) }
    }

    /// Largest makeable load ≤ target (or the lightest available if the target is lighter).
    public func round(_ target: Double, with implement: Implement) -> Double {
        switch implement {
        case let .barbell(bar, pairs):
            let perSide = Self.subsetSums(pairs).filter { bar + 2 * $0 <= target + 1e-6 }.max() ?? 0
            return bar + 2 * perSide
        case .dumbbells(let list), .kettlebells(let list):
            let sorted = list.sorted()
            return sorted.last { $0 <= target + 1e-6 } ?? sorted.first ?? target
        case let .stack(step, max):
            let v = Swift.max(step, (target / step).rounded(.down) * step)
            return max.map { Swift.min($0, v) } ?? v
        case .free(let step):
            return Swift.max(0, (target / step).rounded(.down) * step)
        case let .plateLoaded(sled, pairs):
            let base = sled ?? 0
            let perSide = Self.subsetSums(pairs).filter { base + 2 * $0 <= target + 1e-6 }.max() ?? 0
            return base + 2 * perSide
        }
    }

    /// The plates on each side for a barbell load, heaviest first, using the fewest plates
    /// the gym has. Nil when the load can't be made exactly (or isn't a barbell).
    public static func platesPerSide(load: Double, implement: Implement) -> [Double]? {
        let bar: Double, pairs: [Double]
        switch implement {
        case let .barbell(b, p): bar = b; pairs = p
        case let .plateLoaded(sled, p): bar = sled ?? 0; pairs = p
        default: return nil
        }
        let perSide = ((load - bar) / 2 * 1000).rounded() / 1000
        if abs(perSide) < 0.001 { return [] }
        guard perSide > 0, pairs.count <= 16 else { return nil }
        let sorted = pairs.sorted(by: >)
        // Largest first almost always works for real plate sets, and it's cheap.
        var greedy: [Double] = [], left = perSide
        for p in sorted where p <= left + 0.001 { greedy.append(p); left -= p }
        if abs(left) < 0.001 { return greedy }
        var best: [Double]?
        for mask in 1..<(1 << sorted.count) {
            var sum = 0.0, chosen: [Double] = []
            for (i, p) in sorted.enumerated() where mask & (1 << i) != 0 { sum += p; chosen.append(p) }
            if abs(sum - perSide) < 0.001, chosen.count < (best?.count ?? .max) { best = chosen }
        }
        return best
    }

    /// Every per-side total a set of plate pairs can make.
    static func subsetSums(_ pairs: [Double]) -> Set<Double> {
        var sums: Set<Double> = [0]
        for p in pairs { sums.formUnion(sums.map { (($0 + p) * 1000).rounded() / 1000 }) }
        return sums
    }
}
