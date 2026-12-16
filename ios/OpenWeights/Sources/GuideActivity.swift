import ActivityKit
import Foundation
import OpenWeightsKit

/// Keeps the lock screen / Dynamic Island in step with guided mode.
@MainActor
enum GuideActivity {
    static func update(_ w: WorkoutDraft, units: Units) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, w.guide != nil else { return }
        var s = state(w)
        // The clock may run out with the app asleep (sound off, nothing to keep it awake). Work
        // out now what comes after it; the system shows that once the activity goes stale.
        var staleDate: Date?
        if let end = w.guide?.endsAt, w.guide?.isPaused == false {
            var after = w
            _ = after.tick(now: end)
            s.then = state(after).face
            staleDate = end
        } else if let up = w.guide?.restUpAt, up > .now, w.guide?.isPaused == false {
            // Before another exercise: the planned rest counts down, then "Rested" counts on.
            var after = s
            after.title = "Rested"
            after.clockStart = nil; after.clockEnd = nil
            after.elapsedFrom = w.guide?.since
            s.then = after.face
            staleDate = up
        }
        let content = ActivityContent(state: s, staleDate: staleDate)
        if Activity<GuideActivityAttributes>.activities.isEmpty {
            let attributes = GuideActivityAttributes(workoutName: w.name, startedAt: w.startedAt)
            // A push token lets the server change the card when a clock runs out with the app
            // asleep (#3). Without the push entitlement, the card goes on without one.
            let activity = (try? Activity.request(attributes: attributes, content: content, pushType: .token))
                ?? (try? Activity.request(attributes: attributes, content: content, pushType: nil))
            if let activity { watchToken(activity) }
        } else {
            if tokenWatch == nil, let a = Activity<GuideActivityAttributes>.activities.first { watchToken(a) }
            Task { for a in Activity<GuideActivityAttributes>.activities { await a.update(content) } }
        }
    }

    static func end() {
        tokenWatch?.cancel(); tokenWatch = nil; pushToken = nil
        Task { for a in Activity<GuideActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    // MARK: Pushed by the server (#3)

    /// The activity's push token, hex; nil until the system hands one out.
    static var pushToken: String?
    static var tokenWatch: Task<Void, Never>?
    /// Called when a token arrives (the app may already be asleep and need one).
    static var onToken: (() -> Void)?

    static func watchToken(_ activity: Activity<GuideActivityAttributes>) {
        tokenWatch?.cancel()
        tokenWatch = Task { @MainActor in
            for await data in activity.pushTokenUpdates {
                pushToken = data.map { String(format: "%02x", $0) }.joined()
                onToken?()
            }
        }
    }

    /// The cards to show as each clock ahead runs out, in order: a get-ready gives way to
    /// the hold, the hold to its rest, the rest to the next set. Stops where nothing is timed
    /// (a set waits for Set done; before another exercise, Continue).
    static func cardsAhead(_ w: WorkoutDraft, limit: Int = 8) -> [(at: Date, state: GuideActivityAttributes.ContentState)] {
        var out: [(Date, GuideActivityAttributes.ContentState)] = []
        var sim = w
        while out.count < limit, let g = sim.guide, !g.isPaused {
            if let end = g.endsAt {
                _ = sim.tick(now: end)
                out.append((end, state(sim)))
            } else if let up = g.restUpAt, up > .now {
                var rested = state(sim)
                rested.title = "Rested"
                rested.clockStart = nil; rested.clockEnd = nil
                rested.elapsedFrom = g.since
                out.append((up, rested))
                break
            } else {
                break
            }
        }
        return out
    }

    /// Development-signed builds (installed from Xcode) get pushes from Apple's sandbox;
    /// TestFlight and the App Store have no embedded profile and use production.
    static let apnsSandbox: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        return String(decoding: data, as: UTF8.self)
            .range(of: "<key>aps-environment</key>\\s*<string>development</string>", options: .regularExpression) != nil
    }()

    /// The request for PUT /api/live, or nil when there's nothing to push or no token yet.
    static func liveSchedule(_ w: WorkoutDraft) -> Data? {
        guard let token = pushToken else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let pushes: [[String: Any]] = cardsAhead(w).compactMap { card in
            guard let standIn = LiveSeal.standIn(for: card.state), let data = try? JSONEncoder().encode(standIn),
                  let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
            return ["at": iso.string(from: card.at), "state": object]
        }
        guard !pushes.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["token": token, "sandbox": apnsSandbox, "pushes": pushes])
    }

    static func state(_ w: WorkoutDraft) -> GuideActivityAttributes.ContentState {
        let g = w.guide
        let (n, total) = w.exercisePosition(of: w.guideStep)
        let progress = "Exercise \(n) of \(total)"
        let clockStart = g?.endsAt.flatMap { end in g?.total.map { end.addingTimeInterval(-$0) } }
        var s = GuideActivityAttributes.ContentState(phase: .set, title: w.name, detail: "", hero: nil,
                                                     clockStart: clockStart, clockEnd: g?.endsAt, pausedLeft: g?.pausedLeft, progress: progress)
        switch (g?.phase, w.guideStep) {
        case let (.set?, .set(i, j)?):
            s.phase = .set
            s.title = w.items[i].name
            s.detail = w.setLabel(item: i, set: j)
            s.hero = w.hero(item: i, set: j).main
        case (.rest?, _):
            s.phase = .rest
            s.title = g?.endsAt == nil && g?.pausedLeft == nil ? "Up next" : "Rest"
            // Before another exercise: the planned rest counts down like any rest (it moves on
            // only with Continue); with none, or once it's up, time since the last set counts up.
            if g?.endsAt == nil, g?.pausedLeft == nil, g?.isPaused == false {
                if let up = g?.restUpAt, let since = g?.since, up > .now {
                    s.title = "Rest"
                    s.clockStart = since
                    s.clockEnd = up
                } else {
                    s.elapsedFrom = g?.since
                }
            }
            s.detail = w.nextLine(units: .metric).map { "Next: \($0)" } ?? "Then you're done"
        case let (.ready?, .set(i, _)?):
            s.phase = .ready
            s.title = w.items[i].name
            s.detail = "Get ready"
        case let (.hold?, .set(i, j)?):
            s.phase = .hold
            s.title = w.items[i].name
            s.detail = "Hold · " + w.setLabel(item: i, set: j)
        case let (.ready?, .cardio(k)?):
            s.phase = .ready
            s.title = CardioSection.label(w.cardio[k].modality)
            let count = w.cardio[k].intervals?.count ?? 0
            s.detail = count > 1 ? "Get ready · \(count) intervals" : "Get ready"
        case let (.interval?, .cardio(k)?):
            let list = w.cardio[k].intervals ?? []
            let n = g?.interval ?? 0
            s.phase = .interval
            s.title = CardioSection.label(w.cardio[k].modality) + " · " + (list[safe: n]?.label ?? "")
            if list.count > 1 {
                s.detail = (["Interval \(n + 1) of \(list.count)", list[safe: n]?.targetText].compactMap { $0 }).joined(separator: " · ")
                if let next = list[safe: n + 1] { s.detail += " · next: \(next.label.lowercased())" }
            } else {
                // One timed segment: just the target, no interval count or Next (#7).
                s.detail = list.first?.targetText ?? w.cardio[k].plan ?? "Cardio"
                s.singleInterval = true
            }
        case let (.cardio?, .cardio(k)?):
            s.phase = .cardio
            s.title = CardioSection.label(w.cardio[k].modality)
            s.detail = w.cardio[k].plan ?? "Cardio"
            // No countdown: time done counts up, frozen while paused.
            if g?.isPaused == true { s.pausedLeft = w.cardioElapsed(at: .now) } else { s.elapsedFrom = g?.since }
        default:
            s.phase = .done
            s.title = w.planId != nil ? "Plan done" : "Workout done"
            s.detail = "Finish on your phone"
            s.progress = "All done"
        }
        if s.hero == nil, s.clockEnd == nil, s.elapsedFrom == nil, s.pausedLeft == nil {
            s.hero = s.phase == .done ? "Done" : nil // the compact island is never empty
        }
        if g?.isPaused == true {
            s.phase = .paused
            s.detail = "Paused · " + s.detail
        }
        return s
    }
}

extension AppModel {
    /// A button on the lock screen or in the Dynamic Island.
    func handleGuideAction(_ action: GuideAction) {
        guideTick() // catch up first: the card may be older than the workout
        // Not held back by the tap guard: catching up may have just moved the screen on, and the
        // card's button was pressed for what the card showed.
        switch action {
        case .setDone: guide(automatic: true) { w, now in w.guide?.phase == .set || w.guide?.phase == .cardio ? w.completeStep(now: now) : [] }
        case .skipRest, .startNow: guide(automatic: true) { w, now in w.skipClock(now: now) }
        case .plus15: guide { w, now in w.extendClock(by: 15, now: now); return [] }
        case .pause: guide { w, now in w.pauseGuide(now: now); return [] }
        case .resume: guide { w, now in w.resumeGuide(now: now); return [] }
        case .stopHold: guide(automatic: true) { w, now in w.stopHold(now: now) }
        }
        if let w = activeWorkout { GuideActivity.update(w, units: units) }
    }
}
