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

/// How strength and cardio compare with the start of a range (nil: all time). Shared by the
/// Progress card and the Strength and cardio screen, so both say the same thing.
struct TrainingTrend {
    let score: Score?
    let cardio: CardioVolume?
    let range: ProgressRange
    let today: String

    var since: String? { range.start(today: today, calendar: cal) }
    /// Where the chart starts: the range, or all time from the first lift (the first cardio
    /// when there are no lifts), so years of other workouts don't squash the strength line.
    var chartStart: String { since ?? score?.first?.day ?? cardio?.first ?? today }
    var domain: ClosedRange<Date> { (cal.date(chartStart) ?? .now)...(cal.date(today) ?? .now) }

    var strengthPoints: [Score.Point] {
        guard let score else { return [] }
        let shown = score.points.filter { p in since.map { p.day >= $0 } ?? true }
        return shown.isEmpty ? Array(score.points.suffix(1)) : shown
    }

    /// Points since the range began (or since 1,000), and the score it's measured against.
    var strengthChange: (points: Double, base: Double, sinceStart: Bool)? {
        guard let score else { return nil }
        let base = since.flatMap { score.value(on: cal.adding(days: -1, to: $0)) }
        return (score.current - (base ?? Score.start), base ?? Score.start, base == nil)
    }

    /// "+219 in 12 months", "+597 since you started at 1,000".
    var strengthChangeText: (number: String, rest: String)? {
        strengthChange.map { c in
            (c.points >= 0 ? "+\(c.points.scoreText)" : "−\((-c.points).scoreText)",
             c.sinceStart ? " since you started at 1,000" : " in \(range.label)")
        }
    }

    /// "+219, about 16% better than 12 months ago."
    var strengthSentence: String? {
        guard let score, let c = strengthChangeText, let ch = strengthChange else { return nil }
        let pct = (score.current / ch.base - 1) * 100
        let when = ch.sinceStart ? "when you started" : "\(range.label) ago"
        let about = pct >= 0.5 ? "about \(Int(pct.rounded()))% better than \(when)"
            : pct <= -0.5 ? "about \(Int((-pct).rounded()))% below \(when)" : "about the same as \(when)"
        return "\(c.number), \(about)." + (ch.sinceStart ? " Everyone starts at 1,000." : "")
    }

    /// "Down from 41 a week 12 months ago", "Up from 21 a week in January 2025". Nil when
    /// there was no cardio yet to compare with.
    var cardioSentence: String? {
        guard let cardio else { return nil }
        let past: Double, when: String
        if let since {
            guard cardio.first < since else { return nil }
            past = cardio.perWeek(on: cal.adding(days: -1, to: since)); when = "\(range.label) ago"
        } else {
            let start = chartStart
            past = cardio.perWeek(on: cal.adding(days: 27, to: start))
            when = "in " + (cal.date(start)?.formatted(.dateTime.month(.wide).year()) ?? start)
        }
        let now = cardio.current
        if abs(now - past) < 1 { return "About the same as \(when)." }
        if past < 1 { return "Up from none \(when)." }
        return "\(now > past ? "Up" : "Down") from \(Int(past.rounded())) a week \(when)."
    }

    /// Weeks that start inside the chart: the week holding its first day starts before it and
    /// would draw past the chart's left edge.
    var cardioWeeks: [CardioVolume.Week] { (cardio?.weeks(since: chartStart) ?? []).filter { $0.start >= chartStart } }
}

/// Strength and cardio at the top of Progress, for the Trends range.
struct ScoreCard: View {
    let trend: TrainingTrend
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 52
    @ScaledMetric(relativeTo: .title) private var mid: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Strength and cardio").font(.headline.weight(.heavy)).foregroundStyle(Palette.text)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            if let score = trend.score {
                Text("Strength").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, 8)
                HStack(alignment: .center, spacing: 14) {
                    Text(score.current.scoreText).font(.stamped(big, weight: .black)).foregroundStyle(Palette.text)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    HStack(spacing: 8) {
                        RankPlate(rank: score.rank, height: 32)
                        Text(score.rank.name).font(.subheadline.weight(.bold)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let c = trend.strengthChangeText {
                    (Text(c.number).fontWeight(.heavy) + Text(c.rest).foregroundStyle(Palette.secondary))
                        .font(.subheadline).foregroundStyle(Palette.text)
                }
                ScoreSparkline(points: trend.strengthPoints, domain: trend.domain).frame(height: 48).padding(.top, 8)
            }
            if let cardio = trend.cardio {
                if trend.score != nil { Rectangle().fill(Palette.hairline).frame(height: 1).padding(.vertical, 10) }
                Text("Cardio").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                (Text("\(Int(cardio.current.rounded()))").font(.stamped(mid, weight: .black)) + Text(" min a week").font(.subheadline.weight(.bold)))
                    .foregroundStyle(Palette.text)
                if let line = trend.cardioSentence {
                    Text(line.dropLast()).font(.subheadline).foregroundStyle(Palette.secondary)
                }
                CardioSparkline(weeks: trend.cardioWeeks, domain: trend.domain).frame(height: 32).padding(.top, 8)
            }
        }
        .card(padding: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cardLabel)
        .accessibilityHint("Shows strength and cardio over time")
        .accessibilityAddTraits(.isButton)
    }

    var cardLabel: String {
        var parts: [String] = []
        if let score = trend.score {
            parts.append("Strength \(score.current.scoreText), \(score.rank.name)" + (trend.strengthChangeText.map { ", \($0.number)\($0.rest)" } ?? ""))
        }
        if let cardio = trend.cardio {
            parts.append("Cardio \(Int(cardio.current.rounded())) minutes a week" + (trend.cardioSentence.map { ". \($0.dropLast())" } ?? ""))
        }
        return parts.joined(separator: ". ") + "."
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
    let domain: ClosedRange<Date>
    var body: some View {
        Chart {
            ForEach(stretches(points), id: \.point.id) { p in
                LineMark(x: .value("Day", cal.date(p.point.day) ?? .now), y: .value("Score", p.point.value), series: .value("Stretch", p.stretch))
                    .foregroundStyle(Palette.text).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Day", cal.date(last.day) ?? .now), y: .value("Score", last.value)).foregroundStyle(Palette.text).symbolSize(60)
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain(points, withStart: false))
    }
}

/// Cardio's 4-week line on the Progress card, from zero.
struct CardioSparkline: View {
    let weeks: [CardioVolume.Week]
    let domain: ClosedRange<Date>
    var body: some View {
        Chart {
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Palette.hairline)
            ForEach(weeks) { w in
                LineMark(x: .value("Week", cal.date(w.start) ?? .now), y: .value("Minutes", w.average))
                    .foregroundStyle(Palette.secondary).lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            if let last = weeks.last {
                PointMark(x: .value("Week", cal.date(last.start) ?? .now), y: .value("Minutes", last.average)).foregroundStyle(Palette.secondary).symbolSize(45)
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...max(30, (weeks.map(\.average).max() ?? 0) * 1.1))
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

/// The score's range on a chart, from 1,000 when it's in view (all time) or the range's own low.
func yDomain(_ points: [Score.Point], withStart: Bool = true) -> ClosedRange<Double> {
    let values = points.map(\.value)
    let lo = withStart ? min(Score.start, values.min() ?? Score.start) : (values.min() ?? Score.start)
    let hi = max(lo + 50, values.max() ?? Score.start)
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
    @State private var standing: Standing?
    @ScaledMetric(relativeTo: .largeTitle) private var big: CGFloat = 72
    @ScaledMetric(relativeTo: .largeTitle) private var mid: CGFloat = 44

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let standing {
                    content(TrainingTrend(score: standing.score, cardio: standing.cardio, range: range, today: model.today))
                        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .onChange(of: standing == nil) { // simulator screenshots: -OpenWeightsScrollEnd YES
                if DebugFlags.bool("OpenWeightsScrollEnd") { Task { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
        .screenBackground()
        .navigationTitle("Strength and cardio")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Range", selection: $range) { ForEach(ProgressRange.allCases) { Text($0.label).tag($0) } }
                } label: { Text(range.label).font(.subheadline.weight(.semibold)) }
                    .accessibilityLabel("Range: \(range.label)")
            }
        }
        .task { standing = await model.loadStanding() }
    }

    func content(_ t: TrainingTrend) -> some View {
        let since = t.since.map { cal.adding(days: -1, to: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            if let score = t.score {
                Text("Strength").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary)
                HStack(spacing: 16) {
                    Text(score.current.scoreText).font(.stamped(big, weight: .black)).foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.5)
                    RankPlate(rank: score.rank, height: 48)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("Strength \(score.current.scoreText), \(score.rank.name)")
                Text(score.rank.name).font(.headline).foregroundStyle(Palette.text).padding(.top, 2)
                if let line = t.strengthSentence {
                    Text(line).font(.body).foregroundStyle(Palette.secondary).padding(.top, 6)
                }
            }
            if let cardio = t.cardio {
                Text("Cardio").font(.subheadline.weight(.bold)).foregroundStyle(Palette.secondary).padding(.top, t.score == nil ? 0 : 22)
                (Text("\(Int(cardio.current.rounded()))").font(.stamped(mid, weight: .black)) + Text(" min a week").font(.headline))
                    .foregroundStyle(Palette.text)
                    .accessibilityLabel("Cardio \(Int(cardio.current.rounded())) minutes a week, last 4 weeks")
                if let line = t.cardioSentence {
                    Text(line).font(.body).foregroundStyle(Palette.secondary).padding(.top, 4)
                }
            }

            TrainingChart(trend: t).card(padding: 14, radius: 24).padding(.top, 22)

            if let score = t.score {
                section("Rank")
                RankLadder(score: score).padding(.top, 14)
                if let next = score.rank.next { RankProgress(score: score, next: next).padding(.top, 14) }
                Text("Ranks stay once you reach them.").font(.footnote).foregroundStyle(Palette.secondary).padding(.top, 4)

                let moved = score.byArea(since: since)
                if !moved.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        section("What moved strength")
                        Spacer()
                        Text(range.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
                    MovedRows(rows: moved).padding(.top, 8)
                }
            }

            if let cardio = t.cardio {
                let kinds = cardio.byKind(since: t.since ?? t.chartStart)
                if !kinds.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        section("Cardio by type")
                        Spacer()
                        Text(range.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
                    MinuteRows(rows: kinds).padding(.top, 8)
                }
            }

            if let score = t.score {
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
            }

            section("How it works")
            VStack(alignment: .leading, spacing: 10) {
                bullet("Strength follows your estimated 1-rep max on every lift, weighted by what you train most. Everyone starts at 1,000; 1,100 means 10% stronger.")
                bullet("A lift you haven’t done in 12 weeks stops counting. Time off holds for 3 weeks, then slips at most 1% a week.")
                bullet("Cardio is your minutes a week over the last 4 weeks: runs, rides, rows, elliptical, and walks if you bring them in.")
                bullet("Runs and rides never change your strength score. Workouts you leave out of a trend don’t count.")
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

/// Strength on top, cardio below, on the same dates (like price and volume).
struct TrainingChart: View {
    let trend: TrainingTrend

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if trend.score != nil {
                ScoreChart(points: trend.strengthPoints, best: trend.score?.best, domain: trend.domain,
                           fromStart: trend.since == nil, axis: trend.cardio == nil)
                    .frame(height: trend.cardio == nil ? 230 : 190)
            }
            if trend.cardio != nil {
                Text("Cardio, minutes a week").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                    .padding(.top, trend.score == nil ? 0 : 18).padding(.bottom, 4)
                CardioChart(weeks: trend.cardioWeeks, domain: trend.domain).frame(height: trend.score == nil ? 200 : 104)
            }
        }
    }
}

/// Weekly minutes as bars, the 4-week average as a line, and a 60-minute mark for scale.
struct CardioChart: View {
    let weeks: [CardioVolume.Week]
    let domain: ClosedRange<Date>

    var body: some View {
        // Scaled to the average, so one long ride doesn't flatten every other week; it runs off the top.
        let top = max(70, min(weeks.map(\.minutes).max() ?? 0, (weeks.map(\.average).max() ?? 0) * 1.8))
        Chart {
            ForEach(weeks) { w in
                BarMark(x: .value("Week", cal.date(w.start) ?? .now, unit: .weekOfYear), y: .value("Minutes", w.minutes))
                    .foregroundStyle(Palette.chartMark).cornerRadius(1.5)
            }
            RuleMark(y: .value("Scale", 60)).foregroundStyle(Palette.stroke).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text("60 min").font(.caption2.weight(.semibold)).foregroundStyle(Palette.secondary)
                }
            // A halo in the card's colour keeps the line clear of the bars.
            ForEach(weeks) { w in
                LineMark(x: .value("Week", cal.date(w.start) ?? .now), y: .value("Minutes", w.average), series: .value("Line", "halo"))
                    .foregroundStyle(Palette.surface).lineStyle(StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            }
            ForEach(weeks) { w in
                LineMark(x: .value("Week", cal.date(w.start) ?? .now), y: .value("Minutes", w.average), series: .value("Line", "average"))
                    .foregroundStyle(Palette.secondary).lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            if let last = weeks.last {
                PointMark(x: .value("Week", cal.date(last.start) ?? .now), y: .value("Minutes", last.average)).foregroundStyle(Palette.secondary).symbolSize(60)
            }
        }
        .chartYScale(domain: 0...top)
        .chartPlotStyle { $0.clipped() }
        .chartYAxis(.hidden)
        .chartXScale(domain: domain)
        .chartXAxis { DateAxis(from: weeks.first?.start, to: weeks.last?.start).marks }
        .accessibilityChartDescriptor(CardioDescriptor(weeks: weeks))
    }
}

struct CardioDescriptor: AXChartDescriptorRepresentable {
    let weeks: [CardioVolume.Week]
    func makeChartDescriptor() -> AXChartDescriptor {
        let x = AXCategoricalDataAxisDescriptor(title: "Week", categoryOrder: weeks.map(\.start))
        let y = AXNumericDataAxisDescriptor(title: "Minutes a week", range: 0...max(60, weeks.map(\.minutes).max() ?? 60), gridlinePositions: [60]) { "\(Int($0)) minutes" }
        let done = AXDataSeriesDescriptor(name: "Minutes that week", isContinuous: false, dataPoints: weeks.map { .init(x: $0.start, y: $0.minutes) })
        let avg = AXDataSeriesDescriptor(name: "4-week average", isContinuous: true, dataPoints: weeks.map { .init(x: $0.start, y: $0.average) })
        return AXChartDescriptor(title: "Cardio, minutes a week", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [done, avg])
    }
}

/// "Elliptical ▬▬▬ 423 min".
struct MinuteRows: View {
    let rows: [CardioVolume.Kind]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let top = max(1, rows.map(\.minutes).max() ?? 1)
        VStack(spacing: 0) {
            ForEach(rows) { r in
                let label = Text(r.name).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                let value = Text("\(Int(r.minutes.rounded()).formatted()) min").font(.body.weight(.heavy)).foregroundStyle(Palette.text).monospacedDigit()
                let bar = GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.raised)
                        Capsule().fill(Palette.text).frame(width: max(6, g.size.width * r.minutes / top))
                    }
                }
                .frame(height: 8)
                Group {
                    if type.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) { HStack { label; Spacer(); value }; bar }
                    } else {
                        HStack(spacing: 10) { label.frame(width: 96, alignment: .leading); bar; value.frame(width: 84, alignment: .trailing) }
                    }
                }
                .padding(.vertical, 10)
                .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.name), \(Int(r.minutes.rounded())) minutes")
            }
        }
    }
}

func longDay(_ day: String) -> String {
    cal.date(day)?.formatted(.dateTime.month(.abbreviated).day().year()) ?? day
}

struct ScoreChart: View {
    let points: [Score.Point]
    let best: Score.Point?
    let domain: ClosedRange<Date>
    /// All time: 1,000 is in view, with its line.
    var fromStart = true
    var axis = true

    /// A rank's label goes at the end of its line the score is farther from, so it never sits on the line.
    func labelSide(_ threshold: Double) -> Alignment {
        guard let a = points.first?.value, let b = points.last?.value else { return .leading }
        return abs(a - threshold) >= abs(b - threshold) ? .leading : .trailing
    }

    var body: some View {
        let y = yDomain(points, withStart: fromStart)
        Chart {
            ForEach(Score.Rank.allCases.dropFirst().filter { y.contains($0.threshold) }) { r in
                RuleMark(y: .value("Rank", r.threshold)).foregroundStyle(Palette.stroke).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                    .annotation(position: .top, alignment: labelSide(r.threshold), spacing: 2) {
                        Text("\(r.short) \(r.threshold.scoreText)").font(.caption2.weight(.semibold)).foregroundStyle(Palette.secondary)
                    }
            }
            if fromStart {
                RuleMark(y: .value("Start", Score.start)).foregroundStyle(Palette.secondary).lineStyle(StrokeStyle(lineWidth: 1.3, dash: [4, 4]))
            }
            ForEach(stretches(points), id: \.point.id) { p in
                LineMark(x: .value("Day", cal.date(p.point.day) ?? .now), y: .value("Score", p.point.value), series: .value("Stretch", p.stretch))
                    .foregroundStyle(Palette.text).lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            if let best, points.contains(where: { $0.day == best.day }), best.value > (points.last?.value ?? 0) + 0.5 {
                PointMark(x: .value("Day", cal.date(best.day) ?? .now), y: .value("Score", best.value))
                    .symbol { Circle().fill(Palette.best).overlay(Circle().stroke(Palette.onBest, lineWidth: 1.5)).frame(width: 13, height: 13) }
                    .annotation(position: .top, spacing: 4) {
                        Text("Best \(best.value.scoreText)").font(.caption.weight(.heavy)).foregroundStyle(Palette.text)
                    }
            }
            if let last = points.last {
                PointMark(x: .value("Day", cal.date(last.day) ?? .now), y: .value("Score", last.value)).foregroundStyle(Palette.text).symbolSize(110)
            }
        }
        .chartYScale(domain: y)
        .chartYAxis(.hidden)
        .chartXScale(domain: domain)
        .chartXAxis { if axis { DateAxis(from: points.first?.day, to: points.last?.day).marks } }
        .accessibilityChartDescriptor(ScoreDescriptor(points: points))
    }
}

/// Date labels along a chart: about four across, whatever the span. Months up to two years
/// ("Jan 2026, Apr, Jul": the year on the first label and each January when the span crosses
/// a year, never "Jan 26", which reads as a day), then whole years.
struct DateAxis {
    let component: Calendar.Component
    let count: Int
    let withYears: Bool

    init(from a: String?, to b: String?) {
        let days = a.flatMap { a in b.map { cal.days(from: a, to: $0) } } ?? 0
        let months = max(1, days / 30)
        if months <= 24 {
            component = .month
            count = [1, 2, 3, 6].first { months / $0 <= 4 } ?? 6
            withYears = Set([a, b].compactMap { $0?.prefix(4) }).count > 1
        } else {
            component = .year
            count = [1, 2, 3, 5, 10].first { days / 365 / $0 <= 4 } ?? 10
            withYears = true
        }
    }

    func label(_ d: Date, first: Bool) -> String {
        if component == .year { return d.formatted(.dateTime.year()) }
        let january = Calendar.current.component(.month, from: d) == 1
        return withYears && (first || january) ? d.formatted(.dateTime.month(.abbreviated).year()) : d.formatted(.dateTime.month(.abbreviated))
    }

    var marks: some AxisContent {
        // .aligned keeps a label at either edge inside the chart instead of cut off.
        AxisMarks(preset: .aligned, values: .stride(by: component, count: count)) { value in
            AxisValueLabel { Text(value.as(Date.self).map { label($0, first: value.index == 0) } ?? "").foregroundStyle(Palette.secondary) }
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
