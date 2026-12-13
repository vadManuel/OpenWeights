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
        var s: Set<HKObjectType> = [HKObjectType.workoutType(), HKCategoryType(.sleepAnalysis), HKQuantityType(.heartRate)]
        for q in quantityReads { s.insert(HKQuantityType(q.id)) }
        return s
    }
    static var shareTypes: Set<HKSampleType> {
        Set([HKObjectType.workoutType(), HKQuantityType(.activeEnergyBurned)] + distances.map { HKQuantityType($0) })
    }

    static func requestAccess() async throws {
        try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
    }

    static var maySaveWorkouts: Bool { store.authorizationStatus(for: .workoutType()) == .sharingAuthorized }

    // MARK: Reading

    static func workouts(since: Date?) async throws -> [HealthWorkout] {
        let predicate = since.map { HKQuery.predicateForSamples(withStart: $0, end: nil) }
        let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [SortDescriptor(\.startDate)])
        let mine = Bundle.main.bundleIdentifier ?? ""
        return try await query.result(for: store).compactMap { w in
            guard w.sourceRevision.source.bundleIdentifier != mine else { return nil }
            let (modality, name) = kind(w.workoutActivityType)
            let bpm = HKUnit.count().unitDivided(by: .minute())
            let hr = w.statistics(for: HKQuantityType(.heartRate))
            let meters = distances.compactMap { w.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter()) }.reduce(0, +)
            let climb = (w.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter())
            return HealthWorkout(id: w.uuid.uuidString, start: w.startDate, end: w.endDate, modality: modality, name: name,
                                 sourceName: sourceName(w.sourceRevision), indoor: w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool,
                                 distanceM: meters > 0 ? meters : nil,
                                 avgHr: hr?.averageQuantity()?.doubleValue(for: bpm), maxHr: hr?.maximumQuantity()?.doubleValue(for: bpm),
                                 elevationGainM: climb)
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

    /// One value per day: the day's average (resting HR, HRV) or its last reading.
    static func samples(since: Date?, recentSince: Date, calendar: LocalCalendar) async throws -> [HealthSample] {
        var out: [HealthSample] = []
        for q in quantityReads {
            let start = q.type == "weight_kg" || q.type == "body_fat_pct" ? since : max(since ?? recentSince, recentSince)
            let predicate = start.map { HKQuery.predicateForSamples(withStart: $0, end: nil) }
            let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: HKQuantityType(q.id), predicate: predicate)],
                                                sortDescriptors: [SortDescriptor(\.startDate)])
            let rows = try await query.result(for: store)
            var byDay: [String: [Double]] = [:]
            for r in rows { byDay[calendar.day(r.startDate), default: []].append(r.quantity.doubleValue(for: q.unit)) }
            for (day, values) in byDay {
                var v = q.average ? values.reduce(0, +) / Double(values.count) : values.last!
                if q.type == "body_fat_pct" { v *= 100 }
                out.append(HealthSample(type: q.type, date: day, value: (v * 10).rounded() / 10))
            }
        }
        out += try await sleep(since: max(since ?? recentSince, recentSince), calendar: calendar)
        return out
    }

    /// Hours asleep per night, on the day you woke up. Overlapping records (a watch and a
    /// sleep app) are merged, not added up.
    static func sleep(since: Date, calendar: LocalCalendar) async throws -> [HealthSample] {
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue]
        let query = HKSampleQueryDescriptor(predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                                                         predicate: HKQuery.predicateForSamples(withStart: since, end: nil))],
                                            sortDescriptors: [SortDescriptor(\.startDate)])
        let spans = try await query.result(for: store).filter { asleep.contains($0.value) }.map { ($0.startDate, $0.endDate) }
        var merged: [(Date, Date)] = []
        for s in spans.sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, s.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, s.1) } else { merged.append(s) }
        }
        var byDay: [String: Double] = [:]
        for (a, b) in merged { byDay[calendar.day(b), default: 0] += b.timeIntervalSince(a) / 3600 }
        return byDay.map { HealthSample(type: "sleep_hours", date: $0.key, value: ($0.value * 100).rounded() / 100) }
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

    /// Reads what's new in Health (everything with `full`), then saves workouts done here.
    func readHealth(force: Bool = false, full: Bool = false) async {
        guard HealthBridge.available, health.settings.connected, !health.reading else { return }
        var state = (try? db.setting(.healthRead, as: HealthReadState.self)) ?? HealthReadState()
        let now = Date.now
        if !force, let last = state.workoutsReadAt, now.timeIntervalSince(last) < Self.healthReadEvery { return }
        health.reading = true
        defer { health.reading = false }
        let first = state.workoutsReadAt == nil
        let workoutsSince = full || first ? nil : state.workoutsReadAt!.addingTimeInterval(-3 * 86_400)
        let metricsSince = state.metricsReadAt?.addingTimeInterval(-3 * 86_400)
        let recent = now.addingTimeInterval(-Double(HealthSync.recentDays) * 86_400)
        do {
            let workouts = try await HealthBridge.workouts(since: workoutsSince)
            let samples = try await HealthBridge.samples(since: metricsSince, recentSince: recent, calendar: calendar)
            let settings = health.settings
            let tz = calendar.timeZone
            let result = try await db.writer.write { db in
                let r = try HealthSync.apply(workouts, window: workoutsSince.map { DateInterval(start: $0, end: now) },
                                             settings: settings, db, timeZone: tz)
                try HealthSync.apply(samples, db)
                return r
            }
            state.workoutsReadAt = now
            state.metricsReadAt = now
            try? db.setSetting(.healthRead, state)
            health.lastRead = now
            health.failed = false
            if first { health.nothingCameIn = workouts.isEmpty && samples.isEmpty }
            else if !workouts.isEmpty || !samples.isEmpty { health.nothingCameIn = false }
            let saved = await saveWorkoutsToHealth()
            if first && !health.settings.firstReadShown && !health.nothingCameIn {
                health.firstRead = .init(timed: result.timed, saved: saved, available: result.available)
            }
            reload()
            if result.timed + result.added + result.removed > 0 || !samples.isEmpty { await syncNow() }
        } catch {
            health.failed = true
        }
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
            let kcal = try? await db.writer.read { try Calories.estimate(sessionId: w.sessionId, $0)?.total }
            guard let id = try? await HealthBridge.save(w, kcal: kcal ?? nil) else { continue }
            try? await db.writer.write { try HealthSync.markSaved(w.sessionId, healthId: id, $0) }
            saved += 1
        }
        return saved
    }

    func setHealthKind(_ modality: String, on: Bool) {
        var s = health.settings
        try? db.writer.write { try HealthSync.setKind(modality, on: on, settings: &s, $0) }
        setHealthSettings(s)
        reload()
        if on { Task { await readHealth(force: true, full: true) } } else { Task { await syncNow() } }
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
