import Foundation

/// The training snapshot uploaded to the server (docs/snapshot-schema.md). Property
/// names are the wire names. Optional properties are omitted when nil.
public struct Snapshot: Codable, Sendable, Equatable {
    public var schema_version = "1.0"
    public var snapshot_id: String
    public var as_of: String
    public var timezone: String
    public var app_version: String
    public var units: Units
    public var sharing: [String: Bool]
    public var profile: ProfileOut
    public var goals: GoalsOut
    public var constraints: [ConstraintOut]
    public var gyms: GymsOut
    public var schedule: ScheduleOut
    public var body: BodyOut?
    public var recovery: [MuscleRecovery]
    public var training_load: TrainingLoad
    public var recent_sessions: [SessionSummary]?
    public var exercise_stats: [ExerciseStat]?
    public var volume_history: [WeeklyVolume]?
    public var conditioning: Conditioning?
    public var long_term: LongTerm?
    public var program: ProgramOut?
    public var plan_outcomes: [PlanOutcome]
    public var notes: [NoteOut]?
    public var custom_exercises: [CustomExerciseOut]
    /// The last lines of encouragement the phone received, newest first: the assistant writes new ones (#20).
    public var recent_encouragement: [String]? = nil
    /// The same lines by the plan or program they came with, so a resave (`supersedes`, or a
    /// new version of the program) may keep its own lines.
    public var recent_encouragement_plans: [EncouragementLines]? = nil

    public struct EncouragementLines: Codable, Sendable, Equatable {
        public var plan_id: String
        public var lines: [String]
    }

    public struct ProfileOut: Codable, Sendable, Equatable {
        public var age_years: Int?
        public var sex: String?
        public var height_cm: Double?
        public var experience: String
        public var training_age_years: Double?
        public var cardio_experience: String?
        public var heart_rate: HeartRateOut?
    }

    public struct HeartRateOut: Codable, Sendable, Equatable {
        public var max_bpm: Double
        public var max_source: String
        public var resting_bpm: Double?
        public var zone_model: String
        public var zones: [Double]
    }

    public struct GoalsOut: Codable, Sendable, Equatable {
        public struct Lift: Codable, Sendable, Equatable {
            public var exercise_id: String; public var name: String; public var target_e1rm: Double; public var by: String?
        }
        public struct Event: Codable, Sendable, Equatable {
            public var modality: String; public var description: String
            public var distance: Double?; public var target_time_s: Int?; public var date: String?
        }
        public var primary: String
        public var secondary: [String]?
        public var focus_muscles: [String]?
        public var target_lifts: [Lift]?
        public var target_events: [Event]?
        public var notes: String?
    }

    public struct ConstraintOut: Codable, Sendable, Equatable {
        /// For the assistant to update or remove it (save_constraint).
        public var id: String?
        public var kind: String
        public var description: String
        public var muscles: [String]?
        public var exercise_ids: [String]?
        public var severity: String?
        public var since: String?
        public var until: String?
    }

    public struct GymOut: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var items: [String]
        public var weights: AvailableWeights?
        public var notes: String?
        public var temporary_from: String?
        public var temporary_until: String?
        public var updated_by: String
        public var updated_at: String
    }

    public struct GymsOut: Codable, Sendable, Equatable {
        public var default_gym_id: String
        public var by_day: [String: String]?
        public var gyms: [GymOut]
    }

    public struct ScheduleOut: Codable, Sendable, Equatable {
        public var target_sessions_per_week: Int
        public var preferred_days: [String]?
        public var session_minutes: Int
        public var last_session_date: String?
        public var sessions_last_7d: Int
        public var sessions_last_28d: Int
        /// Stretch sessions (only stretches, no cardio): not workout days, so not in the counts above.
        /// Always sent, 0 until the first one (optional only so older snapshots still decode).
        public var stretch_sessions_last_28d: Int? = 0
    }

    public struct BodyOut: Codable, Sendable, Equatable {
        public struct Weight: Codable, Sendable, Equatable { public var latest: Double; public var date: String; public var change_30d: Double? }
        public struct Latest: Codable, Sendable, Equatable {
            public var latest: Double; public var date: String
            /// For body fat: "caliper", "tape", or where it was logged.
            public var source: String? = nil
        }
        public struct Averages: Codable, Sendable, Equatable { public var avg_7d: Double; public var baseline_30d: Double }
        public struct Sleep: Codable, Sendable, Equatable { public var last_night: Double?; public var avg_7d: Double }
        /// This week's combined body fat (BodyFat.swift), with the readings behind it.
        public struct BodyFatOut: Codable, Sendable, Equatable {
            public struct Reading: Codable, Sendable, Equatable {
                public var method: String; public var date: String; public var measured: Double; public var corrected: Double?
            }
            public struct Scan: Codable, Sendable, Equatable {
                public var kind: String; public var value: Double; public var date: String; public var days_ago: Int
                /// Scan minus each method's reading near it: what it corrects.
                public var offsets: [String: Double]
            }
            public var estimate: Double
            public var plus_minus: Double
            /// The Monday of its week.
            public var week: String
            public var readings: [Reading]
            /// The latest scan.
            public var scan: Scan?
            /// Points between tape and calipers that week, when over 10 (a site is probably off).
            public var apart: Double?
        }
        public var weight: Weight?
        public var body_fat: BodyFatOut?
        public var body_fat_pct: Latest?
        public var neck_cm: Latest?
        public var waist_cm: Latest?
        public var hips_cm: Latest?
        public var resting_hr: Averages?
        public var hrv_ms: Averages?
        public var sleep_hours: Sleep?
    }

    public struct MuscleRecovery: Codable, Sendable, Equatable {
        public var muscle: String
        public var recovery_pct: Int
        public var last_trained: String?
        public var hard_sets_7d: Double
    }

    public struct TrainingLoad: Codable, Sendable, Equatable {
        public var acute_7d: Double
        public var chronic_28d: Double
        public var ratio: Double
        public var strength_share_pct: Int
        public var estimated_pct: Int
    }

    public struct SessionSummary: Codable, Sendable, Equatable {
        public struct Exercise: Codable, Sendable, Equatable {
            public var exercise_id: String
            public var name: String
            public var measure: Measure
            public var sets: [String]
            public var substituted_for: String?
        }
        public var id: String
        public var date: String
        public var name: String?
        public var duration_min: Int
        public var kind: String
        public var source: String
        public var plan_id: String?
        public var session_rpe: Double?
        public var notes: String?
        /// Active calories: measured by a wearable (Apple Watch) when Health had them, else
        /// estimated (needs sex, age, height and weight).
        public var active_kcal: Int?
        /// True when `active_kcal` was measured, not estimated.
        public var active_kcal_measured: Bool?
        public var cardio: [CardioBlockOut]?
        public var exercises: [Exercise]
    }

    public struct CardioBlockOut: Codable, Sendable, Equatable {
        public var modality: String
        public var indoor: Bool?
        public var duration_s: Int
        public var distance: Double?
        public var pace: String?
        public var avg_hr: Double?
        public var max_hr: Double?
        public var zone_minutes: [Double]?
        public var elevation_gain_m: Double?
        public var avg_power_w: Double?
        public var incline_pct: Double?
        public var rpe: Double?
        public var intervals: String?
        public var resistance: Double? = nil
        public var climbs: [Climb]? = nil
    }

    public struct ExerciseStat: Codable, Sendable, Equatable {
        public var exercise_id: String
        public var name: String
        public var primary_muscles: [String]
        public var measure: Measure
        public var last_performed: String
        public var exposures_90d: Int
        public var e1rm: Double?
        public var e1rm_change_8w_pct: Double?
        public var last_top_set: String
        public var best_set_180d: String
        public var stalled: Bool
    }

    public struct WeeklyVolume: Codable, Sendable, Equatable {
        public var week_start: String
        public var sessions: Int
        public var hard_sets: Double
        public var sets_by_muscle: [String: Double]
    }

    public struct Conditioning: Codable, Sendable, Equatable {
        public struct Week: Codable, Sendable, Equatable {
            public var week_start: String
            public var minutes_by_modality: [String: Double]
            public var distance_by_modality: [String: Double]?
            public var zone_minutes: [Double]
        }
        public struct Longest: Codable, Sendable, Equatable { public var duration_s: Int; public var distance: Double?; public var date: String }
        public struct Best: Codable, Sendable, Equatable { public var label: String; public var time_s: Int?; public var pace: String?; public var date: String }
        public struct ByModality: Codable, Sendable, Equatable {
            public var modality: String
            public var sessions_28d: Int
            public var minutes_28d: Double
            public var longest_28d: Longest?
            public var typical_easy_pace: String?
            public var bests_180d: [Best]?
        }
        public struct VO2: Codable, Sendable, Equatable { public var latest: Double; public var date: String; public var change_90d: Double? }
        public var weekly: [Week]
        public var by_modality: [ByModality]
        public var vo2max: VO2?
    }

    public struct LongTerm: Codable, Sendable, Equatable {
        public struct Month: Codable, Sendable, Equatable { public var month: String; public var sessions: Int; public var top_e1rm: [String: Double] }
        public struct PR: Codable, Sendable, Equatable { public var exercise_id: String; public var name: String; public var e1rm: Double; public var set: String; public var date: String }
        public var first_session_date: String?
        public var total_sessions: Int
        public var monthly: [Month]
        public var all_time_prs: [PR]
        /// The app's score (Progress tab).
        public var score: ScoreOut? = nil
        public var awards: AwardsOut? = nil

        public struct ScoreOut: Codable, Sendable, Equatable {
            public var about: String
            public var now: Int
            public var best: Int
            public var best_date: String
            public var rank: String
            public var change_28d: Int
            public var last_workout_change: Int?
        }

        public struct AwardsOut: Codable, Sendable, Equatable {
            public struct Earned: Codable, Sendable, Equatable { public var award: String; public var tier: String; public var metal: String; public var date: String }
            public struct Next: Codable, Sendable, Equatable { public var award: String; public var next: String; public var progress: String }
            public var earned: Int
            public var total: Int
            /// Earned in the last 60 days, newest first, cap 10.
            public var recent: [Earned]
            /// The closest next tiers, cap 3.
            public var closest: [Next]
        }
    }

    public struct ProgramOut: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var created_by: String
        public var started: String
        public var week: Int
        public var total_weeks: Int?
        public var phase: String?
        public var split: String
        public var intent: String?
        /// Cardio blocks with progression auto, and how far each has grown from the plan.
        public var cardio_growth: [CardioGrowth]? = nil
    }

    public struct CardioGrowth: Codable, Sendable, Equatable {
        /// The template ("R1") and its name ("Run: endurance").
        public var template: String
        public var session: String
        public var modality: String
        /// 1.21 = 21% more than planned (before any week's cardio_scale).
        public var factor: Double
        /// The block's main length now, and the plan's ceiling.
        public var minutes_now: Int?
        public var max_minutes: Double?
        public var distance_now: Double?
        public var max_distance: Double?
    }

    public struct PlanOutcome: Codable, Sendable, Equatable {
        public var plan_id: String
        public var created_at: String
        public var name: String
        public var status: String
        public var session_id: String?
        public var completion_pct: Double?
        public var substitutions: Int?
        public var feedback: String?
    }

    public struct NoteOut: Codable, Sendable, Equatable {
        public var id: String?
        public var date: String
        public var text: String
        public var tags: [String]?
    }

    public struct CustomExerciseOut: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var pattern: String
        public var measure: Measure
        public var primary_muscles: [String]
        public var secondary_muscles: [String]?
        public var equipment: [String]
        public var equipment_alternatives: [[String]]?
        public var added_by: String
    }
}
