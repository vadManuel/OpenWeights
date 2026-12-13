import Charts
import OpenWeightsKit
import SwiftUI

/// The Progress tab: consistency, strength trends, and work sets per muscle.
/// Content stays solid (Liquid Glass is for the controls: tab bar and navigation bar).
struct ProgressTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage("progress.range") private var range: ProgressRange = .year
    @State private var data: Loaded?

    struct Loaded {
        var consistency: ProgressStats.Consistency
        var lifts: [ProgressStats.Lift]
        var muscles: [ProgressStats.MuscleSets]
        var workouts: Int
        /// Each top lift's last top set, drawn (built once here, not in every row redraw).
        var pictures: [String: LoadPicture] = [:]
        var standing: Standing?
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.progressPath) {
            Group {
                if model.progressView == .history { HistoryView() } else { trends }
            }
            .screenBackground()
            .navigationTitle("Progress")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // One control on the glass layer: what to look at. The range only applies to trends.
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $model.progressView) {
                        ForEach(ProgressSegment.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                if model.progressView == .trends {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("Range", selection: $range) {
                                ForEach(ProgressRange.allCases) { Text($0.label).tag($0) }
                            }
                        } label: { Text(range.label).font(.subheadline.weight(.semibold)) }
                            .accessibilityLabel("Range: \(range.label)")
                    }
                }
            }
            .navigationDestination(for: LiftRoute.self) { LiftDetailView(exerciseId: $0.exerciseId, initialRange: range) }
            .navigationDestination(for: MuscleRoute.self) { MuscleGroupView(name: $0.name) }
            .navigationDestination(for: ScoreRoute.self) { _ in ScoreView() }
            .navigationDestination(for: AwardsRoute.self) { _ in AwardsView() }
        }
    }

    var trends: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if data == nil {
                        ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 120)
                    }
                    if let data {
                        if data.workouts < 3 {
                            ContentUnavailableView("Log 3 workouts to see trends", systemImage: "chart.line.uptrend.xyaxis",
                                                   description: Text("Your progress shows up here as you train."))
                                .padding(.top, 40)
                        } else {
                            if let standing = data.standing {
                                VStack(spacing: 14) {
                                    if let score = standing.score {
                                        NavigationLink(value: ScoreRoute()) { ScoreCard(score: score) }.buttonStyle(.plain)
                                    }
                                    NavigationLink(value: AwardsRoute()) { AwardsCard(standing: standing) }.buttonStyle(.plain)
                                }
                            }
                            ConsistencyCard(c: data.consistency, target: model.schedulePrefs.target_sessions_per_week)
                            StrengthSection(lifts: data.lifts, range: range, pictures: data.pictures)
                            MuscleSection(rows: data.muscles)
                        }
                    }
                }
                // Full width even while empty: a scroll view sizes to its content, and an empty one
                // left only a sliver of floor behind it.
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            }
            .defaultScrollAnchor(DebugFlags.bool("OpenWeightsScrollEnd") ? .bottom : .top)
            .task(id: model.progressKey(range)) { await load() }
    }

    func load() async {
        let key = model.progressKey(range)
        // Worked out earlier (at launch, or on a visit before): on screen at once.
        if let hit = model.progressCache, hit.key == key { data = hit.value; openDebugRoutes(); return }
        #if DEBUG
        if DebugFlags.bool("OpenWeightsSlowProgress") { try? await Task.sleep(for: .seconds(30)) } // the loading state
        #endif
        guard let loaded = await model.computeProgress(range) else { return }
        data = loaded
        openDebugRoutes()
    }

    func openDebugRoutes() {
            if DebugFlags.bool("OpenWeightsOpenLift"), model.progressPath.isEmpty, let first = data?.lifts.first { model.progressPath.append(LiftRoute(exerciseId: first.exerciseId)) }
            if DebugFlags.bool("OpenWeightsOpenMuscle"), model.progressPath.isEmpty { model.progressPath.append(MuscleRoute(name: "Legs")) }
            if DebugFlags.bool("OpenWeightsOpenScore"), model.progressPath.isEmpty { model.progressPath.append(ScoreRoute()) }
            if DebugFlags.bool("OpenWeightsOpenAwards"), model.progressPath.isEmpty { model.progressPath.append(AwardsRoute()) }
    }
}

extension AppModel {
    /// What the Progress data depends on: its range, the day, the units and the history.
    func progressKey(_ range: ProgressRange) -> String {
        "\(range.rawValue)-\(today)-\(units.load.rawValue)-\(history.first?.id ?? "")-\(history.first?.endedAt?.timeIntervalSince1970 ?? 0)-\(history.count)-\(trash.count)"
    }

    /// Works out the Progress tab off the main thread and keeps it, so the tab opens on it.
    func computeProgress(_ range: ProgressRange) async -> ProgressTab.Loaded? {
        let key = progressKey(range)
        let (db, today) = (db, today)
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws -> (ProgressStats.Consistency, [ProgressStats.Lift], [ProgressStats.MuscleSets], Int) in
                let stats = ProgressStats(db: db)
                return (try stats.consistency(range, today: today), try stats.lifts(range, today: today),
                        try stats.muscleSets(today: today), try DatabaseBackup.summary(db).workouts)
            }
        }.value
        let standing = await loadStanding()
        switch result {
        case .success(let (consistency, lifts, muscles, workouts)):
            var pictures: [String: LoadPicture] = [:]
            if let resolver = try? self.workouts.resolver(units, gym: todaysGym) {
                for lift in lifts.prefix(5) {
                    guard let ex = Catalog.shared.exercise(lift.exerciseId), let top = lift.points.last else { continue }
                    pictures[lift.exerciseId] = LoadPicture(implement: resolver.implement(for: ex, gym: todaysGym),
                                                            load: units.load(fromKg: top.loadKg), unit: units.load.rawValue,
                                                            barKind: resolver.barKind(for: ex, gym: todaysGym))
                }
            }
            let loaded = ProgressTab.Loaded(consistency: consistency, lifts: lifts, muscles: muscles, workouts: workouts,
                                            pictures: pictures, standing: standing)
            progressCache = (key, loaded)
            return loaded
        case .failure(let error):
            message = "Couldn't load progress: \(error.localizedDescription)"
            return nil
        }
    }

    /// After launch and after changes: ready before the tab is opened.
    func warmProgress() {
        let range = ProgressRange(rawValue: UserDefaults.standard.string(forKey: "progress.range") ?? "") ?? .year
        guard progressCache?.key != progressKey(range) else { return }
        Task { _ = await computeProgress(range) }
    }
}

struct LiftRoute: Hashable { let exerciseId: String }
struct MuscleRoute: Hashable { let name: String }

extension ProgressRange {
    var since: String { switch self { case .threeMonths: "in 3 months"; case .year: "in 12 months"; case .all: "overall" } }
}

// MARK: Consistency

struct ConsistencyCard: View {
    let c: ProgressStats.Consistency
    /// Workouts a week the user aims for: weeks that reach it are green.
    var target = 0
    private let cal = LocalCalendar(timeZone: .current)
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                stat(TrainingMath.number(c.averagePerWeek), "workouts a week")
                stat("\(c.streak)", c.streak == 1 ? "week in a row with a workout" : "weeks in a row with a workout")
            }
            Chart {
                ForEach(c.weeks) { w in
                    BarMark(x: .value("Week", cal.date(w.start) ?? .now, unit: .weekOfYear),
                            y: .value("Workouts", w.workouts))
                        .foregroundStyle(target > 0 && w.workouts >= target ? Palette.done : Palette.chartMark)
                        .cornerRadius(2)
                }
                if target > 0 {
                    RuleMark(y: .value("Target", target))
                        .foregroundStyle(Palette.stroke).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text("Target \(target)").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                        }
                }
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: c.weeks.count > 60 ? 6 : c.weeks.count > 20 ? 3 : 1)) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated)).foregroundStyle(Palette.secondary)
                }
            }
            .frame(height: 96)
            .accessibilityChartDescriptor(WeeksDescriptor(weeks: c.weeks))
        }
    }

    func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.stamped(big)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct WeeksDescriptor: AXChartDescriptorRepresentable {
    let weeks: [ProgressStats.Week]
    func makeChartDescriptor() -> AXChartDescriptor {
        let x = AXCategoricalDataAxisDescriptor(title: "Week starting", categoryOrder: weeks.map(\.start))
        let y = AXNumericDataAxisDescriptor(title: "Workouts", range: 0...Double(max(1, weeks.map(\.workouts).max() ?? 1)),
                                            gridlinePositions: []) { "\(Int($0)) workouts" }
        let series = AXDataSeriesDescriptor(name: "Workouts per week", isContinuous: false,
                                            dataPoints: weeks.map { .init(x: $0.start, y: Double($0.workouts)) })
        return AXChartDescriptor(title: "Workouts per week", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
    }
}

// MARK: Strength

struct StrengthSection: View {
    @Environment(AppModel.self) private var model
    let lifts: [ProgressStats.Lift]
    let range: ProgressRange
    var pictures: [String: LoadPicture] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Strength").font(.title3.bold()).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Spacer()
                if !lifts.isEmpty {
                    NavigationLink { AllLiftsView(lifts: lifts) } label: {
                        Text("All lifts").font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
                    .frame(minHeight: 44)
                }
            }
            Text("Estimated 1-rep max, and your last top set").font(.footnote).foregroundStyle(Palette.secondary)
            if lifts.isEmpty {
                Text("Log a lift with weight and 12 reps or fewer to see its trend.")
                    .font(.subheadline).foregroundStyle(Palette.secondary).padding(.top, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(lifts.prefix(5)) { lift in
                        NavigationLink(value: LiftRoute(exerciseId: lift.exerciseId)) { LiftRow(lift: lift, range: range, picture: pictures[lift.exerciseId]) }
                            .buttonStyle(.plain)
                    }
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                }
                .padding(.top, 8)
            }
        }
    }
}

struct LiftRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    let lift: ProgressStats.Lift
    let range: ProgressRange
    /// The last top set, drawn.
    var picture: LoadPicture? = nil
    @ScaledMetric(relativeTo: .title) private var number: CGFloat = 30

    /// The latest workout set the highest estimate ever.
    var best: Bool { lift.latestIsBest }

    /// "Top set 225 × 5" (or "50 × 10 each" with dumbbells).
    var topSet: String? {
        guard let p = lift.points.last else { return nil }
        let each = picture.map { if case .dumbbells = $0.kind { true } else { false } } ?? false
        return "Top set \(TrainingMath.number(model.units.load(fromKg: p.loadKg))) × \(p.reps)\(each ? " each" : "")"
    }

    var body: some View {
        let units = model.units
        let value = TrainingMath.number(units.load(fromKg: lift.currentKg), places: 0)
        VStack(alignment: .leading, spacing: 8) {
            (type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(lift.name).font(.body.weight(.bold)).foregroundStyle(Palette.text).lineLimit(type.isAccessibilitySize ? 3 : 2)
                    HStack(spacing: 6) {
                        if best { TapeTag("Best", .best) }
                        Text(delta(lift, units: units, range: range)).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
                }
                if !type.isAccessibilitySize { Spacer(minLength: 8) }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(.stamped(number)).foregroundStyle(Palette.text)
                    Text(units.load.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                }
            }
            if !type.isAccessibilitySize {
                HStack(alignment: .center, spacing: 10) {
                    if let picture { EquipmentThumb(picture: picture, kg: units.load == .kg).accessibilityHidden(true) }
                    if let topSet { Text(topSet).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary) }
                    Spacer()
                    if lift.points.count > 1 { Sparkline(lift: lift).frame(width: 96, height: 30) }
                }
                .frame(minHeight: 40)
            } else if let topSet {
                Text(topSet).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lift.name), \(value) \(units.load == .kg ? "kilograms" : "pounds")\(best ? ", a new best" : ""), \(delta(lift, units: units, range: range))\(topSet.map { ", " + $0 } ?? "")")
        .accessibilityAddTraits(.isButton)
    }
}

func isUp(_ lift: ProgressStats.Lift) -> Bool { lift.changeKg > max(1, lift.currentKg * 0.025) }

func delta(_ lift: ProgressStats.Lift, units: Units, range: ProgressRange) -> String {
    guard lift.points.count > 1 else { return "1 workout" }
    let change = units.load(fromKg: lift.changeKg)
    // The data may start after the range does: say since when, not "in 12 months".
    let cal = LocalCalendar(timeZone: .current)
    let start = range.start(today: cal.day(.now), calendar: cal)
    let since: String = {
        guard let first = lift.points.first?.day, start.map({ first > cal.adding(days: 14, to: $0) }) ?? true,
              let d = cal.date(first) else { return range.since }
        return "since " + d.formatted(.dateTime.month(.abbreviated).day())
    }()
    if abs(lift.changeKg) <= max(1, lift.currentKg * 0.025) { return "About the same \(since)" }
    return "\(change > 0 ? "+" : "−")\(TrainingMath.number(abs(change), places: 0)) \(units.load.rawValue) \(since)"
}

struct Sparkline: View {
    let lift: ProgressStats.Lift
    var body: some View {
        Chart(Array(lift.points.enumerated()), id: \.offset) { k, p in
            LineMark(x: .value("n", k), y: .value("e1RM", lift.trend[k]), series: .value("Stretch", p.segment))
                .foregroundStyle(isUp(lift) ? Palette.text : Palette.chartMark)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
        .chartYScale(domain: domain)
        .accessibilityHidden(true)
    }

    /// At least ±7.5% around the values, so a flat trend draws flat, not as noise.
    var domain: ClosedRange<Double> {
        let lo = lift.trend.min() ?? 0, hi = lift.trend.max() ?? 1
        let pad = max(0, (max(1, hi) * 0.15 - (hi - lo)) / 2)
        return (lo - pad)...(hi + pad)
    }
}

struct AllLiftsView: View {
    let lifts: [ProgressStats.Lift]
    @State private var query = ""
    @Environment(AppModel.self) private var model

    var body: some View {
        List(lifts.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { lift in
            NavigationLink(value: LiftRoute(exerciseId: lift.exerciseId)) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lift.name).foregroundStyle(Palette.text)
                        Text("\(lift.workouts) workout\(lift.workouts == 1 ? "" : "s")").font(.footnote).foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                    Text("\(TrainingMath.number(model.units.load(fromKg: lift.currentKg), places: 0)) \(model.units.load.rawValue)")
                        .monospacedDigit().foregroundStyle(Palette.secondary)
                }
                .frame(minHeight: 44)
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .searchable(text: $query, prompt: "Search lifts")
        .navigationTitle("All lifts")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Work sets per muscle

struct MuscleSection: View {
    let rows: [ProgressStats.MuscleSets]
    static let scale = 30.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Work sets, last 7 days").font(.title3.bold()).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    NavigationLink(value: MuscleRoute(name: row.name)) {
                        HStack(spacing: 10) {
                            MuscleRow(row: row)
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows its muscles")
                }
            }
            .padding(.top, 4)
            Text("Shaded: 10–20 sets, a common target. Tick: your weekly average. Helper muscles count half.")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
    }
}

struct MuscleRow: View {
    let row: ProgressStats.MuscleSets
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let sets = TrainingMath.number(row.thisWeek)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Text(row.name).font(.subheadline.weight(.semibold)).frame(minWidth: 84, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (v: Double) in min(max(v / MuscleSection.scale, 0), 1) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.raised).frame(height: 12)
                    // 10–20 sets: a common target for growth.
                    Rectangle().fill(Palette.done.opacity(0.18)).frame(width: max(0, x(20) - x(10)), height: 12).offset(x: x(10))
                    Capsule().fill(row.thisWeek >= 10 ? Palette.done : Palette.chartMark).frame(width: max(row.thisWeek > 0 ? 6 : 0, x(row.thisWeek)), height: 12)

                    if row.average > 0 {
                        Capsule().fill(Palette.text).frame(width: 3, height: 22)
                            .overlay(Capsule().stroke(Palette.ground, lineWidth: 1))
                            .offset(x: max(0, x(row.average) - 1.5))
                    }
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            Text(sets).font(.body.weight(.heavy)).monospacedDigit().frame(minWidth: 30, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name), \(sets) sets in the last 7 days, \(row.thisWeek < 10 ? "below" : row.thisWeek > 20 ? "above" : "within") 10 to 20, weekly average \(TrainingMath.number(row.average))")
    }
}

/// One muscle group: each of its muscles this week against your weekly average, and the
/// lifts that made up the sets.
struct MuscleGroupView: View {
    @Environment(AppModel.self) private var model
    let name: String
    @State private var detail: ProgressStats.GroupDetail?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let d = detail {
                    Text("\(TrainingMath.number(d.group.thisWeek)) work sets in the last 7 days")
                        .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                    muscles(d)
                    if !d.counted.isEmpty { counted(d) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.history.first?.id) { detail = try? ProgressStats(db: model.db).groupDetail(name, today: model.today) }
    }

    func muscles(_ d: ProgressStats.GroupDetail) -> some View {
        // A scale that fits this group's numbers, so a small muscle's bar still reads.
        let scale = max(6, (d.muscles.map { max($0.thisWeek, $0.average) }.max() ?? 0) * 1.15)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(d.muscles) { m in
                MuscleBarRow(name: m.name, value: m.thisWeek, average: m.average, scale: scale)
            }
            Text("Tick: your weekly average. A helper muscle counts ½ a set.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.top, 6)
        }
        .card(padding: 16)
    }

    func counted(_ d: ProgressStats.GroupDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What counted").font(.headline).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(d.counted) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(c.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                            Spacer(minLength: 8)
                            Text("\(c.sets) \(c.sets == 1 ? "set" : "sets")").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                        }
                        Text(hit(c)).font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    .padding(.vertical, 11)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// "Quads, glutes · adductors ½"
    func hit(_ c: ProgressStats.GroupDetail.Counted) -> String {
        let main = c.main.joined(separator: ", ")
        let helpers = c.helpers.map { $0.lowercased() + " ½" }.joined(separator: ", ")
        return [main.isEmpty ? nil : main.capitalizedFirst, helpers.isEmpty ? nil : (main.isEmpty ? helpers.capitalizedFirst : helpers)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A muscle's sets as one bar (a single colour) with a tick at the weekly average.
struct MuscleBarRow: View {
    let name: String
    let value: Double
    let average: Double
    let scale: Double
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let sets = TrainingMath.number(value)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).frame(minWidth: 100, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (v: Double) in min(max(v / scale, 0), 1) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.raised).frame(height: 12)
                    Capsule().fill(Palette.chartMark).frame(width: max(value > 0 ? 6 : 0, x(value)), height: 12)
                    if average > 0 {
                        Capsule().fill(Palette.text).frame(width: 3, height: 22)
                            .overlay(Capsule().stroke(Palette.ground, lineWidth: 1))
                            .offset(x: max(0, x(average) - 1.5))
                    }
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            Text(sets).font(.body.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text).frame(minWidth: 30, alignment: .trailing)
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(sets) sets in the last 7 days, weekly average \(TrainingMath.number(average))")
    }
}

// MARK: One lift

struct LiftDetailView: View {
    @Environment(AppModel.self) private var model
    let exerciseId: String
    @State var range: ProgressRange
    @State private var detail: ProgressStats.LiftDetail?
    @State private var selected: Date?
    @State private var opened: String?
    /// Bumped when a workout is left out or put back, to reload.
    @State private var changes = 0
    private let cal = LocalCalendar(timeZone: .current)

    init(exerciseId: String, initialRange: ProgressRange) {
        self.exerciseId = exerciseId
        _range = State(initialValue: initialRange)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Range", selection: $range) {
                    ForEach(ProgressRange.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let d = detail {
                    headline(d)
                    chart(d)
                    bests(d)
                    recent(d)
                } else {
                    ContentUnavailableView("No sets in this range", systemImage: "chart.line.uptrend.xyaxis",
                                           description: Text("Pick a longer range."))
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(detail?.lift.name ?? name)
        .navigationBarTitleDisplayMode(.large)
        .task(id: "\(range.rawValue)/\(changes)") {
            detail = try? ProgressStats(db: model.db).detail(exerciseId, range: range, today: model.today)
            if DebugFlags.bool("OpenWeightsLeaveOut"), let d = detail, d.recent.count > 1, !d.recent.contains(where: \.leftOut) {
                setLeftOut(true, d.recent[1])
            }
        }
        .navigationDestination(item: $opened) { id in
            if let s = model.history.first(where: { $0.id == id }) {
                SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name)
            }
        }
    }

    /// Leaves a workout out of this lift's trend, bests and suggested loads, or puts it back.
    func setLeftOut(_ out: Bool, _ r: ProgressStats.RecentSession) {
        do {
            try model.db.setLeftOut(out, sessionId: r.sessionId, exerciseId: exerciseId)
            changes += 1
            model.message = out ? "Left out of the trend" : "Back in the trend"
            model.undo = { [model] in
                try? model.db.setLeftOut(!out, sessionId: r.sessionId, exerciseId: exerciseId)
                changes += 1
                model.message = nil
            }
        } catch {
            model.message = "Couldn't change it: \(error.localizedDescription)"
        }
    }

    var name: String { Catalog.shared.exercise(exerciseId)?.name ?? exerciseId }

    /// "Lats · Biceps · 41 workouts"
    func muscles(_ d: ProgressStats.LiftDetail) -> String {
        let m = (Catalog.shared.exercise(exerciseId)?.primary_muscles ?? []).prefix(2)
            .map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
        return (m + ["\(d.lift.workouts) \(d.lift.workouts == 1 ? "workout" : "workouts")"]).joined(separator: ", ")
    }
    var unit: String { model.units.load.rawValue }
    func show(_ kg: Double) -> String { TrainingMath.number(model.units.load(fromKg: kg), places: 0) }
    var perHand: Bool { Catalog.shared.exercise(exerciseId)?.equipment.contains { $0 == "dumbbells" || $0 == "kettlebells" } == true }

    func headline(_ d: ProgressStats.LiftDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow("Est. 1-rep max")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(show(d.lift.currentKg)).font(.system(size: 44, weight: .heavy)).monospacedDigit()
                Text("\(unit) now").font(.headline).foregroundStyle(Palette.secondary)
            }
            Text(subline(d)).font(.subheadline).foregroundStyle(Palette.secondary)
            Text(muscles(d)).font(.footnote).foregroundStyle(Palette.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    func subline(_ d: ProgressStats.LiftDetail) -> String {
        var parts: [String] = []
        if let peak = d.bestE1rm, peak.e1rmKg > d.lift.currentKg * 1.025 {
            parts.append("Peak \(show(peak.e1rmKg)) \(unit) on \(shortDate(peak.day)).")
        } else {
            parts.append(delta(d.lift, units: model.units, range: range).capitalizedFirst + ".")
        }
        if let last = d.lift.points.last, last.segment > 0,
           let restart = d.lift.points.firstIndex(where: { $0.segment == last.segment }), restart > 0 {
            let weeks = cal.days(from: d.lift.points[restart - 1].day, to: d.lift.points[restart].day) / 7
            parts.append("Back after \(weeks) weeks off.")
        }
        return parts.joined(separator: " ")
    }

    func chart(_ d: ProgressStats.LiftDetail) -> some View {
        let pts = d.lift.points
        let values = pts.map { model.units.load(fromKg: $0.e1rmKg) }
        let lo = (values.min() ?? 0) * 0.95, hi = (values.max() ?? 1) * 1.03
        // A left-out typo would flatten the chart: it sits on the top edge instead.
        let hiKg = model.units.kg(fromLoad: hi), loKg = model.units.kg(fromLoad: lo)
        let chosen = selected.flatMap { s in pts.min { abs((cal.date($0.day) ?? .now).timeIntervalSince(s)) < abs((cal.date($1.day) ?? .now).timeIntervalSince(s)) } }
        return VStack(alignment: .leading, spacing: 10) {
            Chart {
                ForEach(Array(pts.enumerated()), id: \.offset) { k, p in
                    PointMark(x: .value("Day", cal.date(p.day) ?? .now, unit: .day), y: .value("Best set", model.units.load(fromKg: p.e1rmKg)))
                        .foregroundStyle(Palette.chartMark).symbolSize(28)
                    LineMark(x: .value("Day", cal.date(p.day) ?? .now, unit: .day), y: .value("Trend", model.units.load(fromKg: d.lift.trend[k])),
                             series: .value("Stretch", p.segment))
                        .foregroundStyle(Palette.accent).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
                ForEach(d.lift.leftOut) { p in
                    PointMark(x: .value("Day", cal.date(p.day) ?? .now, unit: .day), y: .value("Left out", model.units.load(fromKg: min(max(p.e1rmKg, loKg), hiKg))))
                        .symbol { Circle().strokeBorder(Palette.secondary, style: StrokeStyle(lineWidth: 2, dash: [3, 3])).frame(width: 10, height: 10) }
                }
                if let c = chosen {
                    RuleMark(x: .value("Day", cal.date(c.day) ?? .now, unit: .day))
                        .foregroundStyle(Palette.stroke)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            VStack(spacing: 2) {
                                Text("\(show(c.e1rmKg)) \(unit)").font(.subheadline.weight(.bold)).monospacedDigit()
                                Text("\(shortDate(c.day)), \(show(c.loadKg)) × \(c.reps)").font(.caption).foregroundStyle(Palette.secondary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 10))
                        }
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: lo...hi)
            .chartYAxis { AxisMarks(position: .trailing) { AxisGridLine().foregroundStyle(Palette.hairline); AxisValueLabel().foregroundStyle(Palette.secondary) } }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month, count: monthStride(pts))) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated)).foregroundStyle(Palette.secondary)
                }
            }
            .chartXSelection(value: $selected)
            .frame(height: 200)
            .accessibilityChartDescriptor(E1rmDescriptor(points: pts, units: model.units))
            Text("Dots: each workout's best set (12 reps or fewer). Line: the best of your last 3 workouts, starting over after 3+ weeks off.\(d.lift.leftOut.isEmpty ? "" : " Dashed: left out.")\(perHand ? " Weights are per hand." : "") Drag across the chart to read a day.")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
        .card(padding: 16)
    }

    func monthStride(_ pts: [ProgressStats.Point]) -> Int {
        guard let a = pts.first, let b = pts.last else { return 1 }
        let months = cal.days(from: a.day, to: b.day) / 30
        return months > 18 ? 6 : months > 8 ? 3 : months > 4 ? 2 : 1
    }

    func bests(_ d: ProgressStats.LiftDetail) -> some View {
        HStack(spacing: 8) {
            if let h = d.heaviest {
                tile("Heaviest", "\(show(h.loadKg)) × \(h.reps)", shortDate(h.day))
            }
            if let b = d.bestE1rm { tile("Best est. 1RM", show(b.e1rmKg), shortDate(b.day)) }
            if let h = d.longestHold {
                tile("Longest hold", Duration.seconds(h.seconds).formatted(.time(pattern: .minuteSecond)),
                     (h.loadKg.map { $0 > 0 ? "at \(show($0)) \(unit), " : "" } ?? "") + shortDate(h.day))
            }
            tile("Workouts", "\(d.lift.workouts)", range.label.lowercased() == "all" ? "all time" : range.since.replacingOccurrences(of: "in ", with: "last "))
        }
    }

    func tile(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(Palette.secondary)
            Text(value).font(.title3.weight(.heavy)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
            Text(sub).font(.caption).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
        .accessibilityElement(children: .combine)
    }

    func recent(_ d: ProgressStats.LiftDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Recent").padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(d.recent.enumerated()), id: \.element.id) { k, r in
                    if k > 0 { Divider().overlay(Palette.hairline) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(longDate(r.day)).font(.subheadline.weight(.semibold))
                            if r.leftOut {
                                Menu {
                                    Button { setLeftOut(false, r) } label: { Label("Put back in trend", systemImage: "arrow.uturn.backward") }
                                } label: {
                                    Text("Left out").font(.footnote.weight(.semibold)).foregroundStyle(Palette.text)
                                        .padding(.horizontal, 10).frame(minHeight: 30)
                                        .overlay(Capsule().strokeBorder(Palette.secondary, lineWidth: 1.5))
                                        .frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .accessibilityHidden(true) // the row's action does it
                            }
                            Spacer()
                            if let e = r.bestE1rmKg {
                                Text("est. \(show(e))").font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
                                    .strikethrough(r.leftOut)
                            }
                        }
                        Text(compress(r.sets)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, r.leftOut ? 4 : 12)
                    .contentShape(Rectangle())
                    .contextMenu {
                        if r.bestE1rmKg != nil {
                            if r.leftOut {
                                Button { setLeftOut(false, r) } label: { Label("Put back in trend", systemImage: "arrow.uturn.backward") }
                            } else {
                                Button { setLeftOut(true, r) } label: {
                                    Label("Leave out", systemImage: "eye.slash")
                                    Text("Not used for trend, bests or loads. Stays in your history.")
                                }
                            }
                        }
                        Button { opened = r.sessionId } label: { Label("Open workout", systemImage: "doc.text") }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(r.leftOut ? "Left out of the trend" : "")
                    .accessibilityAction(named: r.leftOut ? "Put back in trend" : "Leave out of trend") { setLeftOut(!r.leftOut, r) }
                    .accessibilityAction(named: "Open workout") { opened = r.sessionId }
                }
            }
            .card(padding: 0)
        }
    }

    /// "3 × 6 @ 105 lb" when the sets match, else "121 × 6, 137 × 5, 154 × 5".
    func compress(_ sets: [SetLog]) -> String {
        let shown = sets.map { s -> String in
            if let l = s.loadKg, let r = s.reps { return "\(show(l)) × \(r)" }
            if let r = s.reps { return "\(r) reps" }
            if let t = s.timeS { return "\(t) s" }
            return "—"
        }
        if let first = sets.first, sets.count > 1, sets.allSatisfy({ $0.loadKg == first.loadKg && $0.reps == first.reps }),
           let l = first.loadKg, let r = first.reps {
            return "\(sets.count) × \(r) @ \(show(l)) \(unit)"
        }
        return shown.joined(separator: ", ")
    }

    func shortDate(_ day: String) -> String { (cal.date(day) ?? .now).formatted(.dateTime.month(.abbreviated).day()) }
    func longDate(_ day: String) -> String { (cal.date(day) ?? .now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
}

struct E1rmDescriptor: AXChartDescriptorRepresentable {
    let points: [ProgressStats.Point]
    let units: Units
    func makeChartDescriptor() -> AXChartDescriptor {
        let values = points.map { units.load(fromKg: $0.e1rmKg) }
        let x = AXCategoricalDataAxisDescriptor(title: "Day", categoryOrder: points.map(\.day))
        let y = AXNumericDataAxisDescriptor(title: "Estimated 1-rep max", range: (values.min() ?? 0)...(values.max() ?? 1),
                                            gridlinePositions: []) { "\(Int($0.rounded())) \(units.load == .kg ? "kilograms" : "pounds")" }
        let series = AXDataSeriesDescriptor(name: "Best set each workout", isContinuous: true,
                                            dataPoints: zip(points, values).map { .init(x: $0.day, y: $1) })
        return AXChartDescriptor(title: "Estimated 1-rep max", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
