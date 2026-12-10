#if DEBUG
import OpenWeightsKit
import Foundation
import GRDB

/// Debug-only launch arguments for simulator checks:
///   -OpenWeightsDemo YES            onboard with a demo profile and nine weeks of history
///   -OpenWeightsStartFirstPlan YES  open the first planned session at its gym
extension AppModel {
    func applyDebugLaunchArguments() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "OpenWeightsDemo"), !onboarded { seedDemo() }
        if defaults.bool(forKey: "OpenWeightsStartFirstPlan"), activeWorkout == nil,
           let plan = inbox.first, let session = plan.workoutPlan?.sessions.first {
            start(plan: plan, session: session, gym: gymFor(session: session))
        }
        if let url = connectorURL { print("OPENWEIGHTS_CONNECTOR_URL \(url.absoluteString)") }
    }

    private func seedDemo() {
        let lb = Units.kgPerLb
        do {
            try db.setSetting(.units, Units.imperial)
            var profile = Profile(experience: "intermediate")
            profile.birth_year = 1992
            try db.setSetting(.profile, profile)
            try db.setSetting(.goals, Goals(primary: "strength"))
            try db.setSetting(.schedule, SchedulePrefs(target_sessions_per_week: 4, session_minutes: 60))
            let home = Gym(name: "Home garage", items: ["barbell", "squat_rack", "incline_bench", "adjustable_dumbbells", "pull_up_bar", "resistance_bands"],
                           weights: AvailableWeights(dumbbells: .range(min: 5, max: 52.5, step: 2.5), barbell: 45, plates: [45, 45, 25, 10, 5, 2.5]))
            let cal = LocalCalendar(timeZone: .current)
            try db.writer.write { db in
                try home.insert(db)
                try ConstraintRecord(kind: "injury", description: "Left shoulder impingement; no overhead pressing",
                                     muscles: ["front_delts"], severity: "mild").insert(db)
                for week in 0..<9 {
                    let day = cal.adding(days: -2 - 7 * week, to: cal.day(.now))
                    let start = cal.date(day)!.addingTimeInterval(18 * 3600)
                    let s = WorkoutSession(startedAt: start, endedAt: start.addingTimeInterval(3600), localDate: day,
                                           name: "Upper A", gymId: home.id, sessionRpe: 8)
                    try s.insert(db)
                    for (i, (id, load, reps)) in [("incline_dumbbell_press", 45.0 + Double(week < 4 ? 5 : 0), 8),
                                                  ("barbell_bench_press", 185.0 - Double(week) * 5, 5),
                                                  ("chest_supported_row", 40.0, 10)].enumerated() {
                        let e = SessionExercise(sessionId: s.id, position: i, exerciseId: id)
                        try e.insert(db)
                        for j in 0..<3 {
                            try SetLog(sessionExerciseId: e.id, position: j, loadKg: load * lb, reps: reps, rpe: 8, completedAt: start).insert(db)
                        }
                    }
                }
            }
            try db.setSetting(.gymSettings, GymSettings(default_gym_id: home.id))
            reload()
        } catch {
            message = "Demo seed failed: \(error)"
        }
    }
}
#endif
