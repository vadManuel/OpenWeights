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
    public var barbell: Double?
    public var plates: [Double]?
    public var machine_step: Double?
    public var machine_max: Double?
    /// Bars other than the main one, when they differ from the standard weights
    /// (EZ 25 lb / 10 kg, trap 55 lb / 25 kg; a Smith bar is counted like the main bar).
    public var ez_bar: Double?
    public var trap_bar: Double?
    public var smith_bar: Double?

    public init(dumbbells: Dumbbells? = nil, kettlebells: [Double]? = nil, barbell: Double? = nil,
                plates: [Double]? = nil, machine_step: Double? = nil, machine_max: Double? = nil,
                ez_bar: Double? = nil, trap_bar: Double? = nil, smith_bar: Double? = nil) {
        self.dumbbells = dumbbells; self.kettlebells = kettlebells; self.barbell = barbell
        self.plates = plates; self.machine_step = machine_step; self.machine_max = machine_max
        self.ez_bar = ez_bar; self.trap_bar = trap_bar; self.smith_bar = smith_bar
    }
}
