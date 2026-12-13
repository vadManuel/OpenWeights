import Foundation

/// Rarely-queried, single-value data lives in a key/value table as JSON.
public enum SettingKey: String, Sendable {
    case account, units, profile, goals, schedule, gymSettings = "gym_settings", sharing, program
    case activeWorkout = "active_workout"
    case awards
    /// Apple Health: connected, what comes in, whether workouts are saved (HealthSettings).
    case health
    /// When Health was last read (HealthReadState). Left out of backups, so a restore reads again.
    case healthRead = "health_read"
}

/// Which awards the user has already been shown, so a new one is celebrated once.
public struct AwardsSeen: Codable, Sendable, Equatable {
    public var keys: [String]
    /// The "we went through your history" note was closed.
    public var introDone: Bool
    public init(keys: [String], introDone: Bool = false) { self.keys = keys; self.introDone = introDone }
}

public struct AccountSettings: Codable, Sendable, Equatable {
    public var token: String
    public var server: URL
    public var lastUploadedSnapshotId: String?
    public var lastSyncAt: Date?
    /// What the last uploaded history document hashed to (as_of left out), to skip re-uploads.
    public var lastHistoryDigest: String?
}

public struct Units: Codable, Sendable, Equatable {
    public enum Load: String, Codable, Sendable { case kg, lb }
    public enum Distance: String, Codable, Sendable { case km, mi }
    public enum Swim: String, Codable, Sendable { case m, yd }
    public var load: Load
    public var body_weight: Load
    public var distance: Distance
    public var swim_distance: Swim

    public static let metric = Units(load: .kg, body_weight: .kg, distance: .km, swim_distance: .m)
    public static let imperial = Units(load: .lb, body_weight: .lb, distance: .mi, swim_distance: .yd)

    public static let kgPerLb = 0.45359237
    public func load(fromKg kg: Double) -> Double { load == .kg ? kg : kg / Self.kgPerLb }
    public func kg(fromLoad v: Double) -> Double { load == .kg ? v : v * Self.kgPerLb }
    public func bodyWeight(fromKg kg: Double) -> Double { body_weight == .kg ? kg : kg / Self.kgPerLb }
    public func distance(fromMeters m: Double) -> Double { distance == .km ? m / 1000 : m / 1609.344 }
}

public struct HeartRateProfile: Codable, Sendable, Equatable {
    public var max_bpm: Double
    public var max_source: String // measured | estimated
    public var resting_bpm: Double?

    /// Zone lower bounds Z1–Z5 (bpm): heart-rate reserve when resting HR is known, else % of max.
    public var zones: [Double] {
        let fractions = [0.5, 0.6, 0.7, 0.8, 0.9]
        if let r = resting_bpm { return fractions.map { (r + $0 * (max_bpm - r)).rounded() } }
        return fractions.map { ($0 * max_bpm).rounded() }
    }

    public var zoneModel: String { resting_bpm == nil ? "pct_max" : "hrr" }
}

public struct Profile: Codable, Sendable, Equatable {
    public var birth_year: Int? // stored on the phone; only age goes in the snapshot
    public var sex: String? // female | male
    public var height_cm: Double?
    public var experience: String // beginner | intermediate | advanced
    public var training_age_years: Double?
    public var cardio_experience: String?
    public var heart_rate: HeartRateProfile?

    public init(experience: String = "beginner") { self.experience = experience }
}

public struct Goals: Codable, Sendable, Equatable {
    public struct TargetLift: Codable, Sendable, Equatable {
        public var exercise_id: String; public var target_e1rm_kg: Double; public var by: String?
    }
    public struct TargetEvent: Codable, Sendable, Equatable {
        public var modality: String; public var description: String
        public var distance_m: Double?; public var target_time_s: Int?; public var date: String?
    }
    public var primary: String
    public var secondary: [String]
    public var focus_muscles: [String]
    public var target_lifts: [TargetLift]
    public var target_events: [TargetEvent]
    public var notes: String?

    public init(primary: String = "general_fitness") {
        self.primary = primary; secondary = []; focus_muscles = []; target_lifts = []; target_events = []
    }
}

public struct SchedulePrefs: Codable, Sendable, Equatable {
    public var target_sessions_per_week: Int
    public var preferred_days: [String]
    public var session_minutes: Int

    public init(target_sessions_per_week: Int = 3, preferred_days: [String] = [], session_minutes: Int = 60) {
        self.target_sessions_per_week = target_sessions_per_week
        self.preferred_days = preferred_days; self.session_minutes = session_minutes
    }
}

public struct GymSettings: Codable, Sendable, Equatable {
    public var default_gym_id: String
    public var by_day: [String: String]

    public init(default_gym_id: String, by_day: [String: String] = [:]) {
        self.default_gym_id = default_gym_id
        self.by_day = by_day
    }
}

/// What the user lets the assistant see. Everything is shared by default.
public struct Sharing: Codable, Sendable, Equatable {
    public var body: Bool
    public var notes: Bool

    public init(body: Bool = true, notes: Bool = true) { self.body = body; self.notes = notes }
}
