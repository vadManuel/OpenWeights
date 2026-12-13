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

    /// The body fat calories use: the newest, calipers first on the same day.
    var bodyFatInUse: BodyMetric? {
        try? db.writer.read {
            try BodyMetric.fetchOne($0, sql: "SELECT * FROM body_metric WHERE type = 'body_fat_pct' ORDER BY date DESC, (source = 'caliper') DESC LIMIT 1")
        }
    }

    /// Skinfolds in mm, by site type.
    func saveSkinfolds(_ sites: [String: Double]) {
        let wanted = Set(Calories.caliperSites(sex: profile.sex))
        try? db.saveSkinfolds(sites.filter { wanted.contains($0.key) }, on: today)
        message = "Caliper readings saved"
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

/// One tape measurement: what it is, where to measure, the last one, and the number.
struct MeasureRow: View {
    let label: String
    let how: String
    let unit: String
    var last: String? = nil
    @Binding var value: Double?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).foregroundStyle(Palette.text)
                Text(how).font(.footnote).foregroundStyle(Palette.secondary)
                if let last { Text("Last: \(last)").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary) }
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

/// Skinfold sites for calipers (Jackson-Pollock 3-site): label and where to pinch.
enum CaliperGuide {
    static func site(_ type: String) -> (label: String, how: String) {
        switch type {
        case "chest_mm": ("Chest", "Diagonal, halfway between the front armpit crease and the nipple")
        case "abdomen_mm": ("Abdomen", "Vertical, 1 in (2 cm) right of the navel")
        case "thigh_mm": ("Thigh", "Vertical, front, halfway between hip crease and top of kneecap")
        case "triceps_mm": ("Triceps", "Vertical, back of the arm, halfway from shoulder tip to elbow")
        case "suprailiac_mm": ("Suprailiac", "Diagonal, just above the hip bone, in line with the front of the armpit")
        default: (type, "")
        }
    }
    static let footer = "Right side. Pinch twice per site; if they differ by more than 2 mm, pinch a third time. Needs sex and birth year."
}

/// The three caliper fields for a sex, or a note when sex isn't set.
struct CaliperRows: View {
    let sex: String?
    @Binding var values: [String: Double]
    /// The last reading for a site ("12 mm, Dec 3"), shown under its label.
    var last: (String) -> String? = { _ in nil }

    var body: some View {
        if sex == "female" || sex == "male" {
            ForEach(Calories.caliperSites(sex: sex), id: \.self) { type in
                let g = CaliperGuide.site(type)
                MeasureRow(label: g.label, how: g.how, unit: "mm", last: last(type),
                           value: Binding(get: { values[type] }, set: { values[type] = $0 }))
            }
        } else {
            Text("Choose sex above to see which sites to pinch.").font(.footnote).foregroundStyle(Palette.secondary)
        }
    }
}

/// You › Body.
struct BodyView: View {
    @Environment(AppModel.self) private var model
    @State private var weight: Double?
    @State private var neck: Double?
    @State private var waist: Double?
    @State private var hips: Double?
    @State private var skinfolds: [String: Double] = [:]

    var body: some View {
        let missing = model.caloriesMissing
        let unit = model.units.lengthUnit
        Form {
            Group {
            if DebugFlags.bool("OpenWeightsCalipersFirst") { caliperSections } // simulator screenshots
            Section {
                HStack(spacing: 12) {
                    if missing.isEmpty { DoneMark(size: 26) } else {
                        Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Palette.secondary)
                    }
                    Text(missing.isEmpty ? "Calories on" : "Add your \(model.missingWords(missing)) for calories")
                        .font(.headline).foregroundStyle(Palette.text)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            }
            Section {
                BodyBasicsRows(sex: Binding(get: { model.profile.sex }, set: { v in model.setProfile { $0.sex = v } }),
                               birthYear: Binding(get: { model.profile.birth_year }, set: { v in model.setProfile { $0.birth_year = v } }),
                               heightCm: Binding(get: { model.profile.height_cm }, set: { v in model.setProfile { $0.height_cm = v } }))
            } header: { Text("About you") } footer: {
                Text(BodyView.privacy)
            }
            Section("Weight") {
                if let w = model.latestMetric("weight_kg") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(TrainingMath.number(model.units.bodyWeight(fromKg: w.value))) \(model.units.body_weight.rawValue)")
                            .font(.stamped(34)).foregroundStyle(Palette.text)
                        Text(day(w.date)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }
                HStack {
                    Text("Today").foregroundStyle(Palette.text)
                    Spacer()
                    NumberWell(unit: model.units.body_weight.rawValue, value: $weight, height: 44).frame(width: 104)
                    Button("Log") { if let weight { model.logWeight(weight); self.weight = nil; dismissKeyboard() } }
                        .disabled(weight == nil).fontWeight(.semibold).frame(minWidth: 44, minHeight: 44)
                }
            }
            Section {
                MeasureRow(label: "Neck", how: TapeGuide.neck, unit: unit, last: lastLength("neck_cm"), value: $neck)
                MeasureRow(label: "Waist", how: TapeGuide.waist(model.profile.sex), unit: unit, last: lastLength("waist_cm"), value: $waist)
                if model.profile.sex == "female" {
                    MeasureRow(label: "Hips", how: TapeGuide.hips, unit: unit, last: lastLength("hips_cm"), value: $hips)
                }
                Button("Log measurements") {
                    model.saveMeasurements(neck: neck, waist: waist, hips: hips)
                    neck = nil; waist = nil; hips = nil
                    dismissKeyboard()
                }
                    .disabled(neck == nil && waist == nil && hips == nil)
            } header: { Text("Tape measurements") } footer: {
                Text(measuredLine)
            }
            if !DebugFlags.bool("OpenWeightsCalipersFirst") { caliperSections }
            }
            .solidRows()
        }
        .tint(Palette.accentText)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Body")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }

    /// Each field starts empty and clears after it's saved; the last reading shows under its label.
    func lastLength(_ type: String) -> String? {
        model.latestMetric(type).map { "\(TrainingMath.number(model.units.length(fromCm: $0.value))) \(model.units.lengthUnit), \(day($0.date))" }
    }

    func lastSkinfold(_ type: String) -> String? {
        model.latestMetric(type).map { "\(TrainingMath.number($0.value)) mm, \(day($0.date))" }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Calipers, then the one body-fat number in use.
    @ViewBuilder var caliperSections: some View {
            Section {
            CaliperRows(sex: model.profile.sex, values: $skinfolds, last: lastSkinfold)
            if model.profile.sex != nil {
                Button("Save caliper readings") { model.saveSkinfolds(skinfolds); skinfolds = [:]; dismissKeyboard() }
                    .disabled(Calories.caliperSites(sex: model.profile.sex).contains { skinfolds[$0] == nil })
            }
        } header: { Text("Calipers") } footer: {
            Text("Optional. " + CaliperGuide.footer)
        }
        // The one body-fat number calories use: calipers beat the tape on the same day.
        if let bf = model.bodyFatInUse {
            Section {
                LabeledContent("Body fat", value: "\(TrainingMath.number(bf.value, places: 0)) % ± \(bf.source == "caliper" ? "3.5" : "3")")
            } footer: {
                Text("Used for calories: from \(bf.source == "caliper" ? "calipers" : bf.source == "tape" ? "the tape" : "your assistant"), \(day(bf.date)). The newest reading wins; on the same day, calipers.")
            }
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
