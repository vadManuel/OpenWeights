import OpenWeightsKit
import Foundation
import GRDB
import AVFoundation
import Observation
import SwiftUI
import UserNotifications

/// App state and actions. The database is the source of truth; this holds what the
/// screens show and reloads it after every change.
@MainActor @Observable
final class AppModel {
    let db: AppDatabase
    let workouts: Workouts
    let programs: Programs
    let sync: SyncEngine
    /// Live updates while the app is open (LiveSupport.swift).
    let live: LiveLink
    /// Rebuilt when the time zone changes (TodaySupport.watchDayChanges).
    private(set) var calendar = LocalCalendar(timeZone: .current)
    var serverURL: URL

    private(set) var account: AccountSettings?
    private(set) var units: Units = .metric
    private(set) var gyms: [Gym] = []
    private(set) var gymSettings: GymSettings?
    private(set) var inbox: [PlanRecord] = []
    private(set) var history: [WorkoutSession] = []
    private(set) var sharing = Sharing()
    private(set) var activeProgram: PlanRecord?
    private(set) var schedule: ProgramSchedule?
    private(set) var programDone: Set<String> = []
    /// Sessions of open plans already logged, as "plan:ref": they leave Today and Plan.
    private(set) var planSessionsDone: Set<String> = []
    private(set) var incomingPrograms: [PlanRecord] = []
    /// Recently deleted workouts (and versions before an edit), newest first.
    private(set) var trash: [TrashEntry] = []
    private(set) var constraints: [ConstraintRecord] = []
    private(set) var profile = Profile()
    private(set) var goals = Goals()
    private(set) var schedulePrefs = SchedulePrefs()
    /// Saved machine setups (sled, pulley, attachment, seat) at the running workout's gym.
    var setups: [String: ExerciseSetup] = [:]
    var today: String { calendar.day(.now) }
    var activeWorkout: WorkoutDraft? { didSet { persistWorkout() } }
    var syncing = false
    /// Apple Health: settings and what its screens show (HealthSupport.swift).
    var health = HealthUI()
    var message: String? {
        didSet {
            if message != oldValue { undo = nil }
            // A message held back for an Undo toast shows once that toast is gone.
            if message == nil, let next = pendingNotice { pendingNotice = nil; message = next }
        }
    }
    /// Sync's own message, waiting while an Undo toast is up (owner, Dec 16).
    private var pendingNotice: String?

    /// A message the app shows by itself (sync results and errors): it never replaces an Undo
    /// toast, so Undo isn't lost; it waits and shows after.
    func notice(_ text: String) {
        if undo != nil, message != nil { pendingNotice = text } else { message = text }
    }
    /// Bumped when body values change, so You › Body and its histories read them again.
    var bodyRevision = 0
    /// Shown as "Undo" on the toast with the current message.
    var undo: (() -> Void)?
    /// The assistant's words for the workout just started (#20), shown before the first set.
    /// Guided mode waits for it. Not saved: a relaunch goes straight to the workout.
    struct Intro: Equatable { var title: String; var line: String }
    var intro: Intro?
    /// The score's change and new awards, shown once after Save.
    var celebration: Celebration?
    /// The launch screen is up while the app loads; `launchStep` plates of 3 are on its logo.
    var launching = true
    var launchStep = 0
    /// History awards that arrived during a workout (or under another sheet): Today's card opens them.
    var pendingHistory: Celebration?
    /// The score and awards, worked out once per change to the data (dropped on reload).
    @ObservationIgnored var standingCache: (key: String, value: Standing)?
    /// The Progress tab's data, worked out in the background (ProgressViews.swift).
    @ObservationIgnored var progressCache: (key: String, value: ProgressTab.Loaded)?
    let backup = CloudBackup()
    /// Length of the current rest period, for the timer ring. Not saved: after a relaunch
    /// the ring starts full from what's left.
    var restTotal: Double?
    /// The workout shows every set as a list instead of one step at a time.
    var showingList = false
    /// Adjust is open on a guided step: a get-ready clock waits without the pause sheet.
    var adjustingStep = false
    /// The workout is on screen (false: minimized to the tab bar accessory, still running).
    var workoutOpen = false
    /// The tab on screen. Other screens switch it: the week strip opens Plan, an import
    /// link lands on Plan, "Manage gyms…" opens You.
    var tab: AppTab = .today
    /// Progress shows its trends or the workout history.
    var progressView: ProgressSegment = .trends
    /// The screens pushed on the Progress tab (a lift, Score, Awards).
    var progressPath = NavigationPath()
    /// The screens pushed on the You tab (Manage gyms…, Planning around…).
    var youPath: [YouRoute] = []
    /// Bumped when Plan is opened, so the tab badge redraws.
    var planSeenTick = 0
    /// Taps on guided controls are ignored until then, after the screen changed by itself.
    var guideGuardUntil = Date.distantPast
    /// True during that window, so the guarded buttons redraw when it ends.
    var guideGuarded = false
    /// When each set was last ticked in the list: a shaky second tap within 2 s doesn't untick it (#34).
    @ObservationIgnored var tickedAt: [UUID: Date] = [:]
    /// The server holds lock-screen cards to push for this workout (#3).
    @ObservationIgnored var livePushScheduled = false
    /// A full-screen flash for a cue (accessibility setting).
    var flash: Color?
    /// Runs the guided clock, in the foreground and (with sound on) in the background.
    @ObservationIgnored var guideTicker: Task<Void, Never>?
    /// Which countdown second has had its cue, for the clock that ends at `end`. Kept out of
    /// the workout so a second passing doesn't redraw every screen showing the workout.
    @ObservationIgnored var cuedShadow: (end: Date?, cued: Int?)?
    /// The sync in progress. Its own task, so a caller going away (pull-to-refresh ends
    /// whenever the screen redraws) never cancels the network requests halfway.
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// The server said the assistant queued something while a sync was running: run once more.
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored var liveTask: Task<Void, Never>?
    @ObservationIgnored var networkWatch: NetworkWatch?

    var onboarded: Bool { gymSettings != nil }

    /// Simulator screenshots: skip permission prompts (-OpenWeightsNoPrompts YES). Always false in Release.
    static var quietPrompts: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "OpenWeightsNoPrompts")
        #else
        false
        #endif
    }

    /// "Not now" on onboarding's alerts step: the app doesn't ask again on its own (You › Rest alerts does).
    static let alertsNotNowKey = "OpenWeightsAlertsNotNow"

    /// Whether a rest or guide alert can be scheduled: yes if allowed; if never asked, asks,
    /// unless the user said Not now during onboarding.
    static func mayNotify() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined:
            guard !quietPrompts, !UserDefaults.standard.bool(forKey: alertsNotNowKey) else { return false }
            return (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        default: return false
        }
    }

    init(db: AppDatabase, serverURL: URL) {
        self.db = db
        self.serverURL = serverURL
        workouts = Workouts(db: db)
        programs = Programs(db: db)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        sync = SyncEngine(db: db, builder: SnapshotBuilder(appVersion: version))
        live = LiveLink(db: db)
        // Plans received before the app kept their custom exercises: name them now.
        try? InboxApplier.backfillCustomExercises(db.writer)
        reload()
        loadHealthSettings()
        activeWorkout = try? db.setting(.activeWorkout, as: WorkoutDraft.self)
        workoutOpen = activeWorkout != nil
        // Lock-screen buttons run here, in the app's process.
        GuideActionHandler.handle = { [weak self] in self?.handleGuideAction($0) }
        GuideActivity.onToken = { [weak self] in self?.scheduleLivePush() }
        // A phone call pauses guided mode; it never resumes by itself.
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated { self?.guide { w, now in w.pauseGuide(now: now); return [] } }
        }
        if activeWorkout?.guide != nil { startGuideTicker() }
    }

    static func live() throws -> AppModel {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let server = (Bundle.main.object(forInfoDictionaryKey: "OpenWeightsServerURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "http://localhost:8787")!
        return AppModel(db: try .onDisk(directory: dir.appending(path: "OpenWeights")), serverURL: server)
    }

    /// Midnight passed or the time zone changed: "today" moved, so redraw what depends on it.
    func dayChanged() {
        calendar = LocalCalendar(timeZone: .current)
        reload()
    }

    func reload() {
        standingCache = nil
        // Body values can change from outside the Body screens (the assistant, Apple Health):
        // every reload makes You › Body read them again.
        bodyRevision += 1
        do {
            account = try db.setting(.account, as: AccountSettings.self)
            units = try db.setting(.units, as: Units.self) ?? .metric
            sharing = try db.setting(.sharing, as: Sharing.self) ?? Sharing()
            gymSettings = try db.setting(.gymSettings, as: GymSettings.self)
            profile = try db.setting(.profile, as: Profile.self) ?? Profile()
            goals = try db.setting(.goals, as: Goals.self) ?? Goals()
            schedulePrefs = try db.setting(.schedule, as: SchedulePrefs.self) ?? SchedulePrefs()
            try db.writer.read { db in
                gyms = try Gym.filter(Column("archived_at") == nil).order(Column("name")).fetchAll(db)
                inbox = try PlanRecord.filter(["inbox", "scheduled"].contains(Column("status")) && Column("kind") == "plan")
                    .order(Column("received_at").desc).fetchAll(db)
                history = try WorkoutSession.order(Column("started_at").desc).limit(100).fetchAll(db)
                trash = try WorkoutTrash.list(db)
                constraints = try ConstraintRecord.order(Column("since").desc).fetchAll(db)
            }
            try programs.finishIfOver(today: today)
            activeProgram = try programs.active()
            schedule = activeProgram?.programPlan.map { ProgramSchedule($0, calendar: calendar) }
            programDone = try activeProgram.map { try programs.completed($0.id) } ?? []
            planSessionsDone = Set(try inbox.flatMap { p in try workouts.loggedSessions(plan: p.id).map { "\(p.id):\($0)" } })
            incomingPrograms = try programs.incoming()
        } catch {
            message = "Couldn't load data: \(error.localizedDescription)"
        }
        publishWidgets()
        if onboarded { warmProgress() } // the Progress tab opens on its data, not a spinner
    }

    // MARK: Onboarding

    func completeOnboarding(units: Units, experience: String, goal: String, sessionsPerWeek: Int, minutes: Int,
                            preset: Catalog.GymPreset, server: URL) {
        serverURL = server
        do {
            try db.setSetting(.units, units)
            try db.setSetting(.profile, Profile(experience: experience))
            try db.setSetting(.goals, Goals(primary: goal))
            try db.setSetting(.schedule, SchedulePrefs(target_sessions_per_week: sessionsPerWeek, session_minutes: minutes))
            let gym = Gym(name: preset.id == "bodyweight" ? "Anywhere" : preset.name, items: preset.items,
                          weights: preset.default_weights?[units.load.rawValue], notes: preset.notes)
            try db.writer.write { try gym.insert($0) }
            try db.setSetting(.gymSettings, GymSettings(default_gym_id: gym.id, by_day: [:]))
            Task { _ = try? await sync.account(server: serverURL); reload() }
            reload()
        } catch {
            message = "Setup failed: \(error.localizedDescription)"
        }
    }

    var connectorURL: URL? {
        account.flatMap { a in AccountToken(a.token).map { $0.connectorURL(server: a.server) } }
    }

    // MARK: Sync

    /// Syncs, or waits for the sync already running. Cancelling the caller only stops the waiting.
    func syncNow() async {
        guard onboarded, account != nil else { return }
        if let running = syncTask { await running.value; return }
        let task = Task {
            repeat { syncAgain = false; await runSync() } while syncAgain
            syncTask = nil
        }
        syncTask = task
        await task.value
    }

    /// The server says the assistant queued something: sync now, or once more right after
    /// the sync that's running (it may have fetched before the item arrived).
    func syncSoon() {
        if syncTask != nil { syncAgain = true } else { Task { await syncNow() } }
    }

    private func runSync() async {
        syncing = true
        defer { syncing = false }
        let started = Date.now
        do {
            let report = try await sync.sync()
            if report.applied > 0 { notice("Received \(report.applied) update\(report.applied == 1 ? "" : "s") from your assistant") }
            if report.applied > 0 {
                reload()
                Task { await backup.backUp(db) }
                Task { await saveWorkoutsToHealth() } // the assistant's edits and deletes reach Health
            }
            // A gym change says what changed, with Undo: it changes what the next workout suggests.
            if let change = (try? db.gymChanges(since: started))?.last { announce(change) }
            if report.applied > 0 { await celebrateHistory() }
            startLive() // the first sync makes the account the socket needs
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            notice("Sync failed: \(error.localizedDescription)")
        }
        reload()
    }

    /// "Your assistant changed Home garage. Added pull-up bar." with Undo (then Redo).
    func announce(_ change: GymChangeRecord) {
        let name = change.after.name
        message = change.before == nil ? "Your assistant added a gym: \(name)." : "Your assistant changed \(name). \(change.summary(units: units))"
        undo = { [weak self] in
            guard let self else { return }
            self.setGymChange(undone: true, change)
            self.message = "Change to \(name) undone"
            self.undo = { [weak self] in
                self?.setGymChange(undone: false, change)
                self?.message = "Change to \(name) redone"
            }
        }
    }

    func setGymChange(undone: Bool, _ change: GymChangeRecord) {
        do { try db.setGymChangeUndone(undone, id: change.id) } catch { message = error.localizedDescription }
        reload()
    }

    func handle(url: URL) {
        // A widget or an app link (openweights://today, plan, start…): go there. Only links
        // carrying a plan (#v1.…) are imports.
        if url.scheme == "openweights", !(url.fragment ?? "").hasPrefix("v1.") {
            // Widgets always land on Today; only their Start (or Resume) button goes into the workout.
            let name = url.host ?? "today"
            if name == "today" { tab = .today } else { open(tabNamed: name) }
            return
        }
        do {
            let items = ImportLink.items(try ImportLink.decode(url))
            try InboxApplier().apply(items, source: "import", to: db)
            message = "Imported from your assistant"
            tab = .plan
            reload()
            Task { await syncNow() }
        } catch {
            message = "That link couldn't be imported."
        }
    }

    // MARK: Workouts

    func gymFor(session: SessionPlan) -> Gym? {
        GymResolution.gym(for: session.gym_id, date: session.date, gyms: gyms, settings: gymSettings, today: today, calendar: calendar)
    }

    var todaysGym: Gym? {
        GymResolution.gym(for: nil, date: nil, gyms: gyms, settings: gymSettings, today: today, calendar: calendar)
    }

    // MARK: Programs

    /// This week's sessions of the active program, or the first week if it hasn't started.
    var thisWeek: [ProgramSchedule.Entry] {
        guard let s = schedule else { return [] }
        let week = s.week(containing: today) ?? 1
        return s.entries.filter { $0.week == week }
    }

    func acceptProgram(_ p: PlanRecord) {
        do { try programs.accept(p.id); message = "Program started" } catch { message = error.localizedDescription }
        reload()
        Task { await syncNow() }
    }

    func declineProgram(_ p: PlanRecord) {
        try? programs.decline(p.id)
        reload()
    }

    func start(entry: ProgramSchedule.Entry, gym: Gym?) {
        guard let program = activeProgram else { return }
        do {
            var draft = try workouts.draft(plan: nil, session: entry.session, gym: gym)
            draft.planId = Programs.sessionPlanId(program: program.id, entry: entry.id)
            showingList = false
            activeWorkout = draft
            intro = Self.intro(for: entry.session)
            workoutOpen = true
        } catch { message = "Couldn't start: \(error.localizedDescription)" }
    }

    func start(plan: PlanRecord, session: SessionPlan, gym: Gym?) {
        do {
            showingList = false
            activeWorkout = try workouts.draft(plan: plan, session: session, gym: gym)
            intro = Self.intro(for: session)
            workoutOpen = true
        }
        catch { message = "Couldn't start: \(error.localizedDescription)" }
    }

    static func intro(for session: SessionPlan) -> Intro? {
        guard let line = session.encouragement?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty else { return nil }
        return Intro(title: session.name, line: line)
    }

    func startEmpty(gym: Gym?) {
        showingList = true // nothing to guide through yet
        activeWorkout = workouts.emptyDraft(gym: gym)
        workoutOpen = true
    }

    func addExercise(_ id: String) {
        guard var w = activeWorkout,
              let item = try? workouts.item(for: id, group: (w.items.map(\.group).max() ?? -1) + 1, gym: gyms.first { $0.id == w.gymId })
        else { return }
        w.items.append(item)
        activeWorkout = w
    }

    func addCardio(_ modality: String) {
        activeWorkout?.cardio.append(.init(modality: modality, indoor: nil))
    }

    // MARK: Rest timer

    func startRest(seconds: Int) {
        let ends = Date.now.addingTimeInterval(TimeInterval(seconds))
        restTotal = Double(seconds)
        activeWorkout?.restEndsAt = ends
        scheduleRestNotification(at: ends)
    }

    /// After a set is ticked: the right rest for its place in a superset/circuit, or none.
    func setDone(item: Int, set: Int) {
        if let seconds = activeWorkout?.restAfter(item: item, set: set), seconds > 0 { startRest(seconds: seconds) }
        else { endRest() }
    }

    func extendRest(by seconds: Int) {
        guard let ends = activeWorkout?.restEndsAt else { return }
        let new = max(Date.now, ends).addingTimeInterval(TimeInterval(seconds))
        restTotal = max(restTotal ?? 0, new.timeIntervalSinceNow)
        activeWorkout?.restEndsAt = new
        scheduleRestNotification(at: new)
    }

    func endRest() {
        activeWorkout?.restEndsAt = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
    }

    /// 20 minutes after guided mode reaches the end without Save, one reminder (the workout's
    /// time already stopped at the last set, so nothing is lost by saving late).
    func scheduleUnsavedReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["unsaved"])
        Task {
            guard await AppModel.mayNotify() else { return }
            let content = UNMutableNotificationContent()
            content.title = "Workout not saved"
            content.body = "Open OpenWeights to finish it."
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "unsaved", content: content,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 20 * 60, repeats: false)))
        }
    }

    func cancelUnsavedReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["unsaved"])
    }

    /// Only fires if the app isn't in front; in the app, the timer bar shows it.
    private func scheduleRestNotification(at date: Date) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["rest"])
        let interval = date.timeIntervalSinceNow
        guard interval > 1 else { return }
        Task {
            guard await AppModel.mayNotify() else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest's up"
            content.body = "Time for your next set."
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "rest", content: content,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)))
        }
    }

    func finishWorkout(rpe: Double?) {
        guard let w = activeWorkout else { return }
        do {
            // Guided to the end: the workout ended with its last step, not when Save was tapped.
            let ended = w.guide?.phase == .done ? (w.guide?.since ?? .now) : .now
            let saved = w.doneCount > 0 ? try workouts.finish(w, sessionRpe: rpe, endedAt: ended) : nil
            cancelUnsavedReminder()
            endRest()
            endGuide()
            activeWorkout = nil
            reload()
            if w.doneCount > 0 { celebrate(workout: w, sessionId: saved) }
            afterCelebration { [weak self] in
                guard let self else { return }
                Task { await self.syncNow() }
                Task { await self.saveWorkoutsToHealth() }
                Task { await self.backup.backUp(self.db) }
            }
        } catch {
            message = "Couldn't save the workout: \(error.localizedDescription)"
        }
    }

    func discardWorkout() {
        cancelUnsavedReminder()
        endRest()
        endGuide()
        activeWorkout = nil
    }

    func endGuide() {
        workoutOpen = false
        guideTicker?.cancel()
        guideTicker = nil
        CuePlayer.shared.keepAlive(false)
        clearGuideNotification()
        cancelLivePush()
        GuideActivity.end()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func persistWorkout() {
        if let w = activeWorkout { try? db.setSetting(.activeWorkout, w) }
        else { try? db.writer.write { try $0.execute(sql: "DELETE FROM setting WHERE key = 'active_workout'") } }
        // Starting or ending a workout changes what the widgets show.
        if (activeWorkout?.name) != WidgetSummary.load()?.inProgress { publishWidgets() }
    }

    // MARK: Delete and restore

    /// Moves a workout to Recently deleted (30 days), with Undo.
    func deleteWorkout(_ session: WorkoutSession) {
        do {
            try db.writer.write { try WorkoutTrash.delete(session.id, by: "user", $0, now: .now) }
            reload()
            message = "Deleted \u{201C}\(session.displayName)\u{201D} · in Recently deleted"
            undo = { [weak self] in self?.restoreWorkout(session.id) }
            Task { await syncNow() } // the assistant's copy of the history follows
            Task { await saveWorkoutsToHealth() } // its copy in Apple Health goes too
        } catch {
            message = "Couldn't delete: \(error.localizedDescription)"
        }
    }

    func restoreWorkout(_ sessionId: String) {
        do {
            try db.writer.write { try WorkoutTrash.restore(sessionId, by: "user", $0, now: .now) }
            reload()
            message = "Restored"
            Task { await syncNow() }
            Task { await saveWorkoutsToHealth() }
        } catch {
            message = "Couldn't restore: \(error.localizedDescription)"
        }
    }

    /// Removes a Recently deleted entry for good (the user confirmed).
    func purge(_ t: TrashEntry) {
        _ = try? db.writer.write { try t.delete($0) }
        reload()
        Task { await syncNow() }
    }

    func removeConstraint(_ c: ConstraintRecord) {
        do {
            _ = try db.writer.write { try c.delete($0) }
            reload()
            message = "Removed “\(c.description)”"
            undo = { [weak self] in
                guard let self else { return }
                try? self.db.writer.write { try c.insert($0) }
                self.reload()
                self.message = nil
            }
            Task { await syncNow() }
        } catch {
            message = "Couldn't remove: \(error.localizedDescription)"
        }
    }

    // MARK: Swap

    /// Swaps the exercise for the sets not done yet. Undo puts the workout back as it was.
    func swap(item index: Int, to exerciseId: String) {
        guard var w = activeWorkout, let old = w.items[safe: index] else { return }
        let before = w
        do {
            try workouts.swap(&w, item: index, to: exerciseId, gym: gyms.first { $0.id == w.gymId })
            activeWorkout = w
            if w.guide != nil { guide { w, now in w.resyncGuide(now: now) } }
            let name = w.items.first { $0.exerciseId == exerciseId }?.name ?? exerciseId
            message = "Swapped \(old.name) for \(name)"
            undo = { [weak self] in
                guard let self, self.activeWorkout?.startedAt == before.startedAt else { return }
                self.activeWorkout = before
                if before.guide != nil { self.guide { w, now in w.resyncGuide(now: now) } }
                self.message = nil
            }
        } catch {
            message = "Couldn't swap: \(error.localizedDescription)"
        }
    }

    // MARK: Backup

    /// Backs up if the last backup is older than a day (launch, going to the background).
    func backupIfDue() {
        guard onboarded else { return }
        Task { await backup.backUp(db, ifOlderThan: 20 * 3600) }
    }

    /// Replaces everything on this phone with a backup. What's here is backed up first.
    func restore(_ entry: CloudBackup.Entry) async -> Bool {
        guard activeWorkout == nil else { message = "Finish or discard the workout first."; return false }
        if onboarded, ((try? DatabaseBackup.summary(db).workouts) ?? 0) > 0 {
            await backup.backUp(db, beforeRestore: true)
            if case .failed(let why) = backup.status {
                message = "Didn't restore: couldn't back up this phone first. \(why)"
                return false
            }
        }
        do {
            let s = try await backup.restore(entry, into: db)
            reload()
            message = "Restored \(s.workouts) workout\(s.workouts == 1 ? "" : "s")"
            await celebrateHistory()
            Task { await syncNow() }
            return true
        } catch {
            message = "Couldn't restore: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Gyms and settings

    func save(gym: Gym) {
        var g = gym
        g.updatedBy = "user"
        g.updatedAt = .now
        do { try db.writer.write { try g.save($0) } } catch { message = error.localizedDescription }
        reload()
    }

    func makeDefault(_ gym: Gym) {
        guard var s = gymSettings else { return }
        s.default_gym_id = gym.id
        try? db.setSetting(.gymSettings, s)
        reload()
    }

    func archive(_ gym: Gym) {
        guard gym.id != gymSettings?.default_gym_id else { message = "Make another gym the default first."; return }
        var g = gym
        g.archivedAt = .now
        save(gym: g)
    }

    func setUnits(_ u: Units) { try? db.setSetting(.units, u); reload() }
    func setSharing(_ s: Sharing) { try? db.setSetting(.sharing, s); reload() }

    func deleteServerData() async {
        do { try await sync.deleteServerData(); message = "Deleted everything the server held. Your data on this phone is unchanged." }
        catch { message = "Couldn't delete: \(error.localizedDescription)" }
    }

    func display(_ value: Double?) -> String {
        value.map { "\(TrainingMath.number($0)) \(units.load.rawValue)" } ?? "—"
    }
}
