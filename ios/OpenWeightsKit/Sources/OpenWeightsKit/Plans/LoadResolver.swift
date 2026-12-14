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
        /// A stack with its own numbers: uneven pins, add-ons, or marked in the other unit.
        case machine(MachineStack)
        /// Kettlebells marked in the other unit (16 kg bells in a pound gym): the bells are
        /// the stack's pins, with no add-ons.
        case bells(MachineStack)

        /// Numbers printed in another unit than the user's: sets show and take loads in it.
        public var marked: MachineStack? {
            switch self {
            case let .machine(m) where abs(m.factor - 1) > 1e-9, let .bells(m) where abs(m.factor - 1) > 1e-9: m
            default: nil
            }
        }
    }

    /// A stack set up in the gym editor, resolved: every load it makes in the user's unit,
    /// and what's printed on it, so a set can say "Pin at 45, plus 2.5" in the stack's unit.
    public struct MachineStack: Codable, Equatable, Hashable, Sendable {
        /// Every makeable load, lightest first, in the user's load unit.
        public var loads: [Double]
        /// The pins, lightest first, in the stack's unit.
        public var pins: [Double]
        public var addons: [Double]
        /// "lb" or "kg": the stack's unit.
        public var unit: String
        /// User units per stack unit (2.2046 for a kg stack and a pound user; 1 when the same).
        public var factor: Double

        public init(loads: [Double], pins: [Double], addons: [Double], unit: String, factor: Double) {
            self.loads = loads; self.pins = pins; self.addons = addons; self.unit = unit; self.factor = factor
        }

        /// A load in the user's unit, as the stack counts it.
        public func onStack(_ load: Double) -> Double { (load / factor * 100).rounded() / 100 }

        /// The pin and add-ons that make `load` (user units), fewest add-ons; nil if none does.
        public func setting(for load: Double) -> (pin: Double, addons: [Double])? {
            let x = onStack(load)
            var combos: [[Double]] = [[]]
            for a in addons.sorted(by: >) { combos += combos.map { $0 + [a] } }
            for c in combos.sorted(by: { $0.count < $1.count }) {
                let rest = x - c.reduce(0, +)
                if let pin = pins.first(where: { abs($0 - rest) < 0.02 }) { return (pin, c) }
            }
            return nil
        }
    }

    /// Sled weights for this gym's plate-loaded machines, by exercise id, in the user's units.
    public var sleds: [String: Double] = [:]
    /// Which of the gym's machines of a kind an exercise uses, by exercise id (0 = the first),
    /// when the gym has more than one (two lat pulldowns).
    public var machineChoice: [String: Int] = [:]

    /// Equipment that loads through a stack or horns: the named machines, cables, the leg
    /// press, and the old "machines" item.
    public static let machineIds: Set<String> = [
        "machines", "cable_machine", "lat_pulldown", "leg_press", "hack_squat_machine", "leg_extension_machine",
        "leg_curl_machine", "hip_abductor_machine", "hip_adductor_machine", "calf_raise_machine", "chest_press_machine",
        "shoulder_press_machine", "pec_deck_machine", "row_machine", "t_bar_row_machine", "assisted_pull_up_machine",
        "biceps_curl_machine", "triceps_extension_machine", "seated_dip_machine", "ab_crunch_machine",
    ]

    /// A machine's own numbers at this gym: its entry, or the entry of an item it comes
    /// with (a cable machine's stack for the lat pulldown it covers).
    public func machineWeights(_ id: String, gym: Gym?) -> MachineWeights? {
        guard let w = gym?.weights?.machines else { return nil }
        if let m = w[id] { return m }
        for item in gym?.items ?? [] where item != id {
            if let m = w[item], catalog.owned([item]).contains(id) { return m }
        }
        return nil
    }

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
        let machine = usable.first { Self.machineIds.contains($0) }
        let settings = machine.flatMap { machineWeights($0, gym: gym)?.variant(machineChoice[exercise.id]) }
        if let machine, settings?.plates ?? (machine == "leg_press") {
            let sled = sleds[exercise.id] ?? settings?.sled.map { $0 * factor(settings?.unit) }
            return .plateLoaded(sled: sled, platePairs: plates)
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
            if let bells = w?.kettlebells, let unit = w?.kettlebell_unit, unit != units.load.rawValue {
                let f = factor(unit)
                let sorted = bells.sorted()
                return .bells(MachineStack(loads: sorted.map { ($0 * f * 1000).rounded() / 1000 }, pins: sorted, addons: [], unit: unit, factor: f))
            }
            return .kettlebells(w?.kettlebells ?? (lb ? [18, 26, 35, 44, 53, 62, 70] : [8, 12, 16, 20, 24, 28, 32]))
        }
        if machine != nil {
            let fallback = w?.machine_step ?? (lb ? 10 : 5)
            guard let m = settings else { return .stack(step: fallback, max: w?.machine_max) }
            let unit = m.unit ?? units.load.rawValue
            let f = factor(unit)
            // In its own unit a stack steps like one: 5 kg, 10 lb, unless it says otherwise.
            let step = m.step ?? (unit == units.load.rawValue ? fallback : (unit == "kg" ? 5 : 10))
            let simple = m.values == nil && (m.addons ?? []).isEmpty && unit == units.load.rawValue && (m.min == nil || m.min == step)
            if simple { return .stack(step: step, max: m.max ?? w?.machine_max) }
            return .machine(MachineStack(loads: m.loads(defaultStep: step).map { ($0 * f * 1000).rounded() / 1000 },
                                         pins: m.pins(defaultStep: step), addons: (m.addons ?? []).sorted(), unit: unit, factor: f))
        }
        return .free(step: lb ? 5 : 2.5)
    }

    /// User load units per one of `unit` ("lb"/"kg"; nil = the user's own).
    func factor(_ unit: String?) -> Double {
        guard let unit, unit != units.load.rawValue else { return 1 }
        return unit == "kg" ? units.load(fromKg: 1) : 0.45359237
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
        case .machine(let m), .bells(let m):
            return m.loads.last { $0 <= target + 1e-6 } ?? m.loads.first ?? target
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
