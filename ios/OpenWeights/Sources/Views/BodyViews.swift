import GRDB
import OpenWeightsKit
import SwiftUI

// Body data for calorie estimates (#12): sex, birth year, height, weight and tape
// measurements, all optional. Without the first four there are no calories, and the app
// says what's missing instead of guessing.

/// Lengths in the user's units: inches with pounds, else centimetres.
extension Units {
    var lengthUnit: String { body_weight == .lb ? "in" : "cm" }
    func cm(fromLength v: Double) -> Double { body_weight == .lb ? v * 2.54 : v }
    func length(fromCm cm: Double) -> Double { body_weight == .lb ? cm / 2.54 : cm }
    func kg(fromBodyWeight v: Double) -> Double { body_weight == .kg ? v : v * Units.kgPerLb }
    /// "5 ft 10 in" or "178 cm".
    func height(_ cm: Double) -> String {
        guard body_weight == .lb else { return "\(Int(cm.rounded())) cm" }
        let inches = Int((cm / 2.54).rounded())
        return "\(inches / 12) ft \(inches % 12) in"
    }
}

extension Calories.Need {
    var words: String {
        switch self { case .sex: "sex"; case .age: "birth year"; case .height: "height"; case .weight: "weight" }
    }
}

extension AppModel {
    /// What calories still need, as of today.
    var caloriesMissing: [Calories.Need] { (try? db.writer.read { try Calories.missing($0, on: today) }) ?? [] }

    /// "height and birth year", "sex, height and weight".
    func missingWords(_ needs: [Calories.Need]) -> String {
        let w = needs.map(\.words)
        return w.count <= 1 ? (w.first ?? "") : w.dropLast().joined(separator: ", ") + " and " + w.last!
    }

    func latestMetric(_ type: String) -> BodyMetric? {
        try? db.writer.read { try BodyMetric.filter(Column("type") == type).order(Column("date").desc).fetchOne($0) }
    }

    func setProfile(_ change: (inout Profile) -> Void) {
        var p = profile
        change(&p)
        try? db.setSetting(.profile, p)
        // Height or sex can change the tape body-fat estimate.
        try? db.writer.write { try Calories.updateTapeBodyFat($0, on: today) }
        reload()
        Task { await syncNow() }
    }

    func logWeight(_ value: Double) {
        try? db.saveWeight(kg: units.kg(fromBodyWeight: value), on: today)
        message = "Weight saved"
        reload()
        Task { await syncNow() }
    }

    /// Lengths in the user's units.
    func saveMeasurements(neck: Double?, waist: Double?, hips: Double?) {
        try? db.saveMeasurements(neckCm: neck.map(units.cm), waistCm: waist.map(units.cm), hipsCm: hips.map(units.cm), on: today)
        message = "Measurements saved"
        reload()
        Task { await syncNow() }
    }
}

/// Sex, birth year and height, as pickers with "Not set".
struct BodyBasicsRows: View {
    @Environment(AppModel.self) private var model
    @Binding var sex: String?
    @Binding var birthYear: Int?
    @Binding var heightCm: Double?
    /// Onboarding passes the units just chosen; elsewhere the user's.
    var units: Units? = nil

    var body: some View {
        let units = units ?? model.units
        row("Sex") {
            Picker("Sex", selection: $sex) {
                Text("Not set").tag(String?.none)
                Text("Female").tag(String?.some("female"))
                Text("Male").tag(String?.some("male"))
            }
        }
        row("Born") {
            Picker("Born", selection: $birthYear) {
                Text("Not set").tag(Int?.none)
                let now = Calendar.current.component(.year, from: .now)
                ForEach((1930...(now - 10)).reversed(), id: \.self) { y in Text(String(y)).tag(Int?.some(y)) }
            }
        }
        row("Height") {
            Picker("Height", selection: Binding(get: { heightCm.map { Int(units.length(fromCm: $0).rounded()) } },
                                                set: { heightCm = $0.map { units.cm(fromLength: Double($0)) } })) {
                Text("Not set").tag(Int?.none)
                if units.body_weight == .lb {
                    ForEach(48...90, id: \.self) { i in Text("\(i / 12) ft \(i % 12) in").tag(Int?.some(i)) }
                } else {
                    ForEach(120...220, id: \.self) { c in Text("\(c) cm").tag(Int?.some(c)) }
                }
            }
        }
    }

    /// A labelled menu picker that reads the same in a Form and in a plain stack.
    func row<P: View>(_ label: String, @ViewBuilder picker: () -> P) -> some View {
        LabeledContent {
            picker().pickerStyle(.menu).labelsHidden()
        } label: {
            Text(label).foregroundStyle(Palette.text)
        }
        .frame(minHeight: 44)
    }
}

/// One tape measurement: what it is, where to measure, and the number.
struct MeasureRow: View {
    let label: String
    let how: String
    let unit: String
    @Binding var value: Double?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(Palette.text)
                Text(how).font(.footnote).foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            NumberWell(unit: unit, value: $value, height: 44).frame(width: 104)
        }
        .padding(.vertical, 2)
    }
}

/// Where to measure, per the US Navy method (women: waist at the narrowest point, plus hips).
enum TapeGuide {
    static let neck = "Just below the Adam’s apple"
    static func waist(_ sex: String?) -> String {
        sex == "female" ? "At the narrowest point" : "At the navel, relaxed, after breathing out"
    }
    static let hips = "At the widest point"
}

/// You › Body.
struct BodyView: View {
    @Environment(AppModel.self) private var model
    @State private var weight: Double?
    @State private var neck: Double?
    @State private var waist: Double?
    @State private var hips: Double?

    var body: some View {
        let missing = model.caloriesMissing
        let unit = model.units.lengthUnit
        Form {
            Section {
                BodyBasicsRows(sex: Binding(get: { model.profile.sex }, set: { v in model.setProfile { $0.sex = v } }),
                               birthYear: Binding(get: { model.profile.birth_year }, set: { v in model.setProfile { $0.birth_year = v } }),
                               heightCm: Binding(get: { model.profile.height_cm }, set: { v in model.setProfile { $0.height_cm = v } }))
            } header: { Text("About you") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(missing.isEmpty ? "Calories: on. They use your weight, height, age, sex and, when measured, body fat."
                                         : "Calories: add your \(model.missingWords(missing)) to see them. Without these, the app doesn't estimate.")
                    Text(BodyView.privacy)
                }
            }
            Section("Weight") {
                if let w = model.latestMetric("weight_kg") {
                    LabeledContent("\(TrainingMath.number(model.units.bodyWeight(fromKg: w.value))) \(model.units.body_weight.rawValue)",
                                   value: day(w.date))
                }
                HStack {
                    Text("Today").foregroundStyle(Palette.text)
                    Spacer()
                    NumberWell(unit: model.units.body_weight.rawValue, value: $weight, height: 44).frame(width: 104)
                    Button("Log") { if let weight { model.logWeight(weight); self.weight = nil } }
                        .disabled(weight == nil).fontWeight(.semibold).frame(minWidth: 44, minHeight: 44)
                }
            }
            Section {
                MeasureRow(label: "Neck", how: TapeGuide.neck, unit: unit, value: $neck)
                MeasureRow(label: "Waist", how: TapeGuide.waist(model.profile.sex), unit: unit, value: $waist)
                if model.profile.sex == "female" {
                    MeasureRow(label: "Hips", how: TapeGuide.hips, unit: unit, value: $hips)
                }
                if let bf = model.latestMetric("body_fat_pct") {
                    LabeledContent("Body fat", value: "\(TrainingMath.number(bf.value, places: 0)) %\(bf.source == "tape" ? " ± 3" : "")")
                }
                Button("Save measurements") { model.saveMeasurements(neck: neck, waist: waist, hips: hips) }
                    .disabled(neck == nil && waist == nil && hips == nil)
            } header: { Text("Measurements") } footer: {
                Text(measuredLine)
            }
        }
        .tint(Palette.voltText)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Body")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            neck = model.latestMetric("neck_cm").map { model.units.length(fromCm: $0.value) }
            waist = model.latestMetric("waist_cm").map { model.units.length(fromCm: $0.value) }
            hips = model.latestMetric("hips_cm").map { model.units.length(fromCm: $0.value) }
        }
    }

    static let privacy = "Stays on your phone. Your assistant sees your age (not birth year) and height, and, with body data shared, your weight, body fat and measurements. It can update them too."

    var measuredLine: String {
        let base = "Optional, with a tape. Body fat uses the US Navy method and needs sex and height."
        guard let last = model.latestMetric("waist_cm") ?? model.latestMetric("neck_cm") else { return base }
        return "Measured \(day(last.date)). " + base
    }

    func day(_ d: String) -> String {
        model.calendar.date(d)?.formatted(.dateTime.month(.abbreviated).day()) ?? d
    }
}

/// "How this is estimated", from a workout's calories row.
struct CaloriesExplainer: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Active calories: what the workout burned above resting. An estimate, usually within about ±25 %.")
                    Text("Your resting rate comes from your weight and body fat (Katch-McArdle), or from weight, height, age and sex when there's no body fat (Mifflin-St Jeor).")
                    Text("Walks, runs and hikes with a distance use your speed and treadmill incline (ACSM equations). Other cardio and lifting use standard values by effort, scaled by your resting rate.")
                    Text("Measure your neck and waist in You › Body for a closer number.")
                }
                .font(.body).foregroundStyle(Palette.text)
                .padding(20)
            }
            .navigationTitle("How this is estimated")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
