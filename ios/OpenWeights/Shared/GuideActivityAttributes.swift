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
        /// While paused, what was left on the clock.
        var pausedLeft: Double?
        /// "Exercise 2 of 6".
        var progress: String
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
