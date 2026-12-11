import ActivityKit
import AppIntents
import Foundation

/// Guided mode on the lock screen and in the Dynamic Island. Shared by the app and the
/// widget extension.
struct GuideActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case set, rest, ready, hold, interval, cardio, paused, done }
        var phase: Phase
        /// "Back Squat", "Rest", "Plank".
        var title: String
        /// "Set 2 of 4 · 280 × 5", "Next: Back Squat · 280 × 5".
        var detail: String
        /// The big line for a set with no clock: "280 × 5".
        var hero: String?
        /// The clock: from…to, so the system counts it down with the app asleep.
        var clockStart: Date?
        var clockEnd: Date?
        /// While paused, what the clock shows: time left, or time done on a cardio block.
        var pausedLeft: Double?
        /// "Exercise 2 of 6".
        var progress: String
        /// A cardio block with no countdown: the clock counts up from here (#2).
        var elapsedFrom: Date?
        /// A cardio block with a single timed segment: no Next interval (#7).
        var singleInterval: Bool?
        /// The set button's words when a set is done one side at a time ("Left leg done").
        var doneLabel: String?
        /// What to show once the clock runs out, in case the app is asleep then: the
        /// activity goes stale at `clockEnd` and the widget switches to this (#3).
        var then: Face?

        /// The parts of the card that change when a clock runs out.
        struct Face: Codable, Hashable {
            var phase: Phase
            var title: String
            var detail: String
            var hero: String?
            var clockStart: Date?
            var clockEnd: Date?
            var elapsedFrom: Date?
            var progress: String
            var singleInterval: Bool?
        }

        var face: Face {
            Face(phase: phase, title: title, detail: detail, hero: hero, clockStart: clockStart, clockEnd: clockEnd,
                 elapsedFrom: elapsedFrom, progress: progress, singleInterval: singleInterval)
        }

        /// The state to draw: once stale, what comes after the clock.
        func showing(stale: Bool) -> ContentState {
            guard stale, let f = then else { return self }
            return ContentState(phase: f.phase, title: f.title, detail: f.detail, hero: f.hero, clockStart: f.clockStart,
                                clockEnd: f.clockEnd, pausedLeft: nil, progress: f.progress, elapsedFrom: f.elapsedFrom,
                                singleInterval: f.singleInterval, then: nil)
        }
    }

    var workoutName: String
    var startedAt: Date
}

/// What a lock-screen button does. The app registers the handler at launch; the intent
/// runs in the app's process, so it can change the workout without opening it.
enum GuideAction: String, Codable, Sendable {
    case setDone, skipRest, plus15, pause, resume, stopHold, startNow
}

@MainActor
enum GuideActionHandler {
    static var handle: ((GuideAction) -> Void)?
}

struct GuideActionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Guided workout action"
    static let isDiscoverable = false

    @Parameter(title: "Action") var action: String

    init() {}
    init(_ action: GuideAction) { self.action = action.rawValue }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let a = GuideAction(rawValue: action) { GuideActionHandler.handle?(a) }
        return .result()
    }
}
