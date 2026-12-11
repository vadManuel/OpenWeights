import Charts
import OpenWeightsKit
import SwiftUI

/// The Progress tab: consistency, strength trends, and work sets per muscle.
/// Content stays solid (Liquid Glass is for the controls: tab bar and navigation bar).
struct ProgressTab: View {
    @Environment(AppModel.self) private var model
    @AppStorage("progress.range") private var range: ProgressRange = .year
    @State private var data: Loaded?
    @State private var path: [LiftRoute] = []

    struct Loaded {
        var consistency: ProgressStats.Consistency
        var lifts: [ProgressStats.Lift]
        var muscles: [ProgressStats.MuscleSets]
        var workouts: Int
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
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
        }
    }

    var trends: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let data {
                        if data.workouts < 3 {
                            ContentUnavailableView("Log 3 workouts to see trends", systemImage: "chart.line.uptrend.xyaxis",
                                                   description: Text("Your progress shows up here as you train."))
                                .padding(.top, 40)
                        } else {
                            ConsistencyCard(c: data.consistency, target: model.schedulePrefs.target_sessions_per_week)
                            StrengthSection(lifts: data.lifts, range: range)
                            MuscleSection(rows: data.muscles)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .defaultScrollAnchor(DebugFlags.bool("OpenWeightsScrollEnd") ? .bottom : .top)
            .task(id: "\(range.rawValue)-\(model.history.first?.id ?? "")-\(model.history.count)") { load() }
    }

    func load() {
        let stats = ProgressStats(db: model.db)
        do {
            defer {
                if DebugFlags.bool("OpenWeightsOpenLift"), path.isEmpty, let first = data?.lifts.first { path = [LiftRoute(exerciseId: first.exerciseId)] }
            }
            data = Loaded(consistency: try stats.consistency(range, today: model.today),
                          lifts: try stats.lifts(range, today: model.today),
                          muscles: try stats.muscleSets(today: model.today),
                          workouts: try DatabaseBackup.summary(model.db).workouts)
        } catch {
            model.message = "Couldn't load progress: \(error.localizedDescription)"
        }
    }
}

struct LiftRoute: Hashable { let exerciseId: String }

extension ProgressRange {
    var since: String { switch self { case .threeMonths: "in 3 months"; case .year: "in 12 months"; case .all: "overall" } }
}

// MARK: Consistency

struct ConsistencyCard: View {
    let c: ProgressStats.Consistency
    /// Workouts a week the user aims for: bars that reach it are volt.
    var target = 0
    private let cal = LocalCalendar(timeZone: .current)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow("Workouts per week")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(TrainingMath.number(c.averagePerWeek)).font(.system(size: 34, weight: .heavy)).monospacedDigit()
                        Text("average").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(c.streak) week\(c.streak == 1 ? "" : "s")").font(.title3.weight(.heavy)).monospacedDigit()
                    Text("in a row").font(.footnote).foregroundStyle(Palette.secondary)
                }
                .accessibilityElement(children: .combine)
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
                        .foregroundStyle(Palette.stroke).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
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
            if target > 0 {
                Text("The last \(c.weeks.count) weeks against your target of \(target)." + (c.weeks.contains { $0.workouts >= target } ? " Green weeks reached it." : ""))
                    .font(.footnote).foregroundStyle(Palette.secondary)
            }
        }
        .card(padding: 16)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Eyebrow("Strength, as an estimated 1-rep max")
                Spacer()
                if !lifts.isEmpty {
                    NavigationLink { AllLiftsView(lifts: lifts) } label: {
                        Text("All lifts ›").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accentText)
                            .frame(minHeight: 44)
                    }
                }
            }
            .padding(.horizontal, 4)
            if lifts.isEmpty {
                Text("Log a lift with weight and 12 reps or fewer to see its trend.")
                    .font(.subheadline).foregroundStyle(Palette.secondary).card(padding: 16)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(lifts.prefix(5).enumerated()), id: \.element.id) { k, lift in
                        if k > 0 { Divider().overlay(Palette.hairline) }
                        NavigationLink(value: LiftRoute(exerciseId: lift.exerciseId)) { LiftRow(lift: lift, range: range) }
                            .buttonStyle(.plain)
                    }
                }
                .card(padding: 0)
            }
            Text("Your most-trained lifts: the best estimate from your last 3 workouts with each (weight, reps and effort). It starts over after 3 weeks or more off.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
        }
    }
}

struct LiftRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    let lift: ProgressStats.Lift
    let range: ProgressRange

    var body: some View {
        let units = model.units
        let value = TrainingMath.number(units.load(fromKg: lift.currentKg), places: 0)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(lift.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(type.isAccessibilitySize ? 3 : 2)
                Text(delta(lift, units: units, range: range)).font(.footnote)
                    .foregroundStyle(isUp(lift) ? Palette.text : Palette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if lift.points.count > 1 {
                Sparkline(lift: lift).frame(width: 76, height: 28)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title3.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text)
                Text(units.load.rawValue).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lift.name), \(value) \(units.load == .kg ? "kilograms" : "pounds"), \(delta(lift, units: units, range: range))")
        .accessibilityAddTraits(.isButton)
    }
}

func isUp(_ lift: ProgressStats.Lift) -> Bool { lift.changeKg > max(1, lift.currentKg * 0.025) }

func delta(_ lift: ProgressStats.Lift, units: Units, range: ProgressRange) -> String {
    guard lift.points.count > 1 else { return "1 workout" }
    let change = units.load(fromKg: lift.changeKg)
    if abs(lift.changeKg) <= max(1, lift.currentKg * 0.025) { return "About the same \(range.since)" }
    return "\(change > 0 ? "+" : "−")\(TrainingMath.number(abs(change), places: 0)) \(units.load.rawValue) \(range.since)"
}

struct Sparkline: View {
    let lift: ProgressStats.Lift
    var body: some View {
        Chart(Array(lift.points.enumerated()), id: \.offset) { k, p in
            LineMark(x: .value("n", k), y: .value("e1RM", lift.trend[k]), series: .value("Stretch", p.segment))
                .foregroundStyle(isUp(lift) ? Palette.text : Palette.chartMark)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .accessibilityHidden(true)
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
            Eyebrow("Work sets per muscle · last 7 days").padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rows) { MuscleRow(row: $0) }
                HStack(spacing: 16) {
                    HStack(spacing: 6) { Rectangle().fill(Palette.chartMark).frame(width: 1, height: 12); Text("10 and 20 sets") }
                    HStack(spacing: 6) { Capsule().fill(Palette.text).frame(width: 3, height: 14); Text("your weekly average") }
                }
                .font(.caption).foregroundStyle(Palette.secondary)
                .accessibilityHidden(true)
            }
            .card(padding: 16)
            Text("Every set except warm-ups. It counts fully for the muscles an exercise mainly works and half for the ones that help. 10–20 a week is a common target for growth.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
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
                    Capsule().fill(Palette.well).frame(height: 12)
                    Capsule().fill(row.thisWeek >= 10 ? Palette.done : Palette.chartMark).frame(width: max(row.thisWeek > 0 ? 6 : 0, x(row.thisWeek)), height: 12)
                    Rectangle().fill(Palette.chartMark).frame(width: 1, height: 18).offset(x: x(10))
                    Rectangle().fill(Palette.chartMark).frame(width: 1, height: 18).offset(x: x(20))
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

// MARK: One lift

struct LiftDetailView: View {
    @Environment(AppModel.self) private var model
    let exerciseId: String
    @State var range: ProgressRange
    @State private var detail: ProgressStats.LiftDetail?
    @State private var selected: Date?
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
        .task(id: range) {
            detail = try? ProgressStats(db: model.db).detail(exerciseId, range: range, today: model.today)
        }
    }

    var name: String { Catalog.shared.exercise(exerciseId)?.name ?? exerciseId }

    /// "Lats · Biceps · 41 workouts"
    func muscles(_ d: ProgressStats.LiftDetail) -> String {
        let m = (Catalog.shared.exercise(exerciseId)?.primary_muscles ?? []).prefix(2)
            .map { $0.replacingOccurrences(of: "_", with: " ").capitalized }
        return (m + ["\(d.lift.workouts) \(d.lift.workouts == 1 ? "workout" : "workouts")"]).joined(separator: " · ")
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
                if let c = chosen {
                    RuleMark(x: .value("Day", cal.date(c.day) ?? .now, unit: .day))
                        .foregroundStyle(Palette.stroke)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            VStack(spacing: 2) {
                                Text("\(show(c.e1rmKg)) \(unit)").font(.subheadline.weight(.bold)).monospacedDigit()
                                Text("\(shortDate(c.day)) · \(show(c.loadKg)) × \(c.reps)").font(.caption).foregroundStyle(Palette.secondary)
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
            Text("Dots: each workout's best set (12 reps or fewer). Line: the best of your last 3 workouts, starting over after 3+ weeks off.\(perHand ? " Weights are per hand." : "") Drag across the chart to read a day.")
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
                     (h.loadKg.map { $0 > 0 ? "at \(show($0)) \(unit) · " : "" } ?? "") + shortDate(h.day))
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
                        HStack {
                            Text(longDate(r.day)).font(.subheadline.weight(.semibold))
                            Spacer()
                            if let e = r.bestE1rmKg { Text("est. \(show(e))").font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary) }
                        }
                        Text(compress(r.sets)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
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
