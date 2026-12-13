import Foundation
import OpenWeightsKit

/// The score and the awards, worked out from the history on the phone.
struct Standing: Sendable {
    /// Strength.
    var score: Score?
    /// Cardio minutes a week.
    var cardio: CardioVolume?
    /// Personal bests, by workout.
    var bests: [String: [Best]] = [:]
    var awards: [Award]
    /// The "we went through your history" note is still open.
    var showIntro: Bool

    var earned: Int { AwardBook.earnedCount(awards) }
    var total: Int { AwardBook.total(awards) }
    var visible: [Award] { awards.filter { !$0.hidden } }

    /// Closest next tiers that have started (not secrets), nearest first.
    var nextUp: [Award] {
        visible.filter { $0.group != .secret && $0.next != nil && $0.progress > 0 && $0.times == 0 && $0.id != "rank" }
            .sorted { $0.fraction > $1.fraction }
            .prefix(3).map { $0 }
    }

    /// The latest earned awards, one per shape, for the Progress card.
    var recent: [Award] {
        var shapes = Set<String>(), out: [Award] = []
        for a in visible.filter(\.isEarned).sorted(by: { ($0.lastEarned ?? "") > ($1.lastEarned ?? "") }) {
            let shape = "\(a.art)"
            if shapes.insert(shape).inserted { out.append(a) }
            if out.count == 4 { break }
        }
        return out
    }
}

/// Shown once after Save: the score's change and any new award.
struct Celebration: Identifiable, Equatable {
    let id = UUID()
    var workoutName: String
    var score: Double?
    var change: Double?
    var movers: [String]
    /// The saved workout, which the bests row opens.
    var sessionId: String? = nil
    /// New bests and award tiers, easiest first and rarest last (the order they land).
    var achievements: [Achievement]

    static func == (a: Celebration, b: Celebration) -> Bool { a.id == b.id }
}

extension Standing {
    /// Works it all out from the database. Off the main thread: it reads the whole history.
    nonisolated static func compute(db: AppDatabase, units: Units, target: Int, today: String, calendar: LocalCalendar) -> Standing {
        let log = (try? TrainingLog.load(db)) ?? TrainingLog(sessions: [])
        let score = Score.compute(log, today: today, calendar: calendar)
        let awards = AwardBook.compute(log, score: score, units: units, targetPerWeek: target, today: today, calendar: calendar)
        var seen = try? db.setting(.awards, as: AwardsSeen.self)
        if seen == nil {
            // First look: everything from the history counts as seen; no parade of celebrations.
            let s = AwardsSeen(keys: awards.flatMap(\.keys), introDone: awards.allSatisfy { !$0.isEarned })
            try? db.setSetting(.awards, s)
            seen = s
        }
        return Standing(score: score, cardio: CardioVolume.compute(log, today: today), bests: BestsBook.compute(log, score: score),
                        awards: awards, showIntro: !(seen?.introDone ?? true))
    }
}

extension AppModel {
    private var standingKey: String { "\(today)-\(units.load.rawValue)-\(units.distance.rawValue)-\(schedulePrefs.target_sessions_per_week)" }

    /// Now, on this thread (after Save, where it's needed at once).
    func standing() -> Standing {
        let s = Standing.compute(db: db, units: units, target: schedulePrefs.target_sessions_per_week, today: today, calendar: calendar)
        standingCache = (standingKey, s)
        return s
    }

    /// The cached standing, or worked out in the background. The cache is dropped on every reload.
    func loadStanding() async -> Standing {
        let key = standingKey
        if let c = standingCache, c.key == key { return c.value }
        let (db, units, target, today, calendar) = (db, units, schedulePrefs.target_sessions_per_week, today, calendar)
        let s = await Task.detached(priority: .userInitiated) {
            Standing.compute(db: db, units: units, target: target, today: today, calendar: calendar)
        }.value
        standingCache = (key, s)
        return s
    }

    func closeAwardsIntro() {
        guard var s = try? db.setting(.awards, as: AwardsSeen.self) else { return }
        s.introDone = true
        try? db.setSetting(.awards, s)
        standingCache?.value.showIntro = false
    }

    /// After a workout is saved: the score's change, the lifts that beat their best, and awards
    /// not shown before.
    func celebrate(workout w: WorkoutDraft, sessionId: String?) {
        let before = try? db.setting(.awards, as: AwardsSeen.self)
        let s = standing()
        let bests = sessionId.flatMap { s.bests[$0] }?.filter(\.headline) ?? []
        var list: [(award: Award, tier: Award.Tier)] = []
        if var seen = before {
            let old = Set(seen.keys)
            var fresh: [(Award, Award.Tier)] = []
            for a in s.awards {
                for (i, key) in a.keys.enumerated() where !old.contains(key) { fresh.append((a, a.tiers[i])) }
            }
            seen.keys = Array(old.union(s.awards.flatMap(\.keys))).sorted()
            try? db.setSetting(.awards, seen)
            // Only the top new tier of each family.
            var best: [String: (Award, Award.Tier)] = [:]
            for f in fresh { best[f.0.id] = f }
            list = best.values.map { (award: $0.0, tier: $0.1) }
        }
        let last = s.score?.lastWorkout
        let rose = (last?.change ?? 0) >= 0.5 && s.score?.points.last?.day == today
        let items = Achievement.ordered(bests: bests, awards: list)
        guard rose || !items.isEmpty else { return }
        celebration = Celebration(workoutName: w.name, score: s.score?.current, change: rose ? last?.change : nil,
                                  movers: rose ? last?.movers ?? [] : [], sessionId: sessionId, achievements: items)
    }
}
