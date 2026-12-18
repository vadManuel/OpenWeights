import OpenWeightsKit
import SwiftUI

/// A workout's numbers, the same wherever a finished workout is shown: minutes, then distance
/// (a run or a row with no sets) or sets, effort, and calories when known.
struct WorkoutStatsRow: View {
    @Environment(AppModel.self) private var model
    let minutes: Int?
    let sets: Int
    var meters: Double = 0
    let effort: Double?
    var kcal: Int? = nil
    /// Measured by a wearable, not estimated.
    var kcalMeasured = false
    /// A stretch session: its stretches stand in for sets, and there's no effort.
    var stretches: Int? = nil

    var body: some View {
        StatsRow {
            Stat(value: minutes.map { "\($0)" } ?? "–", label: "min")
            if let stretches {
                Stat(value: "\(stretches)", label: stretches == 1 ? "stretch" : "stretches")
            } else if sets == 0 && meters > 0 {
                let km = model.units.distance == .km
                Stat(value: TrainingMath.number(meters / (km ? 1000 : 1609.344), places: 1), label: km ? "km" : "mi")
            } else {
                Stat(value: "\(sets)", label: sets == 1 ? "set" : "sets")
            }
            if stretches == nil { Stat(value: effort.map { "\(TrainingMath.number($0))/10" } ?? "–", label: "effort") }
            if let kcal { Stat(value: kcal.formatted(), label: kcalMeasured ? "kcal" : "kcal, est.") }
        }
    }
}
