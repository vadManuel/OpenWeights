#if DEBUG
import OpenWeightsKit
import Foundation
import GRDB

/// Debug-only launch arguments for simulator checks:
///   -OpenWeightsNoPrompts YES       never ask for notification permission (simulator screenshots)
///   -OpenWeightsDemo YES            onboard with a demo profile and nine weeks of history
///   -OpenWeightsStartFirstPlan YES  open the first planned session at its gym
///   -OpenWeightsStartStretch hips   start a ready stretch routine (full-body, hips, shoulders, run, lower-back);
///                                   -OpenWeightsStretchAt N marks its first N stretches done
///   -OpenWeightsStretch YES         open Today's Stretch sheet
///   -OpenWeightsDemoPlan YES        put a sample plan (barbell, superset, rowing) in the inbox
///   -OpenWeightsDemoPlan cardio     …or a cardio-only one (rowing intervals + an easy run)
///   -OpenWeightsDemoPlan superset   …or one that starts with a superset
///   -OpenWeightsDemoPlan lower      …or one of each kind of equipment (Today's thumbnails)
///   -OpenWeightsDemoPlan cases      …or every kind of set: superset, weighted and assisted
///                                   bodyweight, leg press, cable each arm, trap/EZ/Smith bars, hold, intervals
///   -OpenWeightsDemoPlan tomorrow   …or a session tomorrow (Today on a rest day)
///   -OpenWeightsTab plan            open on a tab (plan, progress, you)
///   -OpenWeightsDemoPlan rounds     …or one with an optional warm-up and cool-down round
///   -OpenWeightsDemoPlan hold       …or one with reps-or-hold sets (tibialis raise, wrist curl) and a grip hold
///   -OpenWeightsDemoPlan climb      …or an elliptical at level 8, a row and a climb (resistance, routes)
///   -OpenWeightsDemoClimbs YES      three routes on the open workout's climb
///   -OpenWeightsDemoPlan treadmill  …or a 30-minute incline walk and a run by distance
///   -OpenWeightsDemoRest YES        start a 75 s rest period in the open workout
///   -OpenWeightsGuideSteps N        start guided mode and complete N steps
///   -OpenWeightsAddExercise YES     open Add exercise over the workout list (with -OpenWeightsList YES)
///   -OpenWeightsAdjust YES          open Adjust on the guided set screen
///   -OpenWeightsList YES            show the open workout as the list of all sets
///   -OpenWeightsNextInterval YES    tap Next interval once after the guide steps (Undo toast)
///   -OpenWeightsDemoGymChange YES   the assistant changes today's gym (toast with Undo; with -OpenWeightsTab you, Gyms)
///   -OpenWeightsPreview YES         open the next session's preview on Today
///   -OpenWeightsOpenMuscle YES      Progress opens on Legs
///   -OpenWeightsOpenGym YES         on Gyms, open the first gym
///   -OpenWeightsLeaveOut YES        on a lift's detail, leave its second-latest workout out
///   -OpenWeightsCelebrate big       the after-Save celebration (big, light, single, bests, many, rankup, quiet, history, kcal)
///   -OpenWeightsLongHistory YES     Apple Health runs every 3 days back to Sep 2012 (long History, chart axes)
extension AppModel {
    func seedHealthDemo(first: Bool) {
        var settings = health.settings
        settings.connected = true
        setHealthSettings(settings)
        let now = Date.now
        let day = { (n: Int) in self.calendar.adding(days: -n, to: self.today) }
        try? db.writer.write { db in
            let run = HealthWorkout(id: "demo-run", start: now.addingTimeInterval(-2 * 86_400 - 3600), end: now.addingTimeInterval(-2 * 86_400 - 3600 + 1920),
                                    modality: "run", name: "Run", sourceName: "Apple Watch", indoor: false, distanceM: 5150, avgHr: 152, maxHr: 171,
                                    elevationGainM: 38)
            try HealthSync.apply([run], window: nil, settings: settings, db, timeZone: self.calendar.timeZone)
            try HealthSync.apply([HealthSample(type: "weight_kg", date: day(3), value: 82.6), HealthSample(type: "body_fat_pct", date: day(10), value: 16),
                                  HealthSample(type: "resting_hr", date: day(0), value: 54), HealthSample(type: "hrv_ms", date: day(0), value: 61),
                                  HealthSample(type: "sleep_hours", date: day(0), value: 7.17), HealthSample(type: "vo2max", date: day(7), value: 44.1)], db)
        }
        try? db.setSetting(.healthRead, HealthReadState(workoutsReadAt: now.addingTimeInterval(-120), metricsReadAt: now.addingTimeInterval(-120)))
        loadHealthSettings()
        reload()
        if first { health.firstRead = .init(timed: 144, saved: 9, available: ["run": 3, "bike": 1, "walk": 19]) }
        // -OpenWeightsHealthDemo reading: a long first read under way.
        if UserDefaults.standard.string(forKey: "OpenWeightsHealthDemo") == "reading" {
            health.reading = true
            health.readBackTo = calendar.date("2024-03-01")
        }
    }

    func seedLongHistory() {
        guard ((try? db.writer.read { try WorkoutSession.filter(Column("source") == "healthkit").fetchCount($0) }) ?? 0) < 500 else { return }
        var settings = health.settings
        settings.connected = true
        setHealthSettings(settings)
        let start = calendar.date("2012-09-03")!, end = Date.now.addingTimeInterval(-86_400 * 3)
        var runs: [HealthWorkout] = [], t = start, i = 0
        while t < end {
            let minutes = 25.0 + Double(i % 7) * 3, pace = 330.0 - Double(i % 11) * 4 // s per km
            runs.append(HealthWorkout(id: "long-\(i)", start: t.addingTimeInterval(7 * 3600), end: t.addingTimeInterval(7 * 3600 + minutes * 60),
                                      modality: "run", name: "Run", sourceName: "Apple Watch", indoor: false, distanceM: minutes * 60 / pace * 1000))
            t = t.addingTimeInterval(3 * 86_400); i += 1
        }
        try? db.writer.write { try HealthSync.apply(runs, window: nil, settings: settings, $0, timeZone: self.calendar.timeZone) }
        reload()
    }

    func applyDebugLaunchArguments() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "OpenWeightsDemo"), !onboarded { seedDemo() }
        if defaults.bool(forKey: "OpenWeightsLongHistory"), onboarded { seedLongHistory() }
        // -OpenWeightsDemoProgram YES: an 8-week program that starts today, with workouts
        // logged earlier this week (the Plan tab's done and remaining days).
        if defaults.bool(forKey: "OpenWeightsDemoProgram"), onboarded, activeProgram == nil { seedDemoProgram() }
                // -OpenWeightsProgressHistory YES: Progress opens on History.
        if defaults.bool(forKey: "OpenWeightsProgressHistory") { progressView = .history }
                // -OpenWeightsOpenURL openweights://start: as if a widget link was tapped.
        if let link = defaults.string(forKey: "OpenWeightsOpenURL").flatMap(URL.init(string:)), activeWorkout == nil { handle(url: link) }
                // -OpenWeightsTab plan|progress|you: open on a tab (screenshots).
        if let t = defaults.string(forKey: "OpenWeightsTab").flatMap(AppTab.init(rawValue:)) { tab = t }
        if let kind = defaults.string(forKey: "OpenWeightsDemoPlan"), onboarded, inbox.isEmpty { seedDemoPlan(kind: kind) }
        // -OpenWeightsStartStretch hips [-OpenWeightsStretchAt 2]: a ready routine, its first stretches done.
        if let ref = defaults.string(forKey: "OpenWeightsStartStretch"), activeWorkout == nil,
           let r = Stretching.routines.first(where: { $0.ref == "stretch-\(ref)" }) {
            startStretch(r)
            let at = defaults.integer(forKey: "OpenWeightsStretchAt")
            if at > 0, var w = activeWorkout {
                for k in 0..<min(at, w.items.count) { for j in w.items[k].sets.indices { w.items[k].sets[j].done = true; w.items[k].sets[j].fillFromTarget() } }
                activeWorkout = w
            }
        }
        if defaults.bool(forKey: "OpenWeightsStartFirstPlan"), activeWorkout == nil,
           let plan = inbox.first, let session = plan.workoutPlan?.sessions.first {
            start(plan: plan, session: session, gym: gymFor(session: session))
            if defaults.bool(forKey: "OpenWeightsDemoRest"), var w = activeWorkout, !w.items.isEmpty {
                w.items[0].sets[0].done = true
                w.items[0].sets[0].rpe = 8
                activeWorkout = w
                setDone(item: 0, set: 0) // the real rest rule
            }
        }
        if defaults.bool(forKey: "OpenWeightsSwap"), activeWorkout != nil { showingList = true }
        // -OpenWeightsHealthDemo connected|first: Apple Health connected, with a run and body values
        // read (the simulator can't tap iOS's permission sheet). "first" also shows the first-read sheet.
        if let mode = defaults.string(forKey: "OpenWeightsHealthDemo"), onboarded { seedHealthDemo(first: mode == "first") }
        // -OpenWeightsDemoManage YES: something in Recently deleted, and an injury (screenshots).
        if defaults.bool(forKey: "OpenWeightsDemoManage"), trash.isEmpty, let s = history.first {
            try? db.writer.write { db in
                try WorkoutTrash.delete(s.id, by: "assistant", db, now: .now)
                try ConstraintRecord(kind: "injury", description: "Sore left shoulder", muscles: ["front_delts"], severity: "mild", since: "2026-12-02").insert(db)
            }
            reload()
        }
        // -OpenWeightsGuideSteps N: start guided mode and complete N steps (screenshots).
        let steps = defaults.integer(forKey: "OpenWeightsGuideSteps")
        if steps > 0, var w = activeWorkout, w.guide == nil {
            intro = nil // straight to the step (the opening words would cover it)
            _ = w.startGuide(now: .now)
            for _ in 0..<steps {
                if [.rest, .ready, .interval].contains(w.guide?.phase) { _ = w.skipClock(now: .now) } else { _ = w.completeStep(now: .now) }
            }
            activeWorkout = w
            GuideActivity.update(w, units: units) // the Live Activity, for Dynamic Island checks
        }
        // -OpenWeightsDemoClimbs YES: a few routes on the open workout's climb.
        if defaults.bool(forKey: "OpenWeightsDemoClimbs"), let k = activeWorkout?.cardio.firstIndex(where: { $0.modality == "climb" }) {
            let g = ClimbingGrades.standard
            var list = [g.climb(.boulder, grade: "V4"), g.climb(.boulder, grade: "V5"), g.climb(.rope, grade: "5.10c")]
            list[0].tries = 5; list[0].sent = 2; list[1].tries = 6; list[2].tries = 3; list[2].sent = 1
            activeWorkout?.cardio[k].climbs = list
        }
        // -OpenWeightsNextInterval YES: tap Next interval once (the Undo toast).
        if defaults.bool(forKey: "OpenWeightsNextInterval") { nextInterval() }
        // -OpenWeightsDemoBody YES: sex, birth year, height, weight and tape measurements (calories).
        if defaults.bool(forKey: "OpenWeightsDemoBody"), profile.height_cm == nil {
            setProfile { $0.sex = "male"; $0.birth_year = 1994; $0.height_cm = 178 }
            try? db.saveWeight(kg: 82, on: calendar.adding(days: -2, to: today))
            try? db.saveMeasurements(neckCm: 39, waistCm: 88, hipsCm: nil, on: calendar.adding(days: -9, to: today))
            try? db.saveSkinfolds(["chest_mm": 10, "abdomen_mm": 20, "thigh_mm": 15], on: calendar.adding(days: -1, to: today))
            reload()
        }
        // -OpenWeightsDemoGymChange YES: the assistant adds a pull-up bar to today's gym (the toast and Undo).
        if defaults.bool(forKey: "OpenWeightsDemoGymChange"), let gym = todaysGym,
           let add = ["pull_up_bar", "landmine", "sled", "rings"].first(where: { !gym.items.contains($0) }),
           (try? db.undoableGymChange(gymId: gym.id)) == nil {
            var change = GymChange(); change.add_items = [add]; change.remove_items = gym.items.last.map { [$0] }
            try? InboxApplier().apply([.init(id: ULID.make(), kind: .gym(gymId: gym.id, created: false, change: change))], source: "debug", to: db)
            reload()
            if let c = try? db.gymChanges(since: .distantPast).last { announce(c) }
            if defaults.string(forKey: "OpenWeightsTab") == "you" { youPath = [.gyms] }
        }
        if defaults.bool(forKey: "OpenWeightsList"), activeWorkout != nil { showingList = true }
        if defaults.bool(forKey: "OpenWeightsMinimize"), activeWorkout != nil { workoutOpen = false }
        // -OpenWeightsCelebrate big|light|single|bests|backon: the after-Save celebration with made-up achievements.
        if let kind = defaults.string(forKey: "OpenWeightsCelebrate") { demoCelebration(kind) }
        if let url = connectorURL { print("OPENWEIGHTS_CONNECTOR_URL \(url.absoluteString)") }
    }

    /// Real award families from this history, at made-up tiers, so each weight can be checked.
    private func demoCelebration(_ kind: String) {
        let awards = standing().awards.filter { $0.group != .secret }
        func tier(_ metal: Award.Metal, skip: Set<String> = []) -> (award: Award, tier: Award.Tier)? {
            for a in awards where !skip.contains(a.id) { if let t = a.tiers.first(where: { $0.metal == metal }) { return (a, t) } }
            return nil
        }
        let bests = [Best(kind: .heaviest, subject: "barbell_back_squat", name: "Barbell Back Squat", value: 111, previous: 106.6, reps: 5),
                     Best(kind: .e1rm, subject: "barbell_bench_press", name: "Barbell Bench Press", value: 104, previous: 101, reps: 6, loadKg: 84),
                     Best(kind: .volume, subject: "", name: "", value: 8450, previous: 8120)]
        // A real workout with bests, so the bests row opens something.
        let withBests = history.first { standing().bests[$0.id]?.contains(where: \.headline) == true }?.id
        var list: [(award: Award, tier: Award.Tier)] = []
        var used = Set<String>()
        let metals: [Award.Metal] = switch kind {
        case "light": [.bronze, .silver, .bronze]
        case "single", "kcal": [.gold]
        case "bests": []
        case "many": [.bronze, .bronze, .silver, .bronze, .silver, .silver, .gold, .bronze, .silver, .gold, .platinum, .obsidian]
        case "rankup": [.bronze, .obsidian]
        case "backon": [.bronze]
        case "history": [.bronze, .silver, .gold]
        default: [.bronze, .silver, .gold, .platinum, .obsidian]
        }
        for m in metals { if let x = tier(m, skip: used) { list.append(x); used.insert(x.award.id) } }
        if kind == "rankup", let r = awards.first(where: { $0.id == "rank" }), let t = r.tiers.first(where: { $0.rank == .blue }) {
            list.append((r, t))
        }
        if kind == "quiet" { list = [] }
        // -OpenWeightsCelebrate kcal: the calorie award, gold, after the newest workout.
        if kind == "kcal", let a = awards.first(where: { $0.id == "kcal" }), let t = a.tiers.first(where: { $0.metal == .gold }) { list = [(a, t)] }
        let items = Achievement.ordered(bests: ["single", "quiet", "history"].contains(kind) ? [] : (kind == "bests" ? [bests[0]] : bests), awards: list)
        if kind == "history" {
            celebration = Celebration(kind: .history, workoutName: "", score: nil, change: nil, movers: [], achievements: items)
            return
        }
        let score: Double = ["rankup", "backon"].contains(kind) ? 1606 : kind == "quiet" ? 1609 : 1452
        let change: Double? = ["rankup", "backon"].contains(kind) ? 14 : kind == "quiet" ? nil : 16
        celebration = Celebration(workoutName: "Lower B", score: score, change: change, movers: ["Back squat"],
                                  rank: Score.Rank.at(score), regained: kind == "backon" ? .blue : nil,
                                  sessionId: kind == "kcal" ? history.first?.id : withBests, achievements: items)
    }

    private func seedDemoProgram() {
        let json = #"""
        {"program_id":"demo-program","program":{"based_on_snapshot_id":"demo","name":"Wedding Shape Plan","intent":"Get lean and athletic.","start_date":"TODAY",
         "split":"Full body A/B/C + 2 runs + climb","days":["mon","tue","wed","thu","fri","sat"],
         "templates":[
           {"ref":"A","name":"Strength A","estimated_minutes":55,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Back Squat","sets":[{"count":3,"reps":8,"intensity":{"rpe":7}}]}]}]},
           {"ref":"R1","name":"Endurance run","estimated_minutes":40,"blocks":[{"type":"cardio","modality":"run","indoor":true,"segments":[{"kind":"steady","duration_s":1800,"target":{"zone":2}}]}]},
           {"ref":"B","name":"Strength B","estimated_minutes":55,"blocks":[{"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Bench Press","sets":[{"count":3,"reps":8,"intensity":{"rpe":7}}]}]}]},
           {"ref":"R2","name":"Easy run","estimated_minutes":30,"blocks":[{"type":"cardio","modality":"run","indoor":true,"segments":[{"kind":"steady","duration_s":1200,"target":{"zone":2}}]}]},
           {"ref":"C","name":"Strength C","estimated_minutes":55,"blocks":[{"type":"straight","exercises":[{"exercise_id":"romanian_deadlift","name":"Romanian Deadlift","sets":[{"count":3,"reps":8,"intensity":{"rpe":7}}]}]}]},
           {"ref":"CL","name":"Bouldering","estimated_minutes":60,"blocks":[{"type":"cardio","modality":"climb","segments":[{"kind":"steady","duration_s":3600}]}]}],
         "rotation":["A","R1","B","R2","C","CL"],
         "weeks":[{"week":1,"phase":"accumulation","encouragement":["Squats felt strong on Monday. Same groove today: brace, sit, drive.","Easy miles count. Keep it conversational and enjoy the run.","Bench moved fast last week. Earn every rep and finish with one in the tank.","Short and easy. This run is recovery, not a test.","Four weeks in a row. Hinge clean today and your back will thank you.","Climb for fun tonight. Try the problem you skipped last time."]},{"week":2,"phase":"accumulation"},{"week":3,"phase":"accumulation"},{"week":4,"phase":"deload","volume_scale":0.6},
                  {"week":5,"phase":"intensification"},{"week":6,"phase":"intensification"},{"week":7,"phase":"intensification"},{"week":8,"phase":"deload","volume_scale":0.6}]}}
        """#.replacingOccurrences(of: "TODAY", with: today)
        guard let payload = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return }
        try? db.writer.write { db in
            try PlanRecord(id: "demo-program", kind: "program", source: "import", receivedAt: .now, status: "inbox", payload: payload).save(db)
        }
        try? programs.accept("demo-program")
        // Monday to Thursday this week, logged before the program began.
        let monday = calendar.weekStart(today)
        for (i, name) in ["Upper", "Run: easy", "Pull", "Run: easy (Thursday)"].enumerated() {
            let day = calendar.adding(days: i, to: monday)
            guard day < today, let date = calendar.date(day)?.addingTimeInterval(18 * 3600) else { continue }
            var w = workouts.emptyDraft(gym: todaysGym, now: date)
            w.name = name
            if i % 2 == 1 {
                // Runs are cardio: time and distance.
                var run = WorkoutDraft.CardioItem(modality: "run", indoor: true, plan: nil, minutes: 33)
                run.distance = i == 1 ? 2.0 : 1.2
                run.done = true
                w.cardio = [run]
            } else if var item = try? workouts.item(for: "barbell_bench_press", group: 0, gym: todaysGym) {
                item.sets = (0..<(i == 0 ? 6 : 5)).map { _ in
                    var s = item.sets[0]; s.id = UUID(); s.load = 185; s.reps = 8; s.done = true; return s
                }
                w.items = [item]
            }
            _ = try? workouts.finish(w, sessionRpe: 7, endedAt: date.addingTimeInterval(3000))
        }
        reload()
    }

    private func seedDemoPlan(kind: String) {
        let superset = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Supersets to save time.",
         "sessions":[{"ref":"A","name":"Upper Pairs","estimated_minutes":40,"encouragement":"Forty minutes, two pairs, no rush. Every round is a vote for the person you are training to be.","blocks":[
           {"type":"superset","rest_between_s":15,"exercises":[
             {"exercise_id":"incline_dumbbell_press","name":"Incline Dumbbell Press","rest_s":90,"sets":[{"count":3,"reps":[8,10],"intensity":{"rpe":8}}]},
             {"exercise_id":"chest_supported_row","name":"Chest-Supported Row","rest_s":90,"sets":[{"count":3,"reps":[8,10],"intensity":{"rpe":8}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Barbell Bench Press","sets":[{"count":2,"reps":5,"intensity":{"rpe":8}}]}]}]}]}}
        """#
        let rounds = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Hips felt tight last time: a short warm-up first.",
         "sessions":[{"ref":"A","name":"Lower + Mobility","estimated_minutes":55,"blocks":[
           {"type":"circuit","phase":"warmup","format":"rounds","rounds":2,"exercises":[
             {"exercise_id":"arm_circles","name":"Arm Circles","sets":[{"count":1,"time_s":30,"intensity":{}}]},
             {"exercise_id":"ankle_circles","name":"Ankle Circles","sets":[{"count":1,"time_s":30,"intensity":{}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Back Squat","sets":[{"count":3,"reps":5,"intensity":{"rpe":8}}]}]},
           {"type":"straight","phase":"cooldown","exercises":[{"exercise_id":"childs_pose","name":"Child's Pose","sets":[{"count":1,"time_s":45,"intensity":{}}]}]}]}]}}
        """#
        let hold = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Shins and forearms.",
         "sessions":[{"ref":"A","name":"Shins + Grip","estimated_minutes":25,"blocks":[
           {"type":"straight","exercises":[{"exercise_id":"tibialis_raise","name":"Tibialis Raise","rest_s":45,"sets":[
             {"count":1,"reps":15,"intensity":{"rpe":7}},{"count":2,"time_s":30,"intensity":{"rpe":7}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"seated_dumbbell_palms_down_wrist_curl","name":"Palms-Down Wrist Curl","rest_s":45,"sets":[
             {"count":3,"time_s":30,"intensity":{"load":10}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"dumbbell_grip_hold","name":"Dumbbell Grip Hold","sets":[{"count":2,"time_s":45,"intensity":{"load":50}}]}]}]}]}}
        """#
        let treadmill = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"An incline walk for the engine.",
         "sessions":[{"ref":"A","name":"Incline walk","estimated_minutes":45,"blocks":[
           {"type":"cardio","modality":"walk","indoor":true,"segments":[{"kind":"steady","duration_s":1800,"target":{"zone":2},"incline_pct":12}]},
           {"type":"cardio","modality":"run","progression":"auto","max_distance":3,"segments":[{"kind":"steady","distance":2}]}]}]}}
        """#
        // -OpenWeightsDemoPlan climb: an elliptical at a planned level, a row, and a climb.
        let climb = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Engine, then the wall.",
         "sessions":[{"ref":"A","name":"Engine + wall","estimated_minutes":110,"blocks":[
           {"type":"cardio","modality":"elliptical","resistance":8,"segments":[{"kind":"steady","duration_s":1200,"target":{"zone":2}}]},
           {"type":"cardio","modality":"row","indoor":true,"segments":[{"kind":"steady","duration_s":600,"target":{"zone":2}}]},
           {"type":"cardio","modality":"climb","segments":[{"kind":"steady","duration_s":5400}]}]}]}}
        """#
        // -OpenWeightsDemoPlan lower: one of each kind of equipment (the redesign's Today).
        let lower = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Lower body, heavy squats.",
         "sessions":[{"ref":"A","name":"Lower B","estimated_minutes":60,"intent":"Squats go up to 280. Deadlifts stay light: your back was tight on Tuesday.",
          "blocks":[
           {"type":"straight","exercises":[{"exercise_id":"barbell_back_squat","name":"Back Squat","rest_s":180,"sets":[{"count":4,"reps":5,"intensity":{"load":280}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"romanian_deadlift","name":"Romanian Deadlift","sets":[{"count":3,"reps":8,"intensity":{"load":185}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"lat_pulldown","name":"Lat Pulldown","sets":[{"count":3,"reps":10,"intensity":{"load":130}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"dumbbell_lunge","name":"Dumbbell Lunge","sets":[{"count":3,"reps":10,"intensity":{"load":40}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"kettlebell_swing","name":"Kettlebell Swing","sets":[{"count":3,"reps":15,"intensity":{"load":53}}]}]},
           {"type":"cardio","modality":"walk","indoor":true,"segments":[{"kind":"steady","duration_s":1800,"target":{"zone":2},"incline_pct":12}]}]}]}}
        """#
        // -OpenWeightsDemoPlan cases: every kind of set (the next design pass).
        let cases = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Every kind of set.",
         "sessions":[{"ref":"A","name":"Every set","estimated_minutes":90,"blocks":[
           {"type":"superset","rest_between_s":0,"exercises":[
             {"exercise_id":"barbell_bench_press","name":"Bench Press","rest_s":120,"sets":[{"count":3,"reps":8,"intensity":{"load":185}}]},
             {"exercise_id":"chest_supported_row","name":"Chest-Supported Row","rest_s":120,"sets":[{"count":3,"reps":10,"intensity":{"load":60}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"pull_up","name":"Pull-up","rest_s":120,"sets":[{"count":1,"reps":6,"intensity":{"load":25}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"assisted_pull_up_machine","name":"Assisted Pull-up","rest_s":90,"sets":[{"count":1,"reps":8,"intensity":{"rpe":8,"assisted":true,"load":40}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"leg_press","name":"Leg Press","rest_s":120,"sets":[{"count":1,"reps":10,"intensity":{"load":270}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"seated_cable_row","name":"Single-Arm Cable Row","per_side":true,"rest_s":60,"sets":[{"count":1,"reps":12,"intensity":{"load":35}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"bulgarian_split_squat","name":"Bulgarian Split Squat","rest_s":60,"sets":[{"count":1,"reps":8,"intensity":{"load":35}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"trap_bar_deadlift","name":"Trap Bar Deadlift","rest_s":60,"sets":[{"count":1,"reps":5,"intensity":{"load":325}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"ez_bar_curl","name":"EZ Bar Curl","rest_s":60,"sets":[{"count":1,"reps":10,"intensity":{"load":85}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"smith_machine_squat","name":"Smith Machine Squat","rest_s":60,"sets":[{"count":1,"reps":8,"intensity":{"load":145}}]}]},
           {"type":"straight","exercises":[{"exercise_id":"dumbbell_grip_hold","name":"Dumbbell Grip Hold","rest_s":60,"sets":[{"count":1,"time_s":45,"intensity":{"load":50}}]}]},
           {"type":"cardio","modality":"row","indoor":true,"segments":[
             {"kind":"warmup","duration_s":300,"target":{"zone":1}},
             {"kind":"repeat","times":4,"segments":[{"kind":"work","duration_s":60,"target":{"zone":4}},{"kind":"recover","duration_s":90,"target":{"zone":2}}]},
             {"kind":"cooldown","duration_s":300}]}]}]}}
        """#
        // -OpenWeightsDemoPlan tomorrow: the next session is tomorrow (Today on a rest day).
        let tomorrow = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Tomorrow.",
         "sessions":[{"ref":"A","name":"Upper A","date":"DATE","estimated_minutes":55,"blocks":[
           {"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Bench Press","sets":[{"count":4,"reps":5,"intensity":{"load":185}}]},
             {"exercise_id":"pull_up","name":"Pull-up","sets":[{"count":3,"reps":8,"intensity":{"rpe":8}}]}]}]}]}}
        """#.replacingOccurrences(of: "DATE", with: calendar.adding(days: 1, to: today))
        let cardioOnly = kind == "cardio"
        if kind == "cases" || kind == "tomorrow",
           let payload = try? JSONDecoder().decode(JSONValue.self, from: Data((kind == "cases" ? cases : tomorrow).utf8)) {
            try? db.writer.write { db in
                try PlanRecord(id: "demo-plan", kind: "plan", source: "import", receivedAt: .now, status: "inbox", payload: payload).save(db)
            }
            reload()
            return
        }
        if kind == "superset" || kind == "rounds" || kind == "hold" || kind == "treadmill" || kind == "lower" || kind == "climb",
           let payload = try? JSONDecoder().decode(JSONValue.self, from: Data(
               (kind == "rounds" ? rounds : kind == "hold" ? hold : kind == "treadmill" ? treadmill : kind == "lower" ? lower
                : kind == "climb" ? climb : superset).utf8)) {
            try? db.writer.write { db in
                try PlanRecord(id: "demo-plan", kind: "plan", source: "import", receivedAt: .now, status: "inbox", payload: payload).save(db)
            }
            reload()
            return
        }
        let cardio = #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Conditioning day.",
         "sessions":[{"ref":"A","name":"Engine","estimated_minutes":50,"blocks":[
           {"type":"cardio","modality":"row","indoor":true,"segments":[
             {"kind":"warmup","duration_s":300,"target":{"zone":1}},
             {"kind":"repeat","times":4,"segments":[{"kind":"work","duration_s":60,"target":{"zone":4}},{"kind":"recover","duration_s":90,"target":{"zone":2}}]},
             {"kind":"cooldown","duration_s":300}]},
           {"type":"cardio","modality":"run","indoor":false,"segments":[{"kind":"steady","duration_s":1500,"target":{"pace":"9:30/mi"}}]}]}]}}
        """#
        let json = cardioOnly ? cardio : #"""
        {"plan_id":"demo-plan","plan":{"based_on_snapshot_id":"demo","rationale":"Bench is trending up; rowing intervals to finish.",
         "sessions":[{"ref":"A","name":"Push + Row","estimated_minutes":60,"intent":"Top set should leave 2 reps in the tank.","encouragement":"Your bench is up 15 lb since October. Trust the work and own that top set.",
          "blocks":[
           {"type":"straight","exercises":[{"exercise_id":"barbell_bench_press","name":"Barbell Bench Press","rest_s":180,
             "sets":[{"count":1,"kind":"top","reps":5,"intensity":{"rpe":8}},{"count":2,"kind":"backoff","reps":5,"intensity":{"pct_of_top":0.9}}]}]},
           {"type":"superset","exercises":[
             {"exercise_id":"incline_dumbbell_press","name":"Incline Dumbbell Press","sets":[{"count":3,"reps":[8,10],"intensity":{"rpe":8}}]},
             {"exercise_id":"chest_supported_row","name":"Chest-Supported Row","sets":[{"count":3,"reps":[8,10],"intensity":{"rpe":8}}]}]},
           {"type":"cardio","modality":"row","indoor":true,"segments":[
             {"kind":"warmup","duration_s":300,"target":{"zone":1}},
             {"kind":"repeat","times":4,"segments":[{"kind":"work","duration_s":60,"target":{"zone":4}},{"kind":"recover","duration_s":90,"target":{"zone":2}}]},
             {"kind":"cooldown","duration_s":300}]}]}]}}
        """#
        guard let payload = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return }
        try? db.writer.write { db in
            try PlanRecord(id: "demo-plan", kind: "plan", source: "import", receivedAt: .now, status: "inbox", payload: payload).save(db)
        }
        reload()
    }

    private func seedDemo() {
        let lb = Units.kgPerLb
        do {
            try db.setSetting(.units, Units.imperial)
            var profile = Profile(experience: "intermediate")
            profile.birth_year = 1992
            try db.setSetting(.profile, profile)
            try db.setSetting(.goals, Goals(primary: "strength"))
            try db.setSetting(.schedule, SchedulePrefs(target_sessions_per_week: 4, session_minutes: 60))
            let home = Gym(name: "Home garage", items: ["barbell", "squat_rack", "incline_bench", "adjustable_dumbbells", "pull_up_bar", "resistance_bands", "kettlebells",
                                                 "leg_press", "cable_machine", "machines", "trap_bar", "ez_bar", "smith_machine"],
                           weights: AvailableWeights(dumbbells: .range(min: 5, max: 52.5, step: 2.5), barbell: 45, plates: [45, 45, 25, 10, 5, 2.5]))
            let cal = LocalCalendar(timeZone: .current)
            try db.writer.write { db in
                try home.insert(db)
                try ConstraintRecord(kind: "injury", description: "Left shoulder impingement; no overhead pressing",
                                     muscles: ["front_delts"], severity: "mild").insert(db)
                for week in 0..<9 {
                    let day = cal.adding(days: -2 - 7 * week, to: cal.day(.now))
                    let start = cal.date(day)!.addingTimeInterval(18 * 3600)
                    let s = WorkoutSession(startedAt: start, endedAt: start.addingTimeInterval(3600), localDate: day,
                                           name: "Upper A", gymId: home.id, sessionRpe: 8)
                    try s.insert(db)
                    for (i, (id, load, reps)) in [("incline_dumbbell_press", 45.0 + Double(week < 4 ? 5 : 0), 8),
                                                  ("barbell_bench_press", 185.0 - Double(week) * 5, 5),
                                                  ("chest_supported_row", 40.0, 10)].enumerated() {
                        let e = SessionExercise(sessionId: s.id, position: i, exerciseId: id)
                        try e.insert(db)
                        for j in 0..<3 {
                            try SetLog(sessionExerciseId: e.id, position: j, loadKg: load * lb, reps: reps, rpe: 8, completedAt: start).insert(db)
                        }
                    }
                }
            }
            try db.setSetting(.gymSettings, GymSettings(default_gym_id: home.id))
            reload()
        } catch {
            message = "Demo seed failed: \(error)"
        }
    }
}
#endif

/// Launch flags for simulator screenshots. Always false in Release.
enum DebugFlags {
    static func bool(_ key: String) -> Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: key)
        #else
        false
        #endif
    }

    static func string(_ key: String) -> String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: key)
        #else
        nil
        #endif
    }
}

#if DEBUG
import SwiftUI

/// -OpenWeightsWidgetGallery YES: the Program widget as the app saved it to the App Group,
/// and the sample, for simulator screenshots (#14).
struct WidgetGallery: View {
    var body: some View {
        let now = Date.now
        let live = WidgetSummary.load()
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Program widget: live, then the sample").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    ptile(ProgramWidgetView(summary: live, date: now, size: .systemSmall), 170)
                    ptile(ProgramWidgetView(summary: .sample, date: now, size: .systemSmall), 170)
                }
                ptile(ProgramWidgetView(summary: live, date: now, size: .systemMedium), 364)
                ptile(ProgramWidgetView(summary: .sample, date: now, size: .systemMedium), 364)
                Text("Next up: live, then the sample").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    ptile(NextUpWidgetView(summary: live, date: now, size: .systemSmall), 170)
                    ptile(NextUpWidgetView(summary: .sample, date: now, size: .systemSmall), 170)
                }
                ptile(NextUpWidgetView(summary: live, date: now, size: .systemMedium), 364)
                Text("Lock Screen").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    LockWeekView(summary: live).frame(width: 72, height: 72)
                    LockNextView(summary: live, date: now).frame(width: 160, height: 72).padding(.horizontal, 6)
                        .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                }
                .foregroundStyle(.white).environment(\.colorScheme, .dark)
            }
            .padding(20).padding(.top, 40)
        }
        .defaultScrollAnchor(DebugFlags.bool("OpenWeightsScrollEnd") ? .bottom : .top)
        .background(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.3)], startPoint: .top, endPoint: .bottom))
    }

    func ptile<V: View>(_ v: V, _ w: CGFloat) -> some View {
        v.padding(16).frame(width: w, height: 170).background(WColor.ground, in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
    }


}
#endif
