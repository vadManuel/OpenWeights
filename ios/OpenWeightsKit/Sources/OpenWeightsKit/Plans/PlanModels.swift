import Foundation

/// Plans as the assistant sends them (docs/plan-schema.md; validated by server/src/plan.ts).
public struct WorkoutPlan: Codable, Sendable, Equatable {
    public var based_on_snapshot_id: String
    public var program_id: String?
    public var supersedes: [String]?
    public var rationale: String
    public var sessions: [SessionPlan]
    public var new_exercises: [NewExercise]?
}

public struct ProgramPlan: Codable, Sendable, Equatable {
    public struct Week: Codable, Sendable, Equatable {
        public var week: Int
        public var phase: String
        public var rpe_offset: Double?
        public var volume_scale: Double?
        /// Multiplies this week's cardio (time, distance or interval rounds; not warm-up or
        /// cool-down pieces). 1 by default.
        public var cardio_scale: Double?
        public var note: String?
        /// One line per workout, in rotation order (#20).
        public var encouragement: [String]?
    }
    public var based_on_snapshot_id: String
    public var replaces_program_id: String?
    public var name: String
    public var intent: String
    public var start_date: String
    public var split: String
    public var days: [String]?
    public var templates: [SessionPlan]
    public var rotation: [String]
    public var weeks: [Week]
    public var new_exercises: [NewExercise]?
    /// Workouts the user moved to another day on the phone, by entry id ("w2-3") → day.
    public var moved: [String: String]?
    /// Weeks run Monday to Sunday: week 1 is the rest of the week the program starts in
    /// (owner, Dec 16). Stamped by the phone on programs it receives from then on; programs
    /// already running keep 7-day blocks from their start, so logged workouts stay matched.
    public var calendar_weeks: Bool?
    /// Cardio blocks with `progression: "auto"`: where each stands, by template and block
    /// ("R1:2"). Written by the phone after each session; starts at 1.
    public var cardio_progress: [String: CardioProgress]?

    /// The day week `n` begins: its Monday (week 1: the start date), or the old 7-day blocks.
    public func weekStart(_ n: Int, calendar: LocalCalendar) -> String {
        guard calendar_weeks == true else { return calendar.adding(days: 7 * (n - 1), to: start_date) }
        return n <= 1 ? start_date : calendar.adding(days: 7 * (n - 1), to: calendar.weekStart(start_date))
    }

    /// Which week a day falls in (1 before the start).
    public func week(of day: String, calendar: LocalCalendar) -> Int {
        let from = calendar_weeks == true ? calendar.weekStart(start_date) : start_date
        return max(1, calendar.days(from: from, to: day) / 7 + 1)
    }
}

public struct SessionPlan: Codable, Sendable, Equatable, Identifiable {
    public var ref: String
    public var name: String
    public var date: String?
    public var gym_id: String?
    public var estimated_minutes: Int
    public var intent: String?
    /// Words of support for this workout, shown as it starts (#20).
    public var encouragement: String?
    public var warmup: String?
    public var blocks: [Block]
    public var id: String { ref }
}

public struct Block: Codable, Sendable, Equatable {
    public var type: String // straight | superset | circuit | cardio
    public var phase: String?
    public var exercises: [Prescription]?
    public var rest_between_s: Int?
    public var format: String?
    public var rounds: Int?
    public var time_cap_s: Int?
    public var rest_between_rounds_s: Int?
    public var modality: String?
    public var indoor: Bool?
    /// The machine's level or damper for the whole block (elliptical, indoor bike, stair climber, rower, ski erg).
    public var resistance: Double?
    /// Cardio: "auto" grows the block a little after each session that went well (in a
    /// program), up to `max_minutes` / `max_distance`; "fixed" (default) keeps it as planned.
    public var progression: String?
    public var max_minutes: Double?
    public var max_distance: Double?
    public var segments: [Segment]?
}

public struct Prescription: Codable, Sendable, Equatable {
    public var exercise_id: String
    public var name: String
    public var sets: [SetGroup]
    public var rest_s: Int?
    public var alternates: [String]?
    public var tempo: String?
    public var per_side: Bool?
    public var progression: String?
    public var cue: String?
}

public struct SetGroup: Codable, Sendable, Equatable {
    public var count: Int
    public var kind: String?
    public var reps: Reps?
    public var time_s: Int?
    public var distance_m: Double?
    public var intensity: Intensity
}

public enum Reps: Codable, Sendable, Equatable {
    case exact(Int)
    case range(Int, Int)

    public var low: Int { switch self { case .exact(let n): n; case .range(let a, _): a } }
    public var high: Int { switch self { case .exact(let n): n; case .range(_, let b): b } }
    public var label: String { switch self { case .exact(let n): "\(n)"; case let .range(a, b): "\(a)–\(b)" } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) { self = .exact(n); return }
        let r = try c.decode([Int].self)
        guard r.count == 2 else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "reps range needs 2 numbers") }
        self = .range(r[0], r[1])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .exact(let n): try c.encode(n); case let .range(a, b): try c.encode([a, b]) }
    }
}

public struct Intensity: Codable, Sendable, Equatable {
    public var rpe: Double?
    public var pct_e1rm: Double?
    public var pct_of_top: Double?
    public var load: Double?
    public var bodyweight: Bool?
    public var assisted: Bool?

    public init(rpe: Double? = nil, pct_e1rm: Double? = nil, pct_of_top: Double? = nil, load: Double? = nil,
                bodyweight: Bool? = nil, assisted: Bool? = nil) {
        self.rpe = rpe; self.pct_e1rm = pct_e1rm; self.pct_of_top = pct_of_top; self.load = load
        self.bodyweight = bodyweight; self.assisted = assisted
    }
}

public struct Segment: Codable, Sendable, Equatable {
    public var kind: String
    public var duration_s: Int?
    public var distance: Double?
    public var target: CardioTarget?
    /// Treadmill incline, %, beside the target.
    public var incline_pct: Double?
    public var times: Int?
    public var segments: [Segment]?
}

public struct CardioTarget: Codable, Sendable, Equatable {
    public var zone: Int?
    public var zone_range: [Int]?
    public var pace: String?
    public var power_w: Double?
    public var rpe: Double?
}

public struct NewExercise: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var pattern: String
    public var measure: Measure
    public var primary_muscles: [String]
    public var secondary_muscles: [String]?
    public var equipment: [String]
    public var equipment_alternatives: [[String]]?
    public var instructions: String
}

extension PlanRecord {
    public var workoutPlan: WorkoutPlan? { payload["plan"].flatMap { try? $0.decoded(WorkoutPlan.self) } }
    public var programPlan: ProgramPlan? { payload["program"].flatMap { try? $0.decoded(ProgramPlan.self) } }
}

extension JSONValue {
    public func decoded<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder.stable.encode(self))
    }
}
