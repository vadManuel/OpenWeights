import GRDB
import OpenWeightsKit
import SwiftUI

// Personal bests and the awards a workout earned: on History rows, in the workout, at the end of
// a workout. Canvas page "Bests, and where awards were earned".

/// Opens a workout by id (from an award, or the end of a workout).
struct SessionRoute: Hashable { let id: String }

struct SessionRouteView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var session: WorkoutSession?
    @State private var looked = false

    var body: some View {
        Group {
            if let session {
                SessionDetail(session: session, gymName: model.gyms.first { $0.id == session.gymId }?.name)
            } else if looked {
                ContentUnavailableView("Workout deleted", systemImage: "trash", description: Text("It's no longer in History."))
                    .screenBackground()
            }
        }
        .task {
            session = try? await model.db.writer.read { [id] in try WorkoutSession.fetchOne($0, key: id) }
            looked = true
        }
    }
}

extension AppModel {
    /// Shows a workout in Progress, over whatever is open there.
    func openWorkout(_ id: String) {
        celebration = nil
        tab = .progress
        progressPath.append(SessionRoute(id: id))
    }
}

extension Standing {
    /// The award tiers a workout earned, rarest last.
    func earned(in sessionId: String) -> [(award: Award, tier: Int)] {
        var out: [(award: Award, tier: Int)] = []
        for a in awards where !a.hidden {
            for (i, id) in a.earnedIn.enumerated() where id == sessionId { out.append((a, i)) }
        }
        return out.sorted { $0.tier < $1.tier }
    }
}

/// How a best reads, in the user's units.
struct BestText {
    let units: Units

    func load(_ kg: Double) -> String { "\(TrainingMath.number(units.load(fromKg: kg))) \(units.load.rawValue)" }
    var km: Bool { units.distance == .km }
    func distance(_ m: Double) -> String { "\(TrainingMath.number(m / (km ? 1000 : 1609.344), places: 1)) \(km ? "km" : "mi")" }
    func clock(_ s: Double) -> String { Duration.seconds(Int(s.rounded())).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    func minutes(_ s: Double) -> String { s >= 3600 ? "\(Int(s) / 3600) h \(Int(s) % 3600 / 60) min" : "\(Int((s / 60).rounded())) min" }
    /// Seconds per km, shown per km or per mile.
    func pace(_ sPerKm: Double) -> String { "\(clock(km ? sPerKm : sPerKm * 1.609344)) /\(km ? "km" : "mi")" }

    /// The row's title: the lift or cardio's name, or what the workout did.
    func title(_ b: Best) -> String {
        switch b.kind {
        case .heaviest, .e1rm, .reps, .hold, .firstTime: ExerciseName.plain(b.name)
        case .distance, .duration: "Longest \(b.name.lowercased())"
        case .pace5k: "Fastest 5K pace"
        case .pace10k: "Fastest 10K pace"
        case .volume: "Most weight moved"
        case .strengthHigh: "New strength high"
        }
    }

    /// "Heaviest: 225 lb × 5, was 215 lb".
    func line(_ b: Best) -> String {
        let was = b.previous
        switch b.kind {
        case .heaviest: return "Heaviest: \(load(b.value)) × \(b.reps ?? 0)" + (was.map { ", was \(load($0))" } ?? "")
        case .e1rm: return "Best est. 1RM: \(load(b.value))" + (was.map { ", was \(load($0))" } ?? "")
        case .reps:
            let at = (b.loadKg ?? 0) > 0 ? " at \(load(b.loadKg!))" : ""
            return "Most reps\(at): \(Int(b.value))" + (was.map { ", was \(Int($0))" } ?? "")
        case .hold: return "Longest hold: \(clock(b.value))" + (was.map { ", was \(clock($0))" } ?? "")
        case .distance: return distance(b.value) + (was.map { ", was \(distance($0))" } ?? "")
        case .duration: return minutes(b.value) + (was.map { ", was \(minutes($0))" } ?? "")
        case .pace5k, .pace10k: return pace(b.value) + (was.map { ", was \(pace($0))" } ?? "")
        case .volume: return load(b.value) + (was.map { ", was \(load($0))" } ?? "")
        case .strengthHigh: return b.value.scoreText + (was.map { ", was \($0.scoreText)" } ?? "")
        case .firstTime: return "First time"
        }
    }

    /// The pill on a History row: the best's name when there's one ("Longest run"), else a count.
    func pill(_ bests: [Best]) -> String? {
        let shown = bests.filter(\.headline)
        guard let one = shown.first else { return nil }
        if shown.count > 1 { return "\(shown.count) bests" }
        switch one.kind {
        case .heaviest, .e1rm, .reps, .hold: return "New best"
        default: return title(one)
        }
    }
}

/// Under a History row: up to three award icons, +n more awards, then the bests pill.
struct EarnedStrip: View {
    let awards: [(award: Award, tier: Int)]
    let bests: [Best]
    let units: Units
    @ScaledMetric(relativeTo: .footnote) private var icon: CGFloat = 20
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let pill = BestText(units: units).pill(bests)
        if !awards.isEmpty || pill != nil {
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                if !awards.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(awards.suffix(3).enumerated()), id: \.offset) { _, e in
                            AwardArt(e.award, tier: e.award.tiers[e.tier], earned: true, size: icon)
                        }
                        if awards.count > 3 {
                            Text("+\(awards.count - 3)").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                        }
                    }
                }
                if let pill { TapeTag(pill, .best) }
            }
            .padding(.top, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label(pill))
        }
    }

    func label(_ pill: String?) -> String {
        let n = bests.filter(\.headline).count
        var parts: [String] = []
        if !awards.isEmpty { parts.append(awards.count == 1 ? "Award: \(awards[0].award.tiers[awards[0].tier].title)" : "\(awards.count) awards") }
        if n == 1, let pill { parts.append(pill == "New best" ? "a new best" : "new best: \(pill)") } else if n > 1 { parts.append("\(n) new bests") }
        return parts.joined(separator: ", ")
    }
}

/// "Earned in this workout": its awards, then bests that belong to the workout rather than one
/// lift (lift bests sit on their exercise).
struct EarnedSection: View {
    let awards: [(award: Award, tier: Int)]
    let bests: [Best]
    let units: Units
    @State private var open: Award?

    var body: some View {
        let text = BestText(units: units)
        let whole = bests.filter { ![.heaviest, .e1rm, .reps, .hold, .firstTime].contains($0.kind) }
        if !awards.isEmpty || !whole.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Earned in this workout").font(.title3.bold()).foregroundStyle(Palette.text).padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(awards.enumerated()), id: \.offset) { _, e in
                    let tier = e.award.tiers[e.tier]
                    Button { open = e.award } label: {
                        HStack(spacing: 12) {
                            AwardArt(e.award, tier: tier, earned: true, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tier.title).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                                Text("\(tier.metal.rawValue.capitalized), \(e.award.group.rawValue)").font(.subheadline).foregroundStyle(Palette.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                        }
                        .padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
                        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the award")
                }
                ForEach(whole) { b in
                    HStack(spacing: 12) {
                        TapeTag("Best", .best)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text.title(b)).font(.body.weight(.bold)).foregroundStyle(Palette.text)
                            Text(text.line(b)).font(.subheadline).foregroundStyle(Palette.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8).frame(minHeight: 56)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("New best, \(text.title(b)), \(text.line(b).replacingOccurrences(of: " × ", with: " for "))")
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
            }
            .sheet(item: $open) { AwardSheet(award: $0) }
        }
    }
}
