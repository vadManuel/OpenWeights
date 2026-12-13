import Charts
import OpenWeightsKit
import SwiftUI

struct ScoreRoute: Hashable {}
struct AwardsRoute: Hashable {}

private let cal = LocalCalendar(timeZone: .current)

extension Double {
    /// "1,436".
    var scoreText: String { Int(rounded()).formatted(.number.grouping(.automatic)) }
}

// MARK: Progress tab cards

/// The score at the top of Progress: the number, the rank plate, how far from the start.
struct ScoreCard: View {
    let score: Score
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 56

    var body: some View {
        let up = score.current - Score.start
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Score").font(.headline.weight(.heavy)).foregroundStyle(Palette.text)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            HStack(alignment: .center, spacing: 14) {
                Text(score.current.scoreText).font(.stamped(big, weight: .black)).foregroundStyle(Palette.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 8) {
                    RankPlate(rank: score.rank, height: 34)
                    Text(score.rank.name).font(.subheadline.weight(.bold)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                }
            }
            (Text(up >= 0 ? "+\(up.scoreText)" : "−\((-up).scoreText)").fontWeight(.heavy)
             + Text(" since you started at 1,000").foregroundStyle(Palette.secondary))
                .font(.subheadline).foregroundStyle(Palette.text)
            ScoreSparkline(points: score.points).frame(height: 54).padding(.top, 8)
            HStack {
                Text("Since you started")
                Spacer()
                Text("Now")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
            if let next = score.rank.next {
                RankProgress(score: score, next: next).padding(.top, 8)
            }
        }
        .card(padding: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Score \(score.current.scoreText), \(score.rank.name). \(up >= 0 ? "Up" : "Down") \(abs(up).scoreText) since you started at 1,000.")
        .accessibilityHint("Shows your score over time")
        .accessibilityAddTraits(.isButton)
    }
}

struct RankProgress: View {
    let score: Score
    let next: Score.Rank

    var body: some View {
        let from = score.rank.threshold
        let f = max(0, min(1, (score.current - from) / (next.threshold - from)))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.raised)
                    Capsule().fill(Palette.text).frame(width: max(8, g.size.width * f))
                }
            }
            .frame(height: 8)
            HStack {
                Text("\(max(0, next.threshold - score.current).scoreText) to \(next.name)")
                Spacer()
                if let best = score.best, best.value > score.current + 0.5 { Text("Best \(best.value.scoreText)") }
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
        }
    }
}

struct ScoreSparkline: View {
    let points: [Score.Point]
    var body: some View {
        Chart {
            RuleMark(y: .value("Start", Score.start)).foregroundStyle(Palette.secondary).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            ForEach(stretches(points), id: \.point.id) { p in
                LineMark(x: .value("Day", cal.date(p.point.day) ?? .now), y: .value("Score", p.point.value), series: .value("Stretch", p.stretch))
                    .foregroundStyle(Palette.text).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Day", cal.date(last.day) ?? .now), y: .value("Score", last.value)).foregroundStyle(Palette.text).symbolSize(60)
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartYScale(domain: yDomain(points))
    }
}

/// The line's stretches: workouts only, broken where 3+ weeks passed without one, so time off
/// shows as a gap in the line.
func stretches(_ points: [Score.Point]) -> [(point: Score.Point, stretch: Int)] {
    var out: [(Score.Point, Int)] = []
    var n = 0
    for p in points where p.workout {
        if let last = out.last, cal.days(from: last.0.day, to: p.day) > 21 { n += 1 }
        out.append((p, n))
    }
    return out.map { (point: $0.0, stretch: $0.1) }
}

func yDomain(_ points: [Score.Point]) -> ClosedRange<Double> {
    let lo = min(Score.start, points.map(\.value).min() ?? Score.start)
    let hi = max(Score.start + 50, points.map(\.value).max() ?? Score.start)
    let pad = (hi - lo) * 0.08
    return (lo - pad)...(hi + pad)
}

/// The awards on Progress: how many, the latest (one per shape), and the closest next one.
struct AwardsCard: View {
    let standing: Standing

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Awards").font(.headline.weight(.heavy)).foregroundStyle(Palette.text)
                Spacer()
                Text("\(standing.earned) of \(standing.total)").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            if standing.recent.isEmpty {
                Text("Your first one comes with your first workout.").font(.subheadline).foregroundStyle(Palette.secondary)
            } else {
                HStack(alignment: .bottom) {
                    ForEach(standing.recent) { a in
                        AwardArt(a, size: 62).frame(maxWidth: .infinity)
                    }
                    ForEach(0..<(4 - standing.recent.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
            }
            if let next = standing.nextUp.first, let tier = next.next {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                HStack {
                    (Text("Closest: ").foregroundStyle(Palette.secondary) + Text(tier.title)).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(progressLine(next)).font(.subheadline.weight(.heavy))
                }
                .foregroundStyle(Palette.text)
            }
        }
        .card(padding: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Awards, \(standing.earned) of \(standing.total) earned."
                            + (standing.nextUp.first.flatMap { a in a.next.map { " Closest: \($0.title), \(progressLine(a))." } } ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// "3 of 26", "61 of 100 mi".
func progressLine(_ a: Award) -> String {
    guard let n = a.next else { return a.progressText }
    switch a.id {
    case "streak": return "\(Int(a.progress)) of \(Int(n.threshold))"
    case "plates", "dumbbell", "longrun", "hold", "moved", "foot": return a.progressText.replacingOccurrences(of: "best ", with: "") + " of " + n.mark
    default: return "\(Int(a.progress)) of \(n.mark.replacingOccurrences(of: "×", with: ""))"
    }
}

// MARK: Score screen

struct ScoreView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("score.range") private var range: ProgressRange = .all
    @State private var score: Score?
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 72

    var body: some View {
        ScrollView {
            if let score { content(score).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32) }
        }
        .screenBackground()
        .navigationTitle("Score")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Range", selection: $range) { ForEach(ProgressRange.allCases) { Text($0.label).tag($0) } }
                } label: { Text(range.label).font(.subheadline.weight(.semibold)) }
                    .accessibilityLabel("Range: \(range.label)")
            }
        }
        .task { score = await model.loadStanding().score }
    }

    func content(_ score: Score) -> some View {
        let since = range.start(today: model.today, calendar: cal)
        let shown = score.points.filter { p in since.map { p.day >= $0 } ?? true }
        // Against the range's first day when there's a score before it; else against the start.
        let base = since.flatMap { score.value(on: cal.adding(days: -1, to: $0)) }
        let pct = (score.current / (base ?? Score.start) - 1) * 100
        let ago = "\(range.label) ago"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Text(score.current.scoreText).font(.stamped(big, weight: .black)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.5)
                RankPlate(rank: score.rank, height: 48)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Score \(score.current.scoreText), \(score.rank.name)")
            Text(score.rank.name).font(.headline).foregroundStyle(Palette.text).padding(.top, 2)
            Text(base != nil
                 ? (pct >= 0.5 ? "About \(Int(pct.rounded()))% better than \(ago)."
                    : pct <= -0.5 ? "About \(Int((-pct).rounded()))% below \(ago)."
                    : "About the same as \(ago).")
                 : pct >= 0.5 ? "About \(Int(pct.rounded()))% better than when you started. Everyone starts at 1,000."
                 : pct <= -0.5 ? "About \(Int((-pct).rounded()))% below where you started. Everyone starts at 1,000."
                 : "Right where you started. Everyone starts at 1,000.")
                .font(.body).foregroundStyle(Palette.secondary).padding(.top, 8)

            ScoreChart(points: shown.isEmpty ? Array(score.points.suffix(1)) : shown, best: score.best)
                .frame(height: 230).card(padding: 14, radius: 24).padding(.top, 22)

            section("Rank")
            RankLadder(score: score).padding(.top, 14)
            if let next = score.rank.next { RankProgress(score: score, next: next).padding(.top, 14) }
            Text("Ranks stay once you reach them.").font(.footnote).foregroundStyle(Palette.secondary).padding(.top, 4)

            let moved = score.byArea(since: since.map { cal.adding(days: -1, to: $0) })
            if !moved.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    section("What moved it")
                    Spacer()
                    Text(range.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                }
                MovedRows(rows: moved).padding(.top, 8)
            }

            let ms = score.milestones.reversed()
            section("Milestones")
            VStack(spacing: 0) {
                ForEach(Array(ms.enumerated()), id: \.offset) { _, m in
                    HStack {
                        Text(m.rank == .bar ? "Started" : m.rank.name).font(.body.weight(.bold))
                        Spacer()
                        Text("\(m.rank.threshold.scoreText) · \(longDay(m.day))").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    .foregroundStyle(Palette.text).padding(.vertical, 11)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 6)

            section("How it works")
            VStack(alignment: .leading, spacing: 10) {
                bullet("It follows your estimated 1-rep max on every lift, and your pace on runs and rows, weighted by what you train most.")
                bullet("1,100 means 10% better than when you started.")
                bullet("Time off: it holds for 3 weeks, then slips at most 1% a week until you're back.")
                bullet("Workouts you leave out of a trend don't count.")
            }
            .padding(.top, 10)
        }
    }

    func section(_ s: String) -> some View {
        Text(s).font(.title3.bold()).foregroundStyle(Palette.text).padding(.top, 30).accessibilityAddTraits(.isHeader)
    }

    func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(Palette.secondary)
            Text(s).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

func longDay(_ day: String) -> String {
    cal.date(day)?.formatted(.dateTime.month(.abbreviated).day().year()) ?? day
}

struct ScoreChart: View {
    let points: [Score.Point]
    let best: Score.Point?

    var body: some View {
        Chart {
            ForEach(Score.Rank.allCases.dropFirst().filter { yDomain(points).contains($0.threshold) }) { r in
                RuleMark(y: .value("Rank", r.threshold)).foregroundStyle(Palette.hairline)
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("\(r.short) \(r.threshold.scoreText)").font(.caption2.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
            }
            RuleMark(y: .value("Start", Score.start)).foregroundStyle(Palette.secondary).lineStyle(StrokeStyle(lineWidth: 1.3, dash: [4, 4]))
            ForEach(stretches(points), id: \.point.id) { p in
                LineMark(x: .value("Day", cal.date(p.point.day) ?? .now), y: .value("Score", p.point.value), series: .value("Stretch", p.stretch))
                    .foregroundStyle(Palette.text).lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            if let best, points.contains(where: { $0.day == best.day }), best.value > (points.last?.value ?? 0) + 0.5 {
                PointMark(x: .value("Day", cal.date(best.day) ?? .now), y: .value("Score", best.value))
                    .symbol { Circle().fill(Palette.best).overlay(Circle().stroke(Palette.onBest, lineWidth: 1.5)).frame(width: 13, height: 13) }
                    .annotation(position: .leading, spacing: 6) {
                        Text("Best \(best.value.scoreText)").font(.caption.weight(.heavy)).foregroundStyle(Palette.text)
                    }
            }
            if let last = points.last {
                PointMark(x: .value("Day", cal.date(last.day) ?? .now), y: .value("Score", last.value)).foregroundStyle(Palette.text).symbolSize(110)
            }
        }
        .chartYScale(domain: yDomain(points))
        .chartYAxis(.hidden)
        .chartXAxis { DateAxis(from: points.first?.day, to: points.last?.day).marks }
        .accessibilityChartDescriptor(ScoreDescriptor(points: points))
    }
}

/// Date labels along a chart: about four across, whatever the span. Months up to two years,
/// then whole years, so ten years of Apple Health history doesn't pile labels on each other.
struct DateAxis {
    let component: Calendar.Component
    let count: Int
    let format: Date.FormatStyle

    init(from a: String?, to b: String?) {
        let days = a.flatMap { a in b.map { cal.days(from: a, to: $0) } } ?? 0
        let months = max(1, days / 30)
        if months <= 24 {
            component = .month
            count = [1, 2, 3, 6].first { months / $0 <= 4 } ?? 6
            // A year on each label once they're far apart, or the span crosses into another year.
            let years = Set([a, b].compactMap { $0?.prefix(4) })
            format = count >= 3 || years.count > 1 ? .dateTime.month(.abbreviated).year(.twoDigits) : .dateTime.month(.abbreviated)
        } else {
            component = .year
            count = [1, 2, 3, 5, 10].first { days / 365 / $0 <= 4 } ?? 10
            format = .dateTime.year()
        }
    }

    var marks: some AxisContent {
        // .aligned keeps a label at either edge inside the chart instead of cut off.
        AxisMarks(preset: .aligned, values: .stride(by: component, count: count)) {
            AxisValueLabel(format: format).foregroundStyle(Palette.secondary)
        }
    }
}

struct ScoreDescriptor: AXChartDescriptorRepresentable {
    let points: [Score.Point]
    func makeChartDescriptor() -> AXChartDescriptor {
        let d = yDomain(points)
        let x = AXCategoricalDataAxisDescriptor(title: "Day", categoryOrder: points.map(\.day))
        let y = AXNumericDataAxisDescriptor(title: "Score", range: d.lowerBound...d.upperBound, gridlinePositions: [Score.start]) { $0.scoreText }
        let series = AXDataSeriesDescriptor(name: "Score", isContinuous: true, dataPoints: points.map { .init(x: $0.day, y: $0.value) })
        return AXChartDescriptor(title: "Score over time", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
    }
}

struct RankLadder: View {
    let score: Score
    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Score.Rank.allCases) { r in
                let got = (score.best?.value ?? Score.start) >= r.threshold - 0.5
                let current = r == score.rank
                VStack(spacing: 6) {
                    RankPlate(rank: r, height: 52, locked: !got)
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(current ? Palette.text : .clear, lineWidth: 2.5))
                    Text(r.short).font(.caption.weight(current ? .heavy : .semibold)).foregroundStyle(got ? Palette.text : Palette.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(r.threshold.scoreText).font(.caption2).foregroundStyle(Palette.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.name), \(r.threshold.scoreText). \(current ? "Your rank" : got ? "Reached" : "Not yet")")
            }
        }
    }
}

struct MovedRows: View {
    let rows: [Score.Change]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let top = max(1, rows.map { abs($0.points) }.max() ?? 1)
        VStack(spacing: 0) {
            ForEach(rows) { r in
                let label = Text(r.name).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                let value = Text(r.points >= 0 ? "+\(r.points.scoreText)" : "−\((-r.points).scoreText)").font(.body.weight(.heavy)).foregroundStyle(Palette.text)
                Group {
                    if type.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) { HStack { label; Spacer(); value }; bar(r.points / top) }
                    } else {
                        HStack(spacing: 10) { label.frame(width: 70, alignment: .leading); bar(r.points / top); value.frame(width: 52, alignment: .trailing) }
                    }
                }
                .padding(.vertical, 10)
                .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.name), \(r.points >= 0 ? "plus" : "minus") \(abs(r.points).scoreText)")
            }
        }
    }

    func bar(_ f: Double) -> some View {
        GeometryReader { g in
            let half = g.size.width / 2
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.secondary).frame(width: 1.5, height: 22).position(x: half, y: 7)
                RoundedRectangle(cornerRadius: 3).fill(f >= 0 ? Palette.text : Palette.chartMark)
                    .frame(width: max(3, half * abs(f)), height: 14)
                    .position(x: f >= 0 ? half + half * abs(f) / 2 : half - half * abs(f) / 2, y: 7)
            }
        }
        .frame(height: 14)
    }
}
