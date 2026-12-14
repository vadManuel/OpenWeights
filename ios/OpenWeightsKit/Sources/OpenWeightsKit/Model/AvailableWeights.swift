import Foundation

/// What loads a gym can make, in the user's load unit (docs/snapshot-schema.md).
public struct AvailableWeights: Codable, Sendable, Equatable, Hashable {
    public enum Dumbbells: Codable, Sendable, Equatable, Hashable {
        case list([Double])
        case range(min: Double, max: Double, step: Double)

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let list = try? c.decode([Double].self) { self = .list(list); return }
            struct R: Decodable { var min: Double; var max: Double; var step: Double }
            let r = try c.decode(R.self)
            self = .range(min: r.min, max: r.max, step: r.step)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .list(let l): try c.encode(l)
            case let .range(min, max, step): try c.encode(["min": min, "max": max, "step": step])
            }
        }

        public var available: [Double] {
            switch self {
            case .list(let l): return l.sorted()
            case let .range(min, max, step):
                guard step > 0, max >= min else { return [] }
                return stride(from: min, through: max + step / 1000, by: step).map { ($0 * 1000).rounded() / 1000 }
            }
        }
    }

    public var dumbbells: Dumbbells?
    public var kettlebells: [Double]?
    /// What's printed on the bells, "lb" or "kg", when it isn't the user's load unit; the
    /// numbers in `kettlebells` are then in this unit (a kilogram set in a pound gym).
    public var kettlebell_unit: String?
    public var barbell: Double?
    public var plates: [Double]?
    public var machine_step: Double?
    public var machine_max: Double?
    /// Bars other than the main one, when they differ from the standard weights
    /// (EZ 25 lb / 10 kg, trap 55 lb / 25 kg; a Smith bar is counted like the main bar).
    public var ez_bar: Double?
    public var trap_bar: Double?
    public var smith_bar: Double?
    /// Each machine's own numbers, by equipment id (chest_press_machine, cable_machine, …).
    /// A machine without an entry uses `machine_step`.
    public var machines: [String: MachineWeights]?

    public init(dumbbells: Dumbbells? = nil, kettlebells: [Double]? = nil, barbell: Double? = nil,
                plates: [Double]? = nil, machine_step: Double? = nil, machine_max: Double? = nil,
                ez_bar: Double? = nil, trap_bar: Double? = nil, smith_bar: Double? = nil,
                machines: [String: MachineWeights]? = nil, kettlebell_unit: String? = nil) {
        self.dumbbells = dumbbells; self.kettlebells = kettlebells; self.kettlebell_unit = kettlebell_unit; self.barbell = barbell
        self.plates = plates; self.machine_step = machine_step; self.machine_max = machine_max
        self.ez_bar = ez_bar; self.trap_bar = trap_bar; self.smith_bar = smith_bar
        self.machines = machines
    }
}

/// One machine's weights: a pinned stack (even steps, or every plate's number when the
/// steps are uneven), small add-on weights, or plates on horns with a sled.
public struct MachineWeights: Codable, Sendable, Equatable, Hashable {
    /// What's printed on the stack, "lb" or "kg". Nil: the user's load unit. Every other
    /// number here is in this unit.
    public var unit: String?
    /// Loads with plates on horns (the gym's plates) instead of a pinned stack.
    public var plates: Bool?
    /// An even stack: lightest pin, the step between pins, heaviest pin.
    public var min: Double?
    public var step: Double?
    public var max: Double?
    /// An uneven stack: every pin's number, lightest first. Wins over min/step/max.
    public var values: [Double]?
    /// Small weights that add to any pin (a 2.5 on top of the stack): any combination.
    public var addons: [Double]?
    /// Plate-loaded: what the sled counts as. Nil: the sled isn't counted.
    public var sled: Double?
    /// Cable machines: one stack or two.
    public var stacks: Int?
    /// What the user calls this one when the gym has more than one ("By the window").
    public var name: String?
    /// More of the same machine with their own numbers (a second lat pulldown in kg). Their
    /// own `others` are ignored.
    public var others: [MachineWeights]?

    public init(unit: String? = nil, plates: Bool? = nil, min: Double? = nil, step: Double? = nil, max: Double? = nil,
                values: [Double]? = nil, addons: [Double]? = nil, sled: Double? = nil, stacks: Int? = nil,
                name: String? = nil, others: [MachineWeights]? = nil) {
        self.unit = unit; self.plates = plates; self.min = min; self.step = step; self.max = max
        self.values = values; self.addons = addons; self.sled = sled; self.stacks = stacks
        self.name = name; self.others = others
    }

    /// Every machine of this kind at the gym: this one first, then the others.
    public var all: [MachineWeights] {
        var first = self
        first.others = nil
        return [first] + (others ?? []).map { var o = $0; o.others = nil; return o }
    }

    /// One of them by its place in `all` (0 is this one); the first when it's out of range.
    public func variant(_ index: Int?) -> MachineWeights {
        let list = all
        return list.indices.contains(index ?? 0) ? list[index ?? 0] : list[0]
    }

    /// The name to show for the one at `index`: its own, else "<Machine> 1", "<Machine> 2".
    public func label(_ index: Int, machine: String) -> String {
        let list = all
        let n = list.indices.contains(index) ? (list[index].name ?? "").trimmingCharacters(in: .whitespaces) : ""
        return n.isEmpty ? "\(machine) \(index + 1)" : n
    }

    /// The pins, lightest first, in the machine's unit. Without a heaviest, an even stack
    /// runs 20 pins (enough for any real stack, and the resolver never needs more).
    public func pins(defaultStep: Double) -> [Double] {
        if let values, !values.isEmpty { return values.sorted() }
        let step = (step ?? defaultStep) > 0 ? (step ?? defaultStep) : defaultStep
        let lo = min ?? step
        let hi = Swift.max(lo, max ?? lo + step * 19)
        return stride(from: lo, through: hi + step / 1000, by: step).map { ($0 * 1000).rounded() / 1000 }
    }

    /// Every load the stack can make with its add-ons, lightest first, in the machine's unit.
    public func loads(defaultStep: Double) -> [Double] {
        var extra: Set<Double> = [0]
        for a in addons ?? [] where a > 0 { extra.formUnion(extra.map { (($0 + a) * 1000).rounded() / 1000 }) }
        var out = Set<Double>()
        for p in pins(defaultStep: defaultStep) { for e in extra { out.insert(((p + e) * 1000).rounded() / 1000) } }
        return out.sorted()
    }
}
