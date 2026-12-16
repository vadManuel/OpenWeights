import Foundation
import Testing
@testable import OpenWeightsKit

private let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)

private func s(_ day: String, _ sets: [(String, Double?, Int?)] = [], hour: Int = 12, time: Int? = nil,
               cardio: [TrainingLog.Cardio] = [], id: String? = nil) -> TrainingLog.Session {
    .init(id: id ?? "\(day)-\(hour)", day: day, startedAt: cal.date(day)!.addingTimeInterval(Double(hour) * 3600), gymId: nil, planId: nil,
          sets: sets.map { .init(exerciseId: $0.0, loadKg: $0.1, reps: $0.2, timeS: time, rpe: nil, counts: true) }, cardio: cardio)
}

private func day(_ i: Int) -> String { cal.adding(days: i, to: "2026-01-05") }

/// Personal bests: what counts, and what doesn't (so the first weeks aren't all bests).
struct BestsTests {
    @Test func aLiftNeedsTwoEarlierWorkoutsThenTheHeaviestSetIsABest() {
        let log = TrainingLog(sessions: [s(day(0), [("barbell_back_squat", 100, 5)]), s(day(3), [("barbell_back_squat", 102.5, 5)]),
                                         s(day(7), [("barbell_back_squat", 105, 5)])])
        let b = BestsBook.compute(log)
        #expect(b[log.sessions[1].id] == nil)        // only one earlier workout
        let best = b[log.sessions[2].id]?.first
        #expect(best?.kind == .heaviest && best?.value == 105 && best?.previous == 102.5 && best?.reps == 5)
    }

    @Test func oneLinePerLiftEstimatedMaxThenReps() {
        let base = [s(day(0), [("barbell_bench_press", 80, 5)]), s(day(3), [("barbell_bench_press", 80, 5)])]
        // Same weight, more reps: a better estimated 1RM, not a heavier set.
        let more = TrainingLog(sessions: base + [s(day(7), [("barbell_bench_press", 80, 8)])])
        #expect(BestsBook.compute(more)[more.sessions[2].id]?.map(\.kind) == [.e1rm])
        // Lighter, but more reps than ever at that weight or heavier, and a lower estimated 1RM.
        let reps = TrainingLog(sessions: [s(day(0), [("barbell_bench_press", 60, 10)]), s(day(3), [("barbell_bench_press", 100, 3)]),
                                          s(day(7), [("barbell_bench_press", 60, 12)])])
        let r = BestsBook.compute(reps)[reps.sessions[2].id]
        #expect(r?.map(\.kind) == [.reps] && r?.first?.value == 12 && r?.first?.previous == 10)
    }

    @Test func cardioNeedsThreeEarlierAndGlitchesDontCount() {
        let run = { (km: Double, min: Double) in [TrainingLog.Cardio(modality: "run", durationS: Int(min * 60), distanceM: km * 1000)] }
        var sessions = (0..<3).map { s(day($0 * 2), cardio: run(5, 30)) }
        sessions.append(s(day(8), cardio: run(6, 34)))                    // longest, and a faster 5K pace
        sessions.append(s(day(10), cardio: run(12, 30)))                  // 2:30/km: a ride saved as a run
        let b = BestsBook.compute(TrainingLog(sessions: sessions))
        #expect(b[sessions[3].id]?.map(\.kind) == [.distance, .pace5k])
        #expect(b[sessions[4].id] == nil)
    }

    @Test func elliptical_usesTimeAndWeightMovedIsAWorkoutBest() {
        let ell = { (min: Double) in [TrainingLog.Cardio(modality: "elliptical", durationS: Int(min * 60), distanceM: nil)] }
        let sessions = (0..<3).map { s(day($0), [("dumbbell_curl", 10, 10)], cardio: ell(20)) }
            + [s(day(5), [("dumbbell_curl", 10, 10), ("dumbbell_curl", 10, 10)], cardio: ell(30))]
        let b = BestsBook.compute(TrainingLog(sessions: sessions))[sessions[3].id]
        #expect(b?.map(\.kind) == [.volume, .duration])
        #expect(b?.first?.value == 200 && b?.first?.previous == 100)
    }

    @Test func firstTimesOnlyAfterTheFirstFewWorkouts() {
        let sessions = (0..<5).map { s(day($0), [("lat_pulldown", 50, 10)]) } + [s(day(6), [("lat_pulldown", 50, 10), ("face_pull", 20, 12)])]
        let b = BestsBook.compute(TrainingLog(sessions: sessions))
        #expect(b[sessions[0].id] == nil)
        // The face pull is new; it also makes this the most weight moved yet.
        #expect(b[sessions[5].id]?.map(\.kind) == [.volume, .firstTime])
        #expect(b[sessions[5].id]?.last?.headline == false)
    }
}

/// Each award tier knows the workout that earned it.
struct AwardWorkoutTests {
    @Test func distanceOnFootGoesToTheRunNotTheLiftThatDay() {
        let run = [TrainingLog.Cardio(modality: "run", durationS: 10_800, distanceM: 30_000)] // 3 h: 6:00 /km
        let sessions = [s(day(0), [("lat_pulldown", 50, 10)], hour: 7, id: "lift"), s(day(0), hour: 18, cardio: run, id: "run"),
                        s(day(0), [("lat_pulldown", 50, 10)], hour: 20, id: "late")]
        let log = TrainingLog(sessions: sessions)
        let awards = AwardBook.compute(log, score: nil, units: .metric, targetPerWeek: 2, today: day(1), calendar: cal)
        let foot = awards.first { $0.id == "foot" }!
        #expect(foot.earned.count >= 1 && foot.earnedIn.first == "run")
        let first = awards.first { $0.id == "first" }!
        #expect(first.earnedIn.first != nil && first.earnedIn.count == first.earned.count)
        let early = awards.first { $0.id == "early" }
        if let early, !early.earned.isEmpty { #expect(early.earnedIn.first == "lift") }
    }
}
