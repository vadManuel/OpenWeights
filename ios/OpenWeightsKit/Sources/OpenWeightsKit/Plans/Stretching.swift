import Foundation
import GRDB

/// Stretching (canvas page "Stretching"): a stretch session is its own session of stretches
/// (catalog pattern `mobility`: stretches and foam rolling) and no cardio. The assistant plans
/// them like workouts; the five ready routines start from Today's +. A stretch-only day gets its
/// own small mark and never counts as a workout day: weekly target, streaks and the strength
/// score count workouts only. It saves to Apple Health as Flexibility.
public enum Stretching {
    /// Stretching, Compendium of Physical Activities 02101.
    public static let met = 2.3
    /// Between the sides of a one-side stretch: time to turn over on the floor, less standing.
    public static func switchSeconds(_ exerciseId: String) -> Double {
        exerciseId.contains("standing") || exerciseId.contains("wall") ? 5 : 8
    }
    /// Lead before each stretch (the round get-ready, not a workout's 10 s).
    public static let getReadySeconds: Double = 5

    public static func isStretch(_ exerciseId: String, catalog: Catalog = .shared) -> Bool {
        catalog.exercise(exerciseId)?.pattern == "mobility"
    }

    /// Only stretches, and no cardio.
    public static func isStretchSession<C: Collection>(exerciseIds: C, hasCardio: Bool, catalog: Catalog = .shared) -> Bool
        where C.Element == String {
        !hasCardio && !exerciseIds.isEmpty && exerciseIds.allSatisfy { isStretch($0, catalog: catalog) }
    }

    /// Which of these logged sessions (every one when `ids` is nil) are stretch sessions.
    public static func sessionIds(_ db: Database, among ids: [String]? = nil, catalog: Catalog = .shared) throws -> Set<String> {
        if let ids, ids.isEmpty { return [] }
        let filter = ids.map { "WHERE session_id IN (\(databaseQuestionMarks(count: $0.count)))" } ?? ""
        let args = ids.map { StatementArguments($0) } ?? StatementArguments()
        var exercises: [String: [String]] = [:]
        for r in try Row.fetchAll(db, sql: "SELECT session_id AS s, exercise_id AS e FROM session_exercise \(filter)", arguments: args) {
            exercises[r["s"], default: []].append(r["e"])
        }
        let withCardio = Set(try String.fetchAll(db, sql: "SELECT DISTINCT session_id FROM cardio_log \(filter)", arguments: args))
        return Set(exercises.filter { isStretchSession(exerciseIds: $0.value, hasCardio: withCardio.contains($0.key), catalog: catalog) }.keys)
    }

    /// "Stretch: hips and hamstrings" in mixed lists; "Hips and hamstrings" on stretching-only screens.
    public static func shortName(_ name: String) -> String {
        guard let r = name.range(of: "Stretch: ", options: [.anchored, .caseInsensitive]) else { return name }
        let rest = name[r.upperBound...]
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// "Stretch: hips and hamstrings" from "Hips and hamstrings".
    public static func listName(_ short: String) -> String {
        short.lowercased().hasPrefix("stretch") ? short : "Stretch: " + short.prefix(1).lowercased() + short.dropFirst()
    }

    /// Roughly how long a stretch session takes: holds (both sides of one-side ones, with the
    /// switch), plus each stretch's get-ready.
    public static func seconds(_ session: SessionPlan, catalog: Catalog = .shared) -> Double {
        var total = 0.0
        for b in session.blocks { for p in b.exercises ?? [] { for g in p.sets {
            let t = Double(g.time_s ?? 30)
            let sides = p.per_side ?? catalog.exercise(p.exercise_id)?.unilateral ?? false
            total += Double(g.count) * ((sides ? 2 * t + switchSeconds(p.exercise_id) : t) + getReadySeconds)
        } } }
        return total
    }

    public static func stretchCount(_ session: SessionPlan) -> Int {
        session.blocks.reduce(0) { $0 + ($1.exercises?.count ?? 0) }
    }

    /// The ready routines on Today's + › Stretch (owner approved, Dec 18). Holds are fixed.
    public static let routines: [SessionPlan] = [
        routine("full-body", "Full body", [("worlds_greatest_stretch", 30), ("standing_hip_flexors", 30), ("standing_hamstring_and_calf_stretch", 45),
                                           ("quad_stretch", 30), ("chest_and_front_of_shoulder_stretch", 30), ("shoulder_stretch", 30),
                                           ("cat_stretch", 45), ("childs_pose", 60)]),
        routine("hips", "Hips and hamstrings", [("worlds_greatest_stretch", 30), ("kneeling_hip_flexor", 40), ("lying_glute", 40), ("90_90_hamstring", 40),
                                                ("seated_floor_hamstring_stretch", 45), ("lying_bent_leg_groin", 45), ("childs_pose", 60)]),
        routine("shoulders", "Shoulders and upper back", [("arm_circles", 30), ("chest_and_front_of_shoulder_stretch", 30), ("shoulder_stretch", 30),
                                                          ("overhead_triceps", 30), ("upper_back_stretch", 40), ("middle_back_stretch", 40),
                                                          ("one_arm_against_wall", 30)]),
        routine("run", "After a run", [("standing_gastrocnemius_calf_stretch", 30), ("standing_soleus_and_achilles_stretch", 30), ("quad_stretch", 30),
                                       ("standing_hip_flexors", 30), ("standing_hamstring_and_calf_stretch", 40), ("lying_glute", 40)]),
        routine("lower-back", "Lower back", [("cat_stretch", 45), ("childs_pose", 60), ("knee_across_the_body", 40), ("hug_knees_to_chest", 45),
                                             ("lying_crossover", 40)]),
    ]

    static func routine(_ ref: String, _ name: String, _ moves: [(String, Int)], catalog: Catalog = .shared) -> SessionPlan {
        let exercises = moves.map { id, seconds in
            Prescription(exercise_id: id, name: catalog.exercise(id)?.name ?? id,
                         sets: [SetGroup(count: 1, time_s: seconds, intensity: Intensity(bodyweight: true))], rest_s: 0)
        }
        var s = SessionPlan(ref: "stretch-\(ref)", name: listName(name), estimated_minutes: 0,
                            blocks: [Block(type: "straight", exercises: exercises)])
        s.estimated_minutes = max(1, Int((seconds(s, catalog: catalog) / 60).rounded()))
        return s
    }
}

extension SessionPlan {
    /// Only stretches and no cardio: a stretch session (from the assistant or a ready routine).
    public var isStretch: Bool {
        let ids = blocks.flatMap { b in b.exercises?.map(\.exercise_id) ?? [] }
        return blocks.allSatisfy { $0.modality == nil } && Stretching.isStretchSession(exerciseIds: ids, hasCardio: false)
    }
}
