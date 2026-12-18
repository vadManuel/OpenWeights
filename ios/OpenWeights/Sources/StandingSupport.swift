import Foundation
import GRDB
import OpenWeightsKit
import SwiftUI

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

/// Shown once after Save (the bar, bests, this workout's awards), or once after workouts reach
/// the history some other way (Apple Health, the assistant, a restore): the awards they earned.
struct Celebration: Identifiable, Equatable {
    enum Kind { case workout, history }
    let id = UUID()
    var kind: Kind = .workout
    var workoutName: String
    var score: Double?
    var change: Double?
    var movers: [String]
    /// The highest rank reached (it's kept once reached, even if the score dips).
    var rank: Score.Rank? = nil
    /// A plate that had come off the tree and went back on with this workout (it slams on like
    /// a new rank; the Rank award, kept for the best ever, has nothing new to show).
    var regained: Score.Rank? = nil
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
        // Female sets the weight awards on the women's ladder; unset counts as the original one.
        let sex = (try? db.setting(.profile, as: Profile.self))?.sex
        let awards = AwardBook.compute(log, score: score, units: units, targetPerWeek: target, today: today, calendar: calendar, sex: sex)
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
    private var standingKey: String { "\(today)-\(units.load.rawValue)-\(units.distance.rawValue)-\(schedulePrefs.target_sessions_per_week)-\(profile.sex ?? "")" }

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

    /// After a workout is saved: the score on the bar, the lifts that beat their best, and the
    /// awards this workout earned. Awards earned some other way wait for `celebrateHistory`.
    func celebrate(workout w: WorkoutDraft, sessionId: String?) {
        let s = standing()
        let bests = sessionId.flatMap { s.bests[$0] }?.filter(\.headline) ?? []
        let list = takeUnseen(s) { award, i in sessionId != nil && award.earnedIn[safe: i] == sessionId }
        let last = s.score?.lastWorkout
        let rose = (last?.change ?? 0) >= 0.5 && s.score?.points.last?.day == today
        let items = Achievement.ordered(bests: bests, awards: list)
        // A stretch session: no bar (the score is strength), only awards it earned.
        if w.isStretch {
            guard !list.isEmpty else { return }
            celebration = Celebration(workoutName: w.name, score: nil, change: nil, movers: [], sessionId: sessionId,
                                      achievements: Achievement.ordered(bests: [], awards: list))
            return
        }
        // Every save with a score shows the bar (a quiet day: just the bar filling).
        guard s.score != nil || !items.isEmpty else { return }
        let regained = rose ? s.score?.plates.filter { $0.reached == today && $0.lostOn != nil }.last?.rank : nil
        celebration = Celebration(workoutName: w.name, score: s.score?.current, change: rose ? last?.change : nil,
                                  movers: rose ? last?.movers ?? [] : [], rank: s.score?.held, regained: regained,
                                  sessionId: sessionId, achievements: items)
    }

    /// Workouts reached the history another way (Apple Health, the assistant, a restore): the
    /// awards they earned, celebrated now if nothing's in the way, else kept for Today's card.
    /// (While the app is starting, its launch does this when the loading is done.)
    func celebrateHistory() async {
        guard !launching, let c = await historyCelebration() else { return }
        for _ in 0..<60 where syncing || health.reading { try? await Task.sleep(for: .milliseconds(500)) }
        await CuePlayer.shared.prepareThuds()
        present(history: c)
    }

    /// History awards not celebrated yet, as a celebration (they're marked shown).
    func historyCelebration() async -> Celebration? {
        guard onboarded else { return nil }
        let s = await loadStanding()
        let list = takeUnseen(s) { _, _ in true }
        guard !list.isEmpty else { return nil }
        return Celebration(kind: .history, workoutName: "", score: nil, change: nil, movers: [],
                           achievements: Achievement.ordered(bests: [], awards: list))
    }

    private func present(history c: Celebration) {
        if activeWorkout == nil, celebration == nil, health.firstRead == nil { celebration = c } else { pendingHistory = c }
    }

    /// Behind the launch screen: the history, the score and awards, a sync (at most a few
    /// seconds of it), the celebration's sounds. Then the app, and any history awards waiting.
    func launch() async {
        guard launching else { return }
        guard onboarded else { launching = false; return }
        let started = Date.now
        launchStep = 1
        _ = await loadStanding()
        launchStep = 2
        if account != nil {
            startLive()
            Task { await syncNow() }
            try? await Task.sleep(for: .milliseconds(80))
            let until = Date.now.addingTimeInterval(4)
            while syncing, Date.now < until { try? await Task.sleep(for: .milliseconds(100)) }
        }
        await replayHealthAwardsOnce()
        let history = await historyCelebration()
        await CuePlayer.shared.prepareThuds()
        launchStep = 3
        // Long enough to see the last plate go on; never a flash.
        let shown = Date.now.timeIntervalSince(started)
        if shown < 1.1 { try? await Task.sleep(for: .seconds(1.1 - shown)) }
        withAnimation(.easeOut(duration: 0.35)) { launching = false }
        if let history {
            try? await Task.sleep(for: .milliseconds(450))
            present(history: history)
        }
        afterCelebration { [weak self] in
            self?.backupIfDue()
            await self?.readHealth()
        }
    }

    /// Work that reloads the history (a sync, a Health read, a backup) waits until the
    /// celebration is closed, so it never stalls an award landing.
    func afterCelebration(_ work: @escaping @MainActor () async -> Void) {
        Task { @MainActor [weak self] in
            while self?.celebration != nil { try? await Task.sleep(for: .milliseconds(400)) }
            await work()
        }
    }

    /// Once, after the update that celebrates history on arrival: awards earned by workouts that
    /// came from Apple Health were marked shown by the old after-Save celebration (which showed
    /// them as that workout's). Unmark them, so they're celebrated as history once.
    func replayHealthAwardsOnce() async {
        let flag = "OpenWeightsReplayedHealthAwards7" // 7: once more (owner asked)
        guard onboarded, !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let ids = (try? await db.writer.read { try String.fetchSet($0, sql: "SELECT id FROM session WHERE source = 'healthkit'") }) ?? []
        guard !ids.isEmpty, var seen = try? db.setting(.awards, as: AwardsSeen.self) else { return }
        let s = await loadStanding()
        var drop = Set<String>()
        for a in s.awards {
            for (i, key) in a.keys.enumerated() {
                if let id = a.earnedIn[safe: i] ?? nil, ids.contains(id) { drop.insert(key) }
            }
        }
        guard !drop.isEmpty else { return }
        seen.keys.removeAll { drop.contains($0) }
        try? db.setSetting(.awards, seen)
    }

    /// Shows the history awards kept for later (Today's card).
    func openPendingHistory() {
        guard let c = pendingHistory else { return }
        pendingHistory = nil
        celebration = c
    }

    /// Award tiers not shown before that `include` picks, the top new tier of each family; those
    /// are marked as shown. (Before the first look everything counts as shown: no parade.)
    private func takeUnseen(_ s: Standing, include: (Award, Int) -> Bool) -> [(award: Award, tier: Award.Tier)] {
        guard var seen = try? db.setting(.awards, as: AwardsSeen.self) else { return [] }
        let old = Set(seen.keys)
        var fresh: [(Award, Award.Tier, String)] = []
        for a in s.awards {
            for (i, key) in a.keys.enumerated() where !old.contains(key) && include(a, i) { fresh.append((a, a.tiers[i], key)) }
        }
        guard !fresh.isEmpty else { return [] }
        seen.keys = Array(old.union(fresh.map(\.2))).sorted()
        try? db.setSetting(.awards, seen)
        var best: [String: (Award, Award.Tier)] = [:]
        for f in fresh { best[f.0.id] = (f.0, f.1) }
        return best.values.map { (award: $0.0, tier: $0.1) }
    }
}
