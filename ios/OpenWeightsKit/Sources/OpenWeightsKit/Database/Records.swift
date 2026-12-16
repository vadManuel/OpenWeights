import Foundation
import GRDB

// Tables mirror what the snapshot needs (docs/snapshot-schema.md). Loads are stored in
// kilograms and distances in meters; conversion to the user's units happens only when
// displaying or building the snapshot. Columns are snake_case; properties camelCase.

protocol AppRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {}

extension AppRecord {
    public static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy { .convertFromSnakeCase }
    public static var databaseColumnEncodingStrategy: DatabaseColumnEncodingStrategy { .convertToSnakeCase }
}

public struct Gym: AppRecord, Equatable, Hashable {
    public static let databaseTableName = "gym"
    public var id: String
    public var name: String
    public var items: [String]
    public var weights: AvailableWeights?
    public var notes: String?
    public var temporaryFrom: String? // YYYY-MM-DD; with temporaryUntil: a trip, the default gym on those dates
    public var temporaryUntil: String? // YYYY-MM-DD
    public var updatedBy: String // user | assistant
    public var updatedAt: Date
    public var archivedAt: Date?
    /// How its bouldering and rope walls are graded (nil: the standard scales).
    public var climbing: ClimbingGrades?

    public init(id: String = ULID.make(), name: String, items: [String], weights: AvailableWeights? = nil,
                notes: String? = nil, temporaryFrom: String? = nil, temporaryUntil: String? = nil, updatedBy: String = "user",
                updatedAt: Date = .now, archivedAt: Date? = nil) {
        self.id = id; self.name = name; self.items = items; self.weights = weights; self.notes = notes
        self.temporaryFrom = temporaryFrom; self.temporaryUntil = temporaryUntil; self.updatedBy = updatedBy; self.updatedAt = updatedAt
        self.archivedAt = archivedAt
    }
}

public struct ConstraintRecord: AppRecord, Equatable {
    public static let databaseTableName = "constraint_item"
    public var id: String
    public var kind: String // injury | avoid_exercise | avoid_movement | preference
    public var description: String
    public var muscles: [String]
    public var exerciseIds: [String]
    public var severity: String? // mild | moderate | severe
    public var since: String?
    public var until: String?

    public init(id: String = ULID.make(), kind: String, description: String, muscles: [String] = [],
                exerciseIds: [String] = [], severity: String? = nil, since: String? = nil, until: String? = nil) {
        self.id = id; self.kind = kind; self.description = description; self.muscles = muscles
        self.exerciseIds = exerciseIds; self.severity = severity; self.since = since; self.until = until
    }
}

public struct CustomExercise: AppRecord, Equatable {
    public static let databaseTableName = "custom_exercise"
    public var id: String // custom:<slug>
    public var name: String
    public var pattern: String
    public var measure: Measure
    public var primaryMuscles: [String]
    public var secondaryMuscles: [String]
    public var equipment: [String]
    public var equipmentAlternatives: [[String]]
    public var instructions: String
    public var addedBy: String // user | assistant
    public var createdAt: Date
}

public struct WorkoutSession: AppRecord, Equatable {
    public static let databaseTableName = "session"
    public var id: String
    public var startedAt: Date
    public var endedAt: Date?
    public var localDate: String // YYYY-MM-DD where the session started
    public var name: String?
    public var gymId: String?
    public var planId: String?
    public var sessionRpe: Double?
    public var notes: String?
    /// Seconds the workout was paused (guided mode); not part of its duration.
    public var pausedS: Int?
    public var source: String // app | import | healthkit
    /// import: the other app's id (import_history); healthkit: "healthkit:<UUID>".
    public var externalId: String?
    /// The Apple Health workout paired with this one: read from Health (healthkit), matched to
    /// an import to give it its times, or the copy OpenWeights saved to Health (app).
    public var healthId: String?
    /// The app or device that recorded the Health workout ("Apple Watch", "Fitbod").
    public var healthSource: String?
    /// Active calories measured by a wearable (Health workout with heart rate) for this
    /// workout, or one that ran at the same time; beats the app's estimate.
    public var measuredKcal: Double?
    /// Who measured them ("Apple Watch").
    public var measuredKcalSource: String?

    public init(id: String = ULID.make(), startedAt: Date, endedAt: Date? = nil, localDate: String,
                name: String? = nil, gymId: String? = nil, planId: String? = nil, sessionRpe: Double? = nil,
                notes: String? = nil, pausedS: Int? = nil, source: String = "app", externalId: String? = nil,
                healthId: String? = nil, healthSource: String? = nil, measuredKcal: Double? = nil, measuredKcalSource: String? = nil) {
        self.id = id; self.startedAt = startedAt; self.endedAt = endedAt; self.localDate = localDate
        self.name = name; self.gymId = gymId; self.planId = planId; self.sessionRpe = sessionRpe
        self.notes = notes; self.pausedS = pausedS; self.source = source; self.externalId = externalId
        self.healthId = healthId; self.healthSource = healthSource
        self.measuredKcal = measuredKcal; self.measuredKcalSource = measuredKcalSource
    }

    /// How long it took, without paused time.
    public var activeSeconds: Double? {
        endedAt.map { max(0, $0.timeIntervalSince(startedAt) - Double(pausedS ?? 0)) }
    }
}

public struct SessionExercise: AppRecord, Equatable {
    public static let databaseTableName = "session_exercise"
    public var id: String
    public var sessionId: String
    public var position: Int
    public var exerciseId: String
    public var substitutedFor: String?
    public var notes: String?

    public init(id: String = ULID.make(), sessionId: String, position: Int, exerciseId: String,
                substitutedFor: String? = nil, notes: String? = nil) {
        self.id = id; self.sessionId = sessionId; self.position = position; self.exerciseId = exerciseId
        self.substitutedFor = substitutedFor; self.notes = notes
    }
}

public struct SetLog: AppRecord, Equatable {
    public static let databaseTableName = "set_log"
    public var id: String
    public var sessionExerciseId: String
    public var position: Int
    public var isWarmup: Bool
    /// External load in kg. For bodyweight exercises: added load (+) or assistance (−).
    public var loadKg: Double?
    public var reps: Int?
    public var timeS: Int?
    public var distanceM: Double?
    public var rpe: Double?
    public var completedAt: Date

    public init(id: String = ULID.make(), sessionExerciseId: String, position: Int, isWarmup: Bool = false,
                loadKg: Double? = nil, reps: Int? = nil, timeS: Int? = nil, distanceM: Double? = nil,
                rpe: Double? = nil, completedAt: Date = .now) {
        self.id = id; self.sessionExerciseId = sessionExerciseId; self.position = position
        self.isWarmup = isWarmup; self.loadKg = loadKg; self.reps = reps; self.timeS = timeS
        self.distanceM = distanceM; self.rpe = rpe; self.completedAt = completedAt
    }
}

public struct CardioLog: AppRecord, Equatable {
    public static let databaseTableName = "cardio_log"
    public var id: String
    public var sessionId: String
    public var position: Int
    public var modality: String
    public var indoor: Bool?
    public var durationS: Int
    public var distanceM: Double?
    public var avgHr: Double?
    public var maxHr: Double?
    public var zoneMinutes: [Double]? // Z1–Z5
    public var elevationGainM: Double?
    public var avgPowerW: Double?
    /// Treadmill incline, %.
    public var inclinePct: Double?
    public var rpe: Double?
    public var intervals: String?
    /// The machine's level (elliptical, indoor bike, stair climber) or damper (rower, ski erg).
    public var resistance: Double?
    /// Climbing: each grade with its tries and sends.
    public var climbs: [Climb]?

    public init(id: String = ULID.make(), sessionId: String, position: Int = 0, modality: String,
                indoor: Bool? = nil, durationS: Int, distanceM: Double? = nil, avgHr: Double? = nil,
                maxHr: Double? = nil, zoneMinutes: [Double]? = nil, elevationGainM: Double? = nil,
                avgPowerW: Double? = nil, inclinePct: Double? = nil, rpe: Double? = nil, intervals: String? = nil,
                resistance: Double? = nil, climbs: [Climb]? = nil) {
        self.id = id; self.sessionId = sessionId; self.position = position; self.modality = modality
        self.indoor = indoor; self.durationS = durationS; self.distanceM = distanceM; self.avgHr = avgHr
        self.maxHr = maxHr; self.zoneMinutes = zoneMinutes; self.elevationGainM = elevationGainM
        self.avgPowerW = avgPowerW; self.inclinePct = inclinePct; self.rpe = rpe; self.intervals = intervals
        self.resistance = resistance; self.climbs = climbs?.isEmpty == true ? nil : climbs
    }
}

/// A plan or program from the assistant (outbox or import link).
public struct PlanRecord: AppRecord, Equatable {
    public static let databaseTableName = "plan"
    public var id: String // plan_id / program_id
    public var kind: String // plan | program
    public var source: String // outbox | import
    public var receivedAt: Date
    /// inbox | scheduled | active (programs) | completed | partial | skipped | expired | cancelled | replaced
    public var status: String
    public var payload: JSONValue
    public var completedSessionId: String?
    public var completionPct: Double?
    public var substitutions: Int?
    public var feedback: String?

    public init(id: String, kind: String, source: String, receivedAt: Date, status: String, payload: JSONValue,
                completedSessionId: String? = nil, completionPct: Double? = nil, substitutions: Int? = nil, feedback: String? = nil) {
        self.id = id; self.kind = kind; self.source = source; self.receivedAt = receivedAt; self.status = status
        self.payload = payload; self.completedSessionId = completedSessionId; self.completionPct = completionPct
        self.substitutions = substitutions; self.feedback = feedback
    }
}

public struct Note: AppRecord, Equatable {
    public static let databaseTableName = "note"
    public var id: String
    public var date: String
    public var text: String
    public var tags: [String]

    public init(id: String = ULID.make(), date: String, text: String, tags: [String] = []) {
        self.id = id; self.date = date; self.text = text; self.tags = tags
    }
}

/// Values cached from HealthKit (or entered by hand), in canonical units.
public struct BodyMetric: AppRecord, Equatable {
    public static let databaseTableName = "body_metric"
    public var id: String
    public var type: String // weight_kg | body_fat_pct | resting_hr | hrv_ms | sleep_hours | vo2max
    public var date: String
    public var value: Double
    public var source: String
}

/// Outbox items already applied, so a re-delivered item is ignored.
public struct AppliedItem: AppRecord, Equatable {
    public static let databaseTableName = "applied_item"
    public var id: String
    public var kind: String
    public var appliedAt: Date
}
