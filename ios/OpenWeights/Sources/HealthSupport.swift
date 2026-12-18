import Foundation
import GRDB
import HealthKit
import OpenWeightsKit

// Apple Health (#13). The rules (what matches, what comes in, what goes out) live in
// OpenWeightsKit's HealthSync; this reads and writes HealthKit and keeps the screens told.

/// What the Apple Health screens show.
struct HealthUI: Equatable {
    var settings = HealthSettings()
    var reading = false
    /// While a long read runs: how far back it has got (newest first).
    var readBackTo: Date?
    /// Asked for while a read was running: done right after it.
    var rerun: Rerun?
    enum Rerun: Equatable { case workouts, everything }
    var lastRead: Date?
    var failed = false
    /// The first read brought nothing: read access is probably off (apps can't see it).
    var nothingCameIn = false
    /// iOS doesn't let OpenWeights save workouts.
    var saveDenied = false
    /// Shown once, after the first read.
    var firstRead: FirstRead?

    struct FirstRead: Equatable, Identifiable {
        var id: Int { 0 }
        var timed: Int
        var saved: Int
        var available: [String: Int]
    }
}

/// HealthKit calls. Everything the app reads or saves goes through here.
enum HealthBridge {
    static let store = HKHealthStore()
    static var available: Bool { HKHealthStore.isHealthDataAvailable() }

    static let quantityReads: [(type: String, id: HKQuantityTypeIdentifier, unit: HKUnit, average: Bool)] = [
        ("weight_kg", .bodyMass, .gramUnit(with: .kilo), false),
        ("body_fat_pct", .bodyFatPercentage, .percent(), false),
        ("resting_hr", .restingHeartRate, .count().unitDivided(by: .minute()), true),
        ("hrv_ms", .heartRateVariabilitySDNN, .secondUnit(with: .milli), true),
        ("vo2max", .vo2Max, HKUnit(from: "ml/kg*min"), false),
    ]
    static let distances: [HKQuantityTypeIdentifier] = [.distanceWalkingRunning, .distanceCycling, .distanceSwimming, .distanceRowing]

    static var readTypes: Set<HKObjectType> {
        var s: Set<HKObjectType> = [HKObjectType.workoutType(), HKCategoryType(.sleepAnalysis), HKQuantityType(.heartRate),
                                    HKQuantityType(.activeEnergyBurned)]
        for q in quantityReads { s.insert(HKQuantityType(q.id)) }
        return s
    }
    static var shareTypes: Set<HKSampleType> {
        Set([HKObjectType.workoutType(), HKQuantityType(.activeEnergyBurned)] + distances.map { HKQuantityType($0) })
    }

    static func requestAccess() async throws {
        try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    /// Something in `readTypes` or `shareTypes` that iOS hasn't asked about yet (calories, added
    /// after the user connected).
    static func needsAsking() async -> Bool {
        (try? await store.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes)) == .shouldRequest
    }

    static var maySaveWorkouts: Bool { store.authorizationStatus(for: .workoutType()) == .sharingAuthorized }

    // MARK: Reading

    /// The first workout, weight or body fat in Health: where a full read starts.
    static func earliest(workoutsOnly: Bool) async -> Date? {
        var types: [HKSampleType] = [.workoutType()]
        if !workoutsOnly { types += [HKQuantityType(.bodyMass), HKQuantityType(.bodyFatPercentage)] }
        var first: Date?
        for t in types {
            let q = HKSampleQueryDescriptor(predicates: [.sample(type: t)], sortDescriptors: [SortDescriptor(\.startDate, order: .forward)], limit: 1)
            if let d = try? await q.result(for: store).first?.startDate { first = min(first ?? d, d) }
        }
        return first
    }

    /// Samples that start in [from, to).
    static func window(_ from: Date, _ to: Date) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
    }

    /// Workouts that start in [from, to), other apps' only.
    static func workouts(from: Date, to: Date) async throws -> [HealthWorkout] {
        let query = HKSampleQueryDescriptor(predicates: [.workout(window(from, to))], sortDescriptors: [SortDescriptor(\.startDate)])
        let mine = Bundle.main.bundleIdentifier ?? ""
        return try await query.result(for: store).compactMap { w in
            guard w.startDate >= from, w.startDate < to, w.sourceRevision.source.bundleIdentifier != mine else { return nil }
            let (modality, name) = kind(w.workoutActivityType)
            let bpm = HKUnit.count().unitDivided(by: .minute())
            let hr = w.statistics(for: HKQuantityType(.heartRate))
            let meters = distances.compactMap { w.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter()) }.reduce(0, +)
            let climb = (w.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter())
            return HealthWorkout(id: w.uuid.uuidString, start: w.startDate, end: w.endDate, modality: modality, name: name,
                                 sourceName: sourceName(w.sourceRevision), indoor: w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool,
                                 distanceM: meters > 0 ? meters : nil,
                                 avgHr: hr?.averageQuantity()?.doubleValue(for: bpm), maxHr: hr?.maximumQuantity()?.doubleValue(for: bpm),
                                 elevationGainM: climb,
                                 activeKcal: w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()))
        }
    }

    /// "Apple Watch" for workouts the watch recorded, else the app's name ("Fitbod").
    static func sourceName(_ r: HKSourceRevision) -> String {
        if r.productType?.hasPrefix("Watch") == true { return "Apple Watch" }
        return r.source.name
    }

    /// OpenWeights' modality and the workout's name; nil modality = strength training.
    static func kind(_ t: HKWorkoutActivityType) -> (String?, String) {
        switch t {
        case .running: ("run", "Run")
        case .walking: ("walk", "Walk")
        case .hiking: ("hike", "Hike")
        case .cycling: ("bike", "Ride")
        case .rowing: ("row", "Row")
        case .swimming: ("swim", "Swim")
        case .elliptical: ("elliptical", "Elliptical")
        case .stairClimbing, .stairs, .stepTraining: ("stair", "Stairs")
        case .jumpRope: ("jump_rope", "Jump rope")
        case .climbing: ("climb", "Climbing")
        case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining: (nil, "Strength training")
        case .yoga: ("other", "Yoga")
        case .flexibility: ("other", "Stretching")
        case .pilates: ("other", "Pilates")
        case .highIntensityIntervalTraining: ("other", "HIIT")
        case .mixedCardio: ("other", "Cardio")
        case .crossCountrySkiing: ("other", "Cross-country skiing")
        case .downhillSkiing, .snowboarding: ("other", "Snow sports")
        case .soccer, .basketball, .tennis, .pickleball, .badminton, .volleyball: ("other", "Sport")
        case .socialDance, .cardioDance: ("other", "Dance")
        default: ("other", "Workout")
        }
    }

    /// One value per day for the days in [from, to) (both local midnights): the day's average
    /// (resting HR, HRV) or its last reading. Resting HR, HRV, sleep and VO₂ max only from `recentSince`.
    static func samples(from: Date, to: Date, recentSince: Date, calendar: LocalCalendar) async throws -> [HealthSample] {
        var out: [HealthSample] = []
        for q in quantityReads {
            let allHistory = q.type == "weight_kg" || q.type == "body_fat_pct"
            let start = allHistory ? from : max(from, recentSince)
            guard start < to else { continue }
            let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(q.id), predicate: window(start, to))],
                                                sortDescriptors: [SortDescriptor(\.startDate)])
            let rows = try await query.result(for: store)
            var byDay: [String: [Double]] = [:]
            for r in rows where r.startDate >= start && r.startDate < to {
                byDay[calendar.day(r.startDate), default: []].append(r.quantity.doubleValue(for: q.unit))
            }
            for (day, values) in byDay {
                var v = q.average ? values.reduce(0, +) / Double(values.count) : values.last!
                if q.type == "body_fat_pct" { v *= 100 }
                out.append(HealthSample(type: q.type, date: day, value: (v * 10).rounded() / 10))
            }
        }
        if to > recentSince { out += try await sleep(from: max(from, recentSince), to: to, calendar: calendar) }
        return out
    }

    /// Hours asleep per night, on the day you woke up. A night belongs to the day of its
    /// samples' start + 12 h, so a read of whole days never splits one. Overlapping records
    /// (a watch and a sleep app) are merged, not added up.
    static func sleep(from: Date, to: Date, calendar: LocalCalendar) async throws -> [HealthSample] {
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue]
        let half: TimeInterval = 12 * 3600
        let (a, b) = (from.addingTimeInterval(-half), to.addingTimeInterval(-half))
        let query = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: window(a, b))],
                                            sortDescriptors: [SortDescriptor(\.startDate)])
        var nights: [String: [(Date, Date)]] = [:]
        for s in try await query.result(for: store) where asleep.contains(s.value) && s.startDate >= a && s.startDate < b {
            nights[calendar.day(s.startDate.addingTimeInterval(half)), default: []].append((s.startDate, s.endDate))
        }
        return nights.map { day, spans in
            var merged: [(Date, Date)] = []
            for x in spans.sorted(by: { $0.0 < $1.0 }) {
                if let last = merged.last, x.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, x.1) } else { merged.append(x) }
            }
            let hours = merged.reduce(0) { $0 + $1.1.timeIntervalSince($1.0) } / 3600
            return HealthSample(type: "sleep_hours", date: day, value: (hours * 100).rounded() / 100)
        }
    }

    // MARK: Saving

    /// Saves a workout recorded here; returns the Health workout's id.
    static func save(_ w: HealthWorkoutToSave, kcal: Double?) async throws -> String {
        let config = HKWorkoutConfiguration()
        config.activityType = activity(w.modality)
        if let indoor = w.indoor { config.locationType = indoor ? .indoor : .outdoor }
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        try await builder.beginCollection(at: w.start)
        var samples: [HKSample] = []
        if let kcal, kcal > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned), quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal),
                                            start: w.start, end: w.end))
        }
        if let m = w.distanceM, let id = distanceType(w.modality) {
            samples.append(HKQuantitySample(type: HKQuantityType(id), quantity: HKQuantity(unit: .meter(), doubleValue: m), start: w.start, end: w.end))
        }
        if !samples.isEmpty { try await builder.addSamples(samples) }
        var meta: [String: Any] = [HKMetadataKeyExternalUUID: w.sessionId]
        if let name = w.name { meta[HKMetadataKeyWorkoutBrandName] = name }
        if let indoor = w.indoor { meta[HKMetadataKeyIndoorWorkout] = indoor }
        try await builder.addMetadata(meta)
        try await builder.endCollection(at: w.end)
        guard let saved = try await builder.finishWorkout() else { throw CocoaError(.fileWriteUnknown) }
        return saved.uuid.uuidString
    }

    static func activity(_ modality: String?) -> HKWorkoutActivityType {
        switch modality {
        case nil: .traditionalStrengthTraining
        case "stretch": .flexibility
        case "run": .running
        case "walk": .walking
        case "hike": .hiking
        case "bike": .cycling
        case "row": .rowing
        case "swim": .swimming
        case "elliptical": .elliptical
        case "stair": .stairClimbing
        case "jump_rope": .jumpRope
        case "climb": .climbing
        case "ski_erg": .crossCountrySkiing
        default: .mixedCardio
        }
    }

    static func distanceType(_ modality: String?) -> HKQuantityTypeIdentifier? {
        switch modality {
        case "run", "walk", "hike": .distanceWalkingRunning
        case "bike": .distanceCycling
        case "swim": .distanceSwimming
        case "row": .distanceRowing
        default: nil
        }
    }

    /// Removes workouts OpenWeights saved (Health only lets an app delete its own).
    static func delete(_ ids: [String]) async {
        let uuids = ids.compactMap(UUID.init(uuidString:))
        guard !uuids.isEmpty else { return }
        let query = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForObjects(with: Set(uuids)))], sortDescriptors: [])
        guard let found = try? await query.result(for: store), !found.isEmpty else { return }
        try? await store.delete(found)
    }
}

extension AppModel {
    static let healthReadEvery: TimeInterval = 15 * 60

    var healthAvailable: Bool { HealthBridge.available }

    func loadHealthSettings() {
        health.settings = (try? db.setting(.health, as: HealthSettings.self)) ?? HealthSettings()
        let state = try? db.setting(.healthRead, as: HealthReadState.self)
        health.lastRead = state?.workoutsReadAt
        if health.settings.connected { health.saveDenied = health.settings.saveWorkouts && !HealthBridge.maySaveWorkouts }
    }

    func setHealthSettings(_ s: HealthSettings) {
        health.settings = s
        try? db.setSetting(.health, s)
    }

    /// Shows iOS's permission sheet, then reads everything (onboarding reads once setup is done).
    func connectHealth(read: Bool = true) async {
        guard HealthBridge.available else { return }
        do {
            try await HealthBridge.requestAccess()
        } catch {
            message = "Couldn't connect Apple Health: \(error.localizedDescription)"
            return
        }
        var s = health.settings
        s.connected = true
        setHealthSettings(s)
        if read { await readHealth(force: true, full: true) }
    }

    /// Days of Health read per batch on a full read: each batch is a short read and a short
    /// write, then a pause, so the app stays usable however long the history is.
    static let healthBatchDays = 60

    /// Reads what's new in Health (everything with `full`; only workouts with `workoutsOnly`),
    /// then saves workouts done here. A read asked for while one runs is done right after it.
    func readHealth(force: Bool = false, full: Bool = false, workoutsOnly: Bool = false) async {
        guard HealthBridge.available, health.settings.connected else { return }
        if health.reading {
            if full { health.rerun = workoutsOnly && health.rerun != .everything ? .workouts : .everything }
            return
        }
        var state = (try? db.setting(.healthRead, as: HealthReadState.self)) ?? HealthReadState()
        let now = Date.now
        // Calories joined what's read after this user connected: iOS asks once, then every
        // workout is read again for them.
        let calories = state.caloriesReadAt == nil && state.workoutsReadAt != nil
        if !force, !calories, let last = state.workoutsReadAt, now.timeIntervalSince(last) < Self.healthReadEvery { return }
        if calories, await HealthBridge.needsAsking() { try? await HealthBridge.requestAccess() }
        health.reading = true
        let first = state.workoutsReadAt == nil
        // Body data never read in full (a read cut short): this read does everything. The
        // calories read needs workouts only.
        let workoutsOnly = (workoutsOnly || (calories && !full)) && state.metricsReadAt != nil
        let full = full || calories || state.metricsReadAt == nil
        let recent = now.addingTimeInterval(-Double(HealthSync.recentDays) * 86_400)
        let cal = calendar
        let midnight = { (d: Date) in cal.date(cal.day(d)) ?? d }
        var total = HealthSync.ReadResult()
        var sawData = false
        do {
            if full || first {
                // Newest first, so this year's data is in before the old years are read.
                let earliest = await HealthBridge.earliest(workoutsOnly: workoutsOnly) ?? now
                var end = now
                while end > earliest {
                    let start = max(midnight(earliest), cal.date(cal.adding(days: -Self.healthBatchDays, to: cal.day(end))) ?? earliest)
                    let batch = try await readHealthBatch(from: start, to: end, workoutsOnly: workoutsOnly, recent: recent)
                    total.add(batch.result)
                    sawData = sawData || batch.sawData
                    health.readBackTo = start
                    end = start
                    try await Task.sleep(for: .milliseconds(120))
                }
            } else {
                let start = midnight(min(state.workoutsReadAt ?? now, state.metricsReadAt ?? now).addingTimeInterval(-3 * 86_400))
                let batch = try await readHealthBatch(from: start, to: now, workoutsOnly: false, recent: recent)
                total.add(batch.result)
                sawData = batch.sawData
            }
            state.workoutsReadAt = now
            if full || first { state.caloriesReadAt = now }
            if !workoutsOnly { state.metricsReadAt = now }
            try? await db.writer.write { [state] in try AppDatabase.set($0, .healthRead, state) }
            health.lastRead = now
            health.failed = false
            if first { health.nothingCameIn = !sawData } else if sawData { health.nothingCameIn = false }
        } catch is CancellationError {
        } catch {
            health.failed = true
        }
        health.readBackTo = nil
        let saved = await saveWorkoutsToHealth()
        health.reading = false
        if first && !health.settings.firstReadShown && !health.nothingCameIn && !health.failed {
            health.firstRead = .init(timed: total.timed, saved: saved, available: total.available)
        }
        reload()
        if total.added > 0 { await celebrateHistory() }
        if total.timed + total.added + total.removed > 0 || sawData { await syncNow() }
        if let again = health.rerun {
            health.rerun = nil
            await readHealth(force: true, full: true, workoutsOnly: again == .workouts)
        }
    }

    /// One batch: read Health for [from, to), then one short write.
    private func readHealthBatch(from: Date, to: Date, workoutsOnly: Bool, recent: Date) async throws
        -> (result: HealthSync.ReadResult, sawData: Bool) {
        let cal = calendar
        let workouts = try await HealthBridge.workouts(from: from, to: to)
        let samples = workoutsOnly ? [] : try await HealthBridge.samples(from: from, to: to, recentSince: recent, calendar: cal)
        let settings = health.settings
        let tz = cal.timeZone
        let result = try await db.writer.write { db in
            let r = try HealthSync.apply(workouts, window: DateInterval(start: from, end: to), settings: settings, db, timeZone: tz)
            try HealthSync.apply(samples, db)
            return r
        }
        return (result, !workouts.isEmpty || !samples.isEmpty)
    }

    /// Removes copies of deleted or edited workouts from Health, then saves the ones not there
    /// yet. Returns how many were saved.
    @discardableResult
    func saveWorkoutsToHealth() async -> Int {
        guard HealthBridge.available, health.settings.connected else { return 0 }
        let remove = (try? await db.writer.write { try HealthSync.reconcile($0, now: .now) }) ?? []
        if !remove.isEmpty { await HealthBridge.delete(remove) }
        guard health.settings.saveWorkouts else { return 0 }
        guard HealthBridge.maySaveWorkouts else { health.saveDenied = true; return 0 }
        health.saveDenied = false
        let pending = (try? await db.writer.read { try HealthSync.toSave($0) }) ?? []
        var saved = 0
        for w in pending {
            // The app's own estimate (a measured number is already in Health, from the Watch).
            let kcal = try? await db.writer.read { try Calories.estimate(sessionId: w.sessionId, $0).flatMap { $0.estimated ? $0.estimatedTotal : nil } }
            guard let id = try? await HealthBridge.save(w, kcal: kcal ?? nil) else { continue }
            try? await db.writer.write { try HealthSync.markSaved(w.sessionId, healthId: id, $0) }
            saved += 1
        }
        return saved
    }

    /// Off: its workouts leave History. On: all of Health's workouts are read again.
    func setHealthKind(_ modality: String, on: Bool) {
        var s = health.settings
        s.kinds[modality] = on
        setHealthSettings(s)
        Task {
            if on {
                await readHealth(force: true, full: true, workoutsOnly: true)
            } else {
                try? await db.writer.write { [s] db in
                    var copy = s
                    try HealthSync.setKind(modality, on: false, settings: &copy, db)
                }
                reload()
                await syncNow()
            }
        }
    }

    func setSaveWorkouts(_ on: Bool) {
        var s = health.settings
        s.saveWorkouts = on
        setHealthSettings(s)
        if on { Task { await saveWorkoutsToHealth() } } else { health.saveDenied = false }
    }

    func closeFirstRead() {
        health.firstRead = nil
        var s = health.settings
        s.firstReadShown = true
        setHealthSettings(s)
    }
}
