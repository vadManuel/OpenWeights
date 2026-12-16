import Foundation
import Testing
@testable import OpenWeightsKit

/// Skipping a move of a superset, asking about effort by exercise, and edits that carry down.
struct SupersetSkipTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func item(_ name: String, group: Int, sets: Int, kind: String? = nil, load: Double = 100) -> WorkoutDraft.Item {
        .init(exerciseId: name, name: name, measure: .loadReps, restS: 120, group: group, groupKind: kind,
              restBetweenS: kind == nil ? nil : 0, roundRestS: kind == nil ? nil : 90,
              sets: (0..<sets).map { _ in .init(targetReps: .exact(8), targetRpe: 8, suggestedLoad: load) }, calibrate: false)
    }

    func superset(rounds: Int = 2) -> WorkoutDraft {
        WorkoutDraft(planId: nil, name: "Test", gymId: nil, startedAt: t0, intent: nil,
                     items: [item("press", group: 0, sets: rounds, kind: "superset"), item("rdl", group: 0, sets: rounds, kind: "superset"),
                             item("curl", group: 1, sets: 1)])
    }

    @Test func skippingTheSecondMoveStillRestsTheRound() {
        var w = superset()
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(20)) // press, straight into the rdl
        #expect(w.guideStep == .set(item: 1, set: 0))
        #expect(w.skipStep(now: at(25)) == [.rest(seconds: 90, roundDone: true)])
        #expect(w.guide?.phase == .rest && w.guideStep == .set(item: 0, set: 1))
    }

    @Test func doingOneMoveWhenThePartnerIsSkippedAheadRestsEveryRound() {
        var w = superset(rounds: 3)
        _ = w.startGuide(now: at(0))
        for j in 0..<3 { w.items[1].sets[j].skipped = true } // rdl left out for the whole superset
        #expect(w.completeStep(now: at(20)) == [.rest(seconds: 90, roundDone: true)])
    }

    @Test func skipExerciseSkipsItsOpenSetsAndRests() {
        var w = superset(rounds: 3)
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(20))
        #expect(w.skipExercise(now: at(25)) == [.rest(seconds: 90, roundDone: true)])
        #expect(w.items[1].sets.allSatisfy { $0.skipped == true })
        // The rest of the superset is the press alone, still with its round rest.
        _ = w.skipClock(now: at(120))
        #expect(w.completeStep(now: at(140)) == [.rest(seconds: 90, roundDone: true)])
    }

    @Test func effortIsAskedOnlyAboutExercisesWithALoggedSetAndEachOnItsOwn() {
        var w = superset(rounds: 1)
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(20))
        _ = w.skipStep(now: at(25)) // rdl skipped: the superset is over
        #expect(w.guide?.rate == [w.items[0].id])
        w.rate(.oneOrTwo, item: w.items[0].id)
        #expect(w.rating(of: w.items[0].id) == .oneOrTwo)
        #expect(w.currentRating == .oneOrTwo)
    }

    @Test func restBeforeAnotherExerciseCountsDownThenWaitsForContinue() {
        var w = superset(rounds: 1)
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        #expect(w.completeStep(now: at(20)) == [.rest(seconds: 0, roundDone: false)]) // on to the curls
        #expect(w.guide?.restTarget == 90 && w.guide?.endsAt == nil)
        #expect(w.tick(now: at(100)) == [.tenLeft])
        #expect(w.tick(now: at(107.5)) == [.pip(3)])
        #expect(w.tick(now: at(110)) == [.rested])
        #expect(w.tick(now: at(111)) == []) // said once
        #expect(w.tick(now: at(400)) == [] && w.guide?.phase == .rest) // never moves on by itself
        #expect(w.skipClock(now: at(401)) == [.go(newExercise: true)]) // Continue
        #expect(w.guide?.restTarget == nil && w.guideStep == .set(item: 2, set: 0))
    }

    @Test func plusAndMinusMoveTheRestBeforeAnotherExercise() {
        var w = superset(rounds: 1)
        _ = w.startGuide(now: at(0))
        _ = w.completeStep(now: at(10))
        _ = w.completeStep(now: at(20)) // rest starts at 20, 90 s planned
        w.extendClock(by: 15, now: at(30))
        #expect(w.guide?.restTarget == 105)
        w.extendClock(by: -15, now: at(30))
        w.extendClock(by: -15, now: at(30))
        #expect(w.guide?.restTarget == 75)
        w.extendClock(by: -300, now: at(30))
        #expect(w.guide?.restTarget == 11) // never before now
        w.extendClock(by: 15, now: at(200)) // rested long ago: 15 s from now
        #expect(w.guide?.restTarget == 195)
        #expect(w.guide?.endsAt == nil && w.guide?.phase == .rest) // still waits for Continue
    }

    @Test func anEditCarriesDownToOpenSetsButNotUpOrToLoggedOnes() {
        var it = item("press", group: 0, sets: 5)
        it.sets = it.sets.map { s in var s = s; s.load = 100; s.reps = 8; return s }
        it.sets[3].load = 80 // a back-off set planned lighter
        it.sets[4].done = true
        var edited = it.sets[1]
        edited.load = 105; edited.reps = 6
        it.update(set: 1, to: edited)
        // The back-off moves by the same 5; reps only follow where they matched.
        #expect(it.sets.map(\.load) == [100, 105, 105, 85, 100])
        #expect(it.sets.map(\.reps) == [8, 6, 6, 6, 8])
    }

    @Test func tickingASetDoesNotCarryItsFilledInValuesDown() {
        var it = item("press", group: 0, sets: 2, load: 100)
        it.sets[1].load = nil
        var ticked = it.sets[0]
        ticked.load = nil
        it.sets[0] = ticked
        ticked.fillFromTarget(); ticked.done = true
        it.update(set: 0, to: ticked)
        #expect(it.sets[1].load == nil)
    }
}
