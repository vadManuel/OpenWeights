import CloutKit
import Foundation
import GRDB
import Observation

/// App state and actions. The database is the source of truth; this holds what the
/// screens show and reloads it after every change.
@MainActor @Observable
final class AppModel {
    let db: AppDatabase
    let workouts: Workouts
    let sync: SyncEngine
    let serverURL: URL

    private(set) var account: AccountSettings?
    private(set) var units: Units = .metric
    private(set) var gyms: [Gym] = []
    private(set) var gymSettings: GymSettings?
    private(set) var inbox: [PlanRecord] = []
    private(set) var history: [WorkoutSession] = []
    private(set) var sharing = Sharing()
    var activeWorkout: WorkoutDraft? { didSet { persistWorkout() } }
    var syncing = false
    var message: String?

    var onboarded: Bool { gymSettings != nil }

    init(db: AppDatabase, serverURL: URL) {
        self.db = db
        self.serverURL = serverURL
        workouts = Workouts(db: db)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        sync = SyncEngine(db: db, builder: SnapshotBuilder(appVersion: version))
        reload()
        activeWorkout = try? db.setting(.activeWorkout, as: WorkoutDraft.self)
    }

    static func live() throws -> AppModel {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let server = (Bundle.main.object(forInfoDictionaryKey: "CloutServerURL") as? String).flatMap(URL.init(string:))
            ?? URL(string: "http://localhost:8787")!
        return AppModel(db: try .onDisk(directory: dir.appending(path: "Clout")), serverURL: server)
    }

    func reload() {
        do {
            account = try db.setting(.account, as: AccountSettings.self)
            units = try db.setting(.units, as: Units.self) ?? .metric
            sharing = try db.setting(.sharing, as: Sharing.self) ?? Sharing()
            gymSettings = try db.setting(.gymSettings, as: GymSettings.self)
            try db.writer.read { db in
                gyms = try Gym.filter(Column("archived_at") == nil).order(Column("name")).fetchAll(db)
                inbox = try PlanRecord.filter(["inbox", "scheduled"].contains(Column("status")) && Column("kind") == "plan")
                    .order(Column("received_at").desc).fetchAll(db)
                history = try WorkoutSession.order(Column("started_at").desc).limit(100).fetchAll(db)
            }
        } catch {
            message = "Couldn't load data: \(error.localizedDescription)"
        }
    }

    // MARK: Onboarding

    func completeOnboarding(units: Units, experience: String, goal: String, sessionsPerWeek: Int, minutes: Int, preset: Catalog.GymPreset) {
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

    func syncNow() async {
        guard account != nil, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let report = try await sync.sync()
            message = report.applied > 0 ? "Received \(report.applied) update\(report.applied == 1 ? "" : "s") from your assistant" : nil
        } catch {
            message = "Sync failed: \(error.localizedDescription)"
        }
        reload()
    }

    func handle(url: URL) {
        do {
            let items = ImportLink.items(try ImportLink.decode(url))
            try InboxApplier().apply(items, source: "import", to: db)
            message = "Imported from your assistant"
            reload()
            Task { await syncNow() }
        } catch {
            message = "That link couldn't be imported."
        }
    }

    // MARK: Workouts

    func gymFor(session: SessionPlan) -> Gym? {
        if let id = session.gym_id, let g = gyms.first(where: { $0.id == id }) { return g }
        if let date = session.date, let id = gymSettings?.by_day[LocalCalendar(timeZone: .current).weekdayKey(date)],
           let g = gyms.first(where: { $0.id == id }) { return g }
        return gyms.first { $0.id == gymSettings?.default_gym_id } ?? gyms.first
    }

    func start(plan: PlanRecord, session: SessionPlan, gym: Gym?) {
        do { activeWorkout = try workouts.draft(plan: plan, session: session, gym: gym) }
        catch { message = "Couldn't start: \(error.localizedDescription)" }
    }

    func startEmpty(gym: Gym?) { activeWorkout = workouts.emptyDraft(gym: gym) }

    func addExercise(_ id: String) {
        guard var w = activeWorkout, let item = try? workouts.item(for: id, group: (w.items.map(\.group).max() ?? -1) + 1) else { return }
        w.items.append(item)
        activeWorkout = w
    }

    func finishWorkout(rpe: Double?) {
        guard let w = activeWorkout else { return }
        do {
            if w.doneSetCount > 0 { try workouts.finish(w, sessionRpe: rpe) }
            activeWorkout = nil
            reload()
            Task { await syncNow() }
        } catch {
            message = "Couldn't save the workout: \(error.localizedDescription)"
        }
    }

    func discardWorkout() { activeWorkout = nil }

    private func persistWorkout() {
        if let w = activeWorkout { try? db.setSetting(.activeWorkout, w) }
        else { try? db.writer.write { try $0.execute(sql: "DELETE FROM setting WHERE key = 'active_workout'") } }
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
