import Charts
import GRDB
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
                    ToolbarItem(placement: .topBarTrailing) { RangeMenu(range: $range) }
                }
            }
            .navigationDestination(for: LiftRoute.self) { LiftDetailView(exerciseId: $0.exerciseId, initialRange: range) }
            .navigationDestination(for: MuscleRoute.self) { MuscleGroupView(name: $0.name) }
            .navigationDestination(for: ScoreRoute.self) { _ in ScoreView() }
            .navigationDestination(for: AwardsRoute.self) { _ in AwardsView() }
            .navigationDestination(for: SessionRoute.self) { SessionRouteView(id: $0.id) }
        }
    }

    var trends: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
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
                                VStack(spacing: Metrics.groupSpacing) {
                                    if standing.score != nil || standing.cardio != nil {
                                        NavigationLink(value: ScoreRoute()) {
                                            ScoreCard(trend: TrainingTrend(score: standing.score, cardio: standing.cardio, range: range, today: model.today))
                                        }
                                        .buttonStyle(.plain)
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
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .defaultScrollAnchor(DebugFlags.bool("OpenWeightsScrollEnd") ? .bottom : DebugFlags.bool("OpenWeightsScrollMiddle") ? .center : .top)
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
    /// Workouts a week the user aims for: weeks that reach it are cyan.
    var target = 0
    private let cal = LocalCalendar(timeZone: .current)

    var body: some View {
        let thisWeek = c.weeks.last?.workouts ?? 0
        CardGroup(heading: "Showing up", trailing: "\(c.weeks.count) weeks") {
            VStack(alignment: .leading, spacing: 16) {
                StatsRow {
                    Stat(value: TrainingMath.number(c.averagePerWeek), label: "workouts a week")
                    Stat(value: "\(c.streak)", label: c.streak == 1 ? "week in a row" : "weeks in a row")
                    Stat(value: "\(thisWeek)", label: "this week")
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
                .chartXAxis { DateAxis(from: c.weeks.first?.start, to: c.weeks.last?.start).marks }
                .frame(height: 96)
                .accessibilityChartDescriptor(WeeksDescriptor(weeks: c.weeks))
                if let avg = c.kcalAverage { calories(avg) }
            }
            .padding(Metrics.rowInset)
        }
    }
}

extension ConsistencyCard {
    /// Active calories a week, under the workouts: the same weeks and axis, an average line.
    @ViewBuilder func calories(_ avg: Double) -> some View {
        let shownAvg = Calories.Estimate.round10(avg)
        Divider().overlay(Palette.hairline)
        Text("Active calories").font(.headline).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
        StatsRow {
            Stat(value: shownAvg.formatted(), label: "kcal a week, last 12 weeks")
            Stat(value: Calories.Estimate.round10(c.weeks.last?.kcal ?? 0).formatted(), label: "kcal this week")
        }
        Chart {
            ForEach(c.weeks) { w in
                BarMark(x: .value("Week", cal.date(w.start) ?? .now, unit: .weekOfYear), y: .value("kcal", w.kcal))
                    .foregroundStyle(Palette.chartMark)
                    .cornerRadius(2)
            }
            if avg > 0 {
                RuleMark(y: .value("Average", avg))
                    .foregroundStyle(Palette.stroke).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("Avg \(shownAvg.formatted())").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
            }
        }
        .chartYAxis(.hidden)
        .chartXAxis { DateAxis(from: c.weeks.first?.start, to: c.weeks.last?.start).marks }
        .frame(height: 96)
        .accessibilityChartDescriptor(KcalWeeksDescriptor(weeks: c.weeks))
    }
}

struct KcalWeeksDescriptor: AXChartDescriptorRepresentable {
    let weeks: [ProgressStats.Week]
    func makeChartDescriptor() -> AXChartDescriptor {
        let x = AXCategoricalDataAxisDescriptor(title: "Week starting", categoryOrder: weeks.map(\.start))
        let y = AXNumericDataAxisDescriptor(title: "Active calories", range: 0...max(1, weeks.map(\.kcal).max() ?? 1),
                                            gridlinePositions: []) { "\(Calories.Estimate.round10($0)) kcal" }
        let series = AXDataSeriesDescriptor(name: "Active calories per week", isContinuous: false,
                                            dataPoints: weeks.map { .init(x: $0.start, y: $0.kcal) })
        return AXChartDescriptor(title: "Active calories per week", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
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
        CardGroup(heading: "Lifts", trailing: lifts.isEmpty ? "" : "Est. 1-rep max") {
            if lifts.isEmpty {
                CardRow(title: "No lifts yet", subtitle: "Log a lift with weight and 12 reps or fewer to see its trend.", chevron: false)
            } else {
                ForEach(lifts.prefix(5)) { lift in
                    NavigationLink(value: LiftRoute(exerciseId: lift.exerciseId)) { LiftRow(lift: lift, range: range, picture: pictures[lift.exerciseId]) }
                        .buttonStyle(.plain)
                }
                NavigationLink { AllLiftsView(lifts: lifts) } label: { CardRow(title: "All \(lifts.count) lifts") }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct LiftRow: View {
    @Environment(AppModel.self) private var model
    let lift: ProgressStats.Lift
    let range: ProgressRange
    /// The last top set, drawn.
    var picture: LoadPicture? = nil

    /// The latest workout set the highest estimate ever.
    var best: Bool { lift.latestIsBest }

    /// "Top set 225 × 5" (or "50 × 10 each" with dumbbells).
    var topSet: String? {
        guard let p = lift.points.last else { return nil }
        let each = picture.map { if case .dumbbells = $0.kind { true } else { false } } ?? false
        return "Last \(TrainingMath.number(model.units.load(fromKg: p.loadKg))) × \(p.reps)\(each ? " each" : "")"
    }

    var body: some View {
        let units = model.units
        let value = TrainingMath.number(units.load(fromKg: lift.currentKg), places: 0)
        let sub = [delta(lift, units: units, range: range), topSet.map { $0.prefix(1).lowercased() + $0.dropFirst() }].compactMap { $0 }.joined(separator: ", ")
        CardRow(title: lift.name, subtitle: sub) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if best { TapeTag("Best", .best) }
                Text(value).font(.stamped(20)).foregroundStyle(Palette.text)
                Text(units.load.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
            }
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lift.name), \(value) \(units.load == .kg ? "kilograms" : "pounds")\(best ? ", a new best" : ""), \(sub)")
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
        .solidRows()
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
        CardGroup(heading: "Work sets, last 7 days", footer: "Cyan: 10 to 20 sets. Tick: your weekly average.") {
            ForEach(rows) { row in
                NavigationLink(value: MuscleRoute(name: row.name)) {
                    HStack(spacing: 10) {
                        MuscleRow(row: row)
                        Chevron()
                    }
                    .cardRowPadding()
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows its muscles")
            }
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
            Text(row.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(minWidth: 96, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (v: Double) in min(max(v / MuscleSection.scale, 0), 1) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.raised).frame(height: 12)
                    // 10–20 sets: a common target for growth.
                    Rectangle().fill(Palette.done.opacity(0.35)).frame(width: max(0, x(20) - x(10)), height: 12).offset(x: x(10))
                    // In the 10–20 range cyan; under or over, the darker grey (told apart by lightness too).
                    Capsule().fill(row.thisWeek >= 10 && row.thisWeek <= 20 ? Palette.done : Palette.stroke)
                        .frame(width: max(row.thisWeek > 0 ? 6 : 0, x(row.thisWeek)), height: 12)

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
            VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                VStack(alignment: .leading, spacing: 10) {
                    HeroTitle(name, size: 40)
                    if let d = detail {
                        Text("\(TrainingMath.number(d.group.thisWeek)) work sets in the last 7 days")
                            .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.secondary)
                    }
                }
                if let d = detail {
                    muscles(d)
                    if !d.counted.isEmpty { counted(d) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .task(id: model.history.first?.id) { detail = try? ProgressStats(db: model.db).groupDetail(name, today: model.today) }
    }

    func muscles(_ d: ProgressStats.GroupDetail) -> some View {
        // A scale that fits this group's numbers, so a small muscle's bar still reads.
        let scale = max(6, (d.muscles.map { max($0.thisWeek, $0.average) }.max() ?? 0) * 1.15)
        return CardGroup(footer: "Tick: your weekly average. Helper muscles count half.") {
            ForEach(d.muscles) { m in
                MuscleBarRow(name: m.name, value: m.thisWeek, average: m.average, scale: scale).cardRowPadding()
            }
        }
    }

    func counted(_ d: ProgressStats.GroupDetail) -> some View {
        CardGroup(heading: "Lifts that counted") {
            ForEach(d.counted) { c in
                CardRow(title: c.name, subtitle: hit(c), value: "\(c.sets) \(c.sets == 1 ? "set" : "sets")", chevron: false)
                    .accessibilityElement(children: .combine)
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
            Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(minWidth: 100, alignment: .leading)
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
            VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                HeroTitle(detail?.lift.name ?? name, size: 34)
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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { RangeMenu(range: $range) } }
        .task(id: "\(range.rawValue)/\(changes)") {
            detail = try? ProgressStats(db: model.db).detail(exerciseId, range: range, today: model.today)
            if DebugFlags.bool("OpenWeightsLeaveOut"), let d = detail, d.recent.count > 1, !d.recent.contains(where: \.leftOut) {
                setLeftOut(true, d.recent[1])
            }
        }
        .navigationDestination(item: $opened) { id in
            if let s = model.history.first(where: { $0.id == id }) ?? (try? model.db.writer.read { try WorkoutSession.fetchOne($0, key: id) }) {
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
            GroupHeading("Est. 1-rep max", inset: false)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(show(d.lift.currentKg)).font(.stamped(56)).monospacedDigit().foregroundStyle(Palette.text)
                Text("\(unit) now").font(.title3.weight(.semibold)).foregroundStyle(Palette.secondary)
            }
            Text(subline(d) + " " + muscles(d) + ".").font(.body.weight(.medium)).foregroundStyle(Palette.secondary)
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
            .chartXAxis { DateAxis(from: pts.first?.day, to: pts.last?.day).marks }
            .chartXSelection(value: $selected)
            .frame(height: 200)
            .accessibilityChartDescriptor(E1rmDescriptor(points: pts, units: model.units))
            Text("Line: best of last 3. Dots: each workout.\(d.lift.leftOut.isEmpty ? "" : " Dashed: left out.")\(perHand ? " Per hand." : "")")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
        .card(padding: Metrics.rowInset)
    }

    func bests(_ d: ProgressStats.LiftDetail) -> some View {
        StatsRow {
            if let h = d.heaviest { Stat(value: "\(show(h.loadKg)) × \(h.reps)", label: "heaviest, \(shortDate(h.day))") }
            if let b = d.bestE1rm, b.e1rmKg > d.lift.currentKg * 1.025 { Stat(value: show(b.e1rmKg), label: "peak, \(shortDate(b.day))") }
            if let h = d.longestHold {
                Stat(value: Duration.seconds(h.seconds).formatted(.time(pattern: .minuteSecond)), label: "longest hold, \(shortDate(h.day))")
            }
            Stat(value: "\(d.lift.workouts)", label: d.lift.workouts == 1 ? "workout" : "workouts")
        }
    }

    func recent(_ d: ProgressStats.LiftDetail) -> some View {
        CardGroup(heading: "Recent") {
                ForEach(d.recent) { r in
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
                    .cardRowPadding(vertical: r.leftOut ? 4 : 10)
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
