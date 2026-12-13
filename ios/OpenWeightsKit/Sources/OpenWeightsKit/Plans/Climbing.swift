import Foundation

/// One grade climbed in a session: how many tries, how many sent. Boulders and rope routes
/// mix in one session; the grade's scale says which it is.
public struct Climb: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case boulder, rope }
    public var kind: Kind
    public var grade: String
    /// v | font | vrange | colors (boulders); yds | ydspm | french | colors (ropes).
    public var scale: String
    /// Place in its scale, 1 = easiest: orders hardest first, and says what a color means.
    public var rank: Int?
    public var tries: Int
    public var sent: Int

    public init(kind: Kind, grade: String, scale: String, rank: Int?, tries: Int = 1, sent: Int = 0) {
        self.kind = kind; self.grade = grade; self.scale = scale; self.rank = rank
        self.tries = max(1, tries); self.sent = min(max(0, sent), self.tries)
    }
}

/// How a gym's walls are graded: one scale for its bouldering wall, one for its rope wall.
/// A color circuit lists the gym's colors, easiest first.
public struct ClimbingGrades: Codable, Sendable, Equatable, Hashable {
    public var boulder: String
    public var rope: String
    public var boulderColors: [String]
    public var ropeColors: [String]

    public init(boulder: String = "v", rope: String = "yds", boulderColors: [String] = [], ropeColors: [String] = []) {
        self.boulder = boulder; self.rope = rope; self.boulderColors = boulderColors; self.ropeColors = ropeColors
    }

    /// V-scale and YDS with letters: outdoors, and where a gym hasn't said.
    public static let standard = ClimbingGrades()

    public static let boulderScales = ["v", "font", "vrange", "colors"]
    public static let ropeScales = ["yds", "ydspm", "french", "colors"]

    public func scale(_ kind: Climb.Kind) -> String { kind == .boulder ? boulder : rope }
    public func colors(_ kind: Climb.Kind) -> [String] { kind == .boulder ? boulderColors : ropeColors }

    /// The grades to pick from, easiest first.
    public func grades(_ kind: Climb.Kind) -> [String] {
        let s = scale(kind)
        return s == "colors" ? colors(kind) : Self.list(s)
    }

    /// A route at this gym: its grade, scale and place in the scale.
    public func climb(_ kind: Climb.Kind, grade: String) -> Climb {
        let list = grades(kind)
        return Climb(kind: kind, grade: grade, scale: scale(kind), rank: list.firstIndex(of: grade).map { $0 + 1 })
    }

    public static func list(_ scale: String) -> [String] {
        switch scale {
        case "v": return ["VB"] + (0...17).map { "V\($0)" }
        case "font":
            return ["3", "4", "4+", "5", "5+"] + (6...8).flatMap { n in ["A", "A+", "B", "B+", "C", "C+"].map { "\(n)\($0)" } } + ["9A"]
        case "vrange": return ["VB–V0", "V0–V2", "V1–V3", "V2–V4", "V3–V5", "V4–V6", "V5–V7", "V6–V8", "V8+"]
        case "yds": return (5...9).map { "5.\($0)" } + (10...15).flatMap { n in ["a", "b", "c", "d"].map { "5.\(n)\($0)" } }
        case "ydspm": return (5...9).map { "5.\($0)" } + (10...15).flatMap { n in ["−", "", "+"].map { "5.\(n)\($0)" } }
        case "french":
            return ["4a", "4b", "4c", "5a", "5b", "5c"] + (6...8).flatMap { n in ["a", "a+", "b", "b+", "c", "c+"].map { "\(n)\($0)" } }
                + ["9a", "9a+", "9b", "9b+", "9c"]
        default: return []
        }
    }

    public static func scaleName(_ scale: String) -> String {
        ["v": "V-scale", "font": "Font", "vrange": "V ranges", "colors": "Colors",
         "yds": "YDS a–d", "ydspm": "YDS −/+", "french": "French"][scale] ?? scale
    }

    /// The tape colors people name, for a gym's circuit.
    public static let palette = ["White", "Yellow", "Orange", "Pink", "Red", "Purple", "Blue", "Teal", "Green", "Brown", "Gray", "Black"]
}

extension Gym {
    /// Which walls this gym has: the old single item counts as both.
    public var hasBoulderingWall: Bool { items.contains("bouldering_wall") || items.contains("climbing_wall") }
    public var hasRopeWall: Bool { items.contains("rope_wall") || items.contains("climbing_wall") }
    public var grades: ClimbingGrades { climbing ?? .standard }

    /// The kinds a climbing session here can log: the walls it has, or both when it has none
    /// ticked (outdoors, or not set up yet).
    public var climbKinds: [Climb.Kind] {
        let kinds = [hasBoulderingWall ? Climb.Kind.boulder : nil, hasRopeWall ? .rope : nil].compactMap { $0 }
        return kinds.isEmpty ? Climb.Kind.allCases : kinds
    }
}

extension Array where Element == Climb {
    /// Hardest first within each kind; boulders before ropes.
    public var hardestFirst: [Climb] {
        sorted { a, b in
            if a.kind != b.kind { return a.kind == .boulder }
            return (a.rank ?? 0) > (b.rank ?? 0)
        }
    }
}
