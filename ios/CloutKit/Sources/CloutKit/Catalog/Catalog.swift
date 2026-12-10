import Foundation

/// The bundled exercise catalog, vocabulary, and gym presets (see catalog/ at the repo
/// root). Read-only; the user's own exercises live in the database.
public struct Catalog: Sendable {
    public struct Exercise: Codable, Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String
        public var aliases: [String]
        public var staple: Bool
        public var category: String
        public var pattern: String
        public var measure: Measure
        public var mechanic: String?
        public var level: String?
        public var unilateral: Bool?
        public var primary_muscles: [String]
        public var secondary_muscles: [String]
        public var equipment: [String]
        public var equipment_alternatives: [[String]]
        public var instructions: [String]
        public var images: [String]?
    }

    public struct EquipmentItem: Codable, Sendable {
        public var id: String
        public var label: String
        public var satisfies: [String]?
        public var cardio: Bool?
    }

    public struct Vocab: Codable, Sendable {
        public struct Labeled: Codable, Sendable { public var id: String; public var label: String }
        public var muscle_groups: [Labeled]
        public var equipment: [EquipmentItem]
        public var patterns: [Labeled]
    }

    public struct GymPreset: Codable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var items: [String]
        public var notes: String?
        public var default_weights: [String: AvailableWeights]?
    }

    public let exercises: [Exercise]
    public let vocab: Vocab
    public let presets: [GymPreset]
    private let byId: [String: Exercise]
    private let deprecated: [String: String]
    private let satisfies: [String: [String]]

    public static let shared: Catalog = try! Catalog(bundle: .module)
    static let resourceBundle = Bundle.module

    init(bundle: Bundle) throws {
        func load<T: Decodable>(_ name: String, _ type: T.Type) throws -> T {
            let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "CatalogData")!
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        }
        struct File: Decodable {
            struct Deprecated: Decodable { var id: String; var replaced_by: String }
            var exercises: [Exercise]
            var deprecated: [Deprecated]
        }
        struct Presets: Decodable { var presets: [GymPreset] }
        let file = try load("exercises", File.self)
        exercises = file.exercises
        vocab = try load("vocab", Vocab.self)
        presets = try load("gym-presets", Presets.self).presets
        byId = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        deprecated = Dictionary(uniqueKeysWithValues: file.deprecated.map { ($0.id, $0.replaced_by) })
        satisfies = Dictionary(uniqueKeysWithValues: vocab.equipment.map { ($0.id, $0.satisfies ?? []) })
    }

    public func exercise(_ id: String) -> Exercise? { byId[deprecated[id] ?? id] }

    /// Everything a set of items covers, following `satisfies` transitively.
    public func owned(_ items: [String]) -> Set<String> {
        var owned = Set<String>()
        var stack = items
        while let item = stack.popLast() {
            if owned.insert(item).inserted { stack += satisfies[item] ?? [] }
        }
        return owned
    }

    public func canDo(equipment: [String], alternatives: [[String]], owned: Set<String>) -> Bool {
        ([equipment] + alternatives).contains { $0.allSatisfy(owned.contains) }
    }
}

public enum Measure: String, Codable, Sendable, CaseIterable {
    case loadReps = "load_reps", bodyweight, reps, time, loadDistance = "load_distance"
}
