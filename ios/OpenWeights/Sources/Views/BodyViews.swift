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
        let sexChanged = p.sex != profile.sex
        reload()
        Task {
            // Sex moves the weight awards' ladder: tiers the history now reaches show once.
            if sexChanged { await celebrateHistory() }
            await syncNow()
        }
    }

    func logWeight(_ value: Double) {
        try? db.saveWeight(kg: units.kg(fromBodyWeight: value), on: today)
        bodyRevision += 1
        message = "Weight saved"
        reload()
        Task { await syncNow() }
    }

    /// Body fat from every method, by week (Kit BodyFat.swift).
    var bodyFat: BodyFat { (try? db.bodyFat()) ?? BodyFat(rows: []) }

    /// Skinfolds in mm, by site type: the three for the user's sex, or all seven.
    func saveSkinfolds(_ sites: [String: Double], seven: Bool) {
        let wanted = Set(Calories.caliperSites(sex: profile.sex, seven: seven))
        try? db.saveSkinfolds(sites.filter { wanted.contains($0.key) }, on: today)
        bodyRevision += 1
        message = "Calipers saved"
        reload()
        Task { await syncNow() }
    }

    /// A body-fat scan (%), today.
    func logScan(_ kind: ScanKind, value: Double) {
        saveScan(kind, value: value, on: today, replacing: nil)
    }

    func saveScan(_ kind: ScanKind, value: Double, on day: String, replacing old: BodyDay?) {
        do {
            try db.saveScan(kind, value: value, on: day, replacing: old)
            bodyRevision += 1
            message = old == nil ? "Scan saved" : "Scan changed"
            reload()
            Task { await syncNow() }
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Lengths in the user's units.
    func saveMeasurements(neck: Double?, waist: Double?, hips: Double?) {
        try? db.saveMeasurements(neckCm: neck.map(units.cm), waistCm: waist.map(units.cm), hipsCm: hips.map(units.cm), on: today)
        bodyRevision += 1
        message = "Tape saved"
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
    static let neck = "Just below the larynx (Adam’s apple), tape sloping slightly down to the front"
    static func waist(_ sex: String?) -> String {
        sex == "female" ? "At the narrowest point, relaxed" : "Level with the navel, relaxed, after breathing out"
    }
    static let hips = "Around the widest part of the hips and buttocks"
    static let footer = "Snug, not pressing into the skin. Body fat by the US Navy method needs sex and height."
}

/// Skinfold sites for calipers (Jackson-Pollock 3-site): label and where to pinch.
enum CaliperGuide {
    static func site(_ type: String) -> (label: String, how: String) {
        switch type {
        case "chest_mm": ("Chest", "Diagonal fold, halfway between the front of the armpit and the nipple")
        case "abdomen_mm": ("Abdomen", "Vertical fold, 2 cm (about 1 in) to your right of the navel")
        case "thigh_mm": ("Thigh", "Vertical fold, front of the thigh, halfway between the hip crease and the top of the kneecap")
        case "triceps_mm": ("Triceps", "Vertical fold, back of the arm, halfway between the shoulder tip and the elbow")
        case "suprailiac_mm": ("Suprailiac", "Diagonal fold just above the hip bone, in line with the front of the armpit")
        case "midaxillary_mm": ("Midaxillary", "Vertical fold under the armpit, level with the bottom of the breastbone")
        case "subscapular_mm": ("Subscapular", "Diagonal fold just below the tip of the shoulder blade")
        default: (type, "")
        }
    }
    static let footer = "Right side, standing relaxed. Pinch each site at least twice and enter the average. Body fat needs sex and birth year."
}

/// The caliper fields: the three for a sex, or all seven; a note when sex isn't set.
struct CaliperRows: View {
    let sex: String?
    var seven = false
    @Binding var values: [String: Double]
    /// The last reading for a site ("12 mm, Dec 3"), shown under its label.
    var last: (String) -> String? = { _ in nil }

    var body: some View {
        if sex == "female" || sex == "male" {
            ForEach(Calories.caliperSites(sex: sex, seven: seven), id: \.self) { type in
                let g = CaliperGuide.site(type)
                MeasureRow(label: g.label, how: g.how, unit: "mm", last: last(type),
                           value: Binding(get: { values[type] }, set: { values[type] = $0 }))
            }
        } else {
            Text("Choose sex above to see which sites to pinch.").font(.footnote).foregroundStyle(Palette.secondary)
        }
    }
}

/// You › Body: calories and About you, then Weight, Tape and Calipers, each with its latest
/// entry (the arrow opens its history) over the fields to log a new one, and the estimated
/// body fat (owner, Dec 16).
struct BodyView: View {
    @Environment(AppModel.self) private var model
    @State private var open: BodyKind?
    @State private var weight: Double?
    @State private var neck: Double?
    @State private var waist: Double?
    @State private var hips: Double?
    @State private var skinfolds: [String: Double] = [:]
    @State private var scanKind = ScanKind.dexa
    @State private var scanValue: Double?
    @State private var showFat = false
    /// Calipers: the three sites for your sex, or all seven (Jackson-Pollock 7).
    @AppStorage("OpenWeightsCaliperSevenSites") private var sevenSites = false

    var body: some View {
        let missing = model.caloriesMissing
        let unit = model.units.lengthUnit
        let _ = model.bodyRevision
        ScrollViewReader { proxy in
        Form {
            Group {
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
                Text(BodyView.aboutYou)
            }
            Section("Weight") {
                latest(.weight)
                HStack {
                    Text("Today").foregroundStyle(Palette.text)
                    Spacer()
                    NumberWell(unit: model.units.body_weight.rawValue, value: $weight, height: 44).frame(width: 104)
                    Button("Log") { if let weight { model.logWeight(weight); self.weight = nil; dismissKeyboard() } }
                        .disabled(weight == nil).fontWeight(.semibold).frame(minWidth: 44, minHeight: 44)
                }
            }
            Section {
                latest(.tape)
                MeasureRow(label: "Neck", how: TapeGuide.neck, unit: unit, value: $neck)
                MeasureRow(label: "Waist", how: TapeGuide.waist(model.profile.sex), unit: unit, value: $waist)
                if model.profile.sex == "female" {
                    MeasureRow(label: "Hips", how: TapeGuide.hips, unit: unit, value: $hips)
                }
                Button("Log tape") {
                    model.saveMeasurements(neck: neck, waist: waist, hips: hips)
                    neck = nil; waist = nil; hips = nil
                    dismissKeyboard()
                }
                .disabled(neck == nil && waist == nil && hips == nil)
            } header: { Text("Tape") } footer: {
                Text(TapeGuide.footer)
            }
            Section {
                latest(.calipers)
                if model.profile.sex != nil {
                    HStack {
                        Text("Sites").foregroundStyle(Palette.text)
                        Spacer()
                        SegmentSwitch(options: [("3", false), ("7", true)], selected: sevenSites) { sevenSites = $0 }
                            .accessibilityLabel("Caliper sites")
                    }
                }
                CaliperRows(sex: model.profile.sex, seven: sevenSites, values: $skinfolds)
                if model.profile.sex != nil {
                    Button("Log calipers") { model.saveSkinfolds(skinfolds, seven: sevenSites); skinfolds = [:]; dismissKeyboard() }
                        .disabled(Calories.caliperSites(sex: model.profile.sex, seven: sevenSites).contains { skinfolds[$0] == nil })
                }
            } header: { Text("Calipers") } footer: {
                Text(CaliperGuide.footer)
            }
            Section {
                latest(.scan)
                Picker("Kind", selection: $scanKind) {
                    ForEach(ScanKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .foregroundStyle(Palette.text)
                HStack {
                    Text("Body fat").foregroundStyle(Palette.text)
                    Spacer()
                    NumberWell(unit: "%", value: $scanValue, height: 44).frame(width: 104)
                }
                Button("Log scan") {
                    if let v = scanValue { model.logScan(scanKind, value: v); scanValue = nil; dismissKeyboard() }
                }
                .disabled(scanValue.map { !(2...75).contains($0) } ?? true)
            } header: { Text("Scan") } footer: {
                Text(BodyView.scanFooter)
            }
            Section {
                BodyFatSummary { showFat = true }
            } header: { Text("Estimated body fat") } footer: {
                Text(BodyView.shared)
            }
            .id("bodyfat")
            }
            .solidRows()
        }
        .onAppear { // simulator screenshots: -OpenWeightsScrollEnd YES, -OpenWeightsBodyHistory weight|tape|calipers
            if DebugFlags.bool("OpenWeightsScrollEnd") { Task { proxy.scrollTo("bodyfat", anchor: .bottom) } }
            #if DEBUG
            if let k = UserDefaults.standard.string(forKey: "OpenWeightsBodyHistory").flatMap(BodyKind.init(rawValue:)) { open = k }
            if UserDefaults.standard.bool(forKey: "OpenWeightsBodyFatHistory") { showFat = true } // -OpenWeightsBodyFatHistory YES
            // -OpenWeightsAssistantWeight 79: the assistant's weight (kg) for today lands as sync would (redraw check).
            if let kg = Double(UserDefaults.standard.string(forKey: "OpenWeightsAssistantWeight") ?? "") {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    let today = model.today
                    try? await model.db.writer.write {
                        try $0.execute(sql: "INSERT OR REPLACE INTO body_metric (id, type, date, value, source) VALUES (?, 'weight_kg', ?, ?, 'assistant')",
                                       arguments: [UUID().uuidString, today, kg])
                    }
                    model.reload()
                }
            }
            // -OpenWeightsDeleteLatest tape|calipers|weight: delete the newest after a moment (redraw check).
            if let k = UserDefaults.standard.string(forKey: "OpenWeightsDeleteLatest").flatMap(BodyKind.init(rawValue:)) {
                Task { try? await Task.sleep(for: .seconds(1.5)); if let d = model.bodyDays(k).first { model.deleteBody(k, d) } }
            }
            #endif
        }
        }
        .tint(Palette.accentText)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Body")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .navigationDestination(item: $open) { BodyHistoryView(kind: $0) }
        .navigationDestination(isPresented: $showFat) { BodyFatHistoryView() }
    }

    /// The latest entry of a kind; the row opens its history.
    func latest(_ kind: BodyKind) -> some View {
        Button { open = kind } label: {
            HStack(spacing: 10) {
                BodyLatestRow(kind: kind, latest: model.bodyDays(kind).first)
                Chevron()
            }
        }
        .buttonStyle(.plain)
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    static let aboutYou = "Your assistant gets your sex, age and height to plan your training; your birth year stays on this phone."
    static let shared = "Your assistant sees weight, tape, calipers, scans and body fat only with Body data on in You › Sharing."
    static let scanFooter = "Measure tape and calipers within 2 weeks of the scan. It then corrects all their readings, earlier ones too."
    /// Onboarding's line: what reaches the assistant from these answers.
    static let privacy = "Your assistant gets your sex, age and height to plan your training; your weight only with Body data on in You › Sharing."
}

extension BodyKind: @retroactive Identifiable {
    public var id: String { rawValue }

    var title: String {
        switch self { case .weight: "Weight"; case .tape: "Tape"; case .calipers: "Calipers"; case .scan: "Scans" }
    }
}

extension AppModel {
    func bodyDays(_ kind: BodyKind) -> [BodyDay] { (try? db.bodyDays(kind)) ?? [] }

    func saveBody(_ kind: BodyKind, values: [String: Double], on day: String, replacing old: BodyDay?) {
        do {
            try db.saveBodyDay(kind, values: values, on: day, replacing: old)
            bodyRevision += 1
            message = old == nil ? "\(kind.title) saved" : "\(kind.title) changed"
            reload()
            Task { await syncNow() }
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Deletes a day, with Undo in the toast.
    func deleteBody(_ kind: BodyKind, _ day: BodyDay) {
        guard let rows = try? db.deleteBodyDay(kind, day), !rows.isEmpty else { return }
        bodyRevision += 1
        reload()
        message = "Deleted \(bodySummary(kind, day)), \(shortDay(day.date))"
        undo = { [weak self] in
            guard let self else { return }
            try? self.db.restoreBody(rows)
            self.bodyRevision += 1
            self.reload()
            self.message = "\(kind.title) restored"
            Task { await self.syncNow() }
        }
        Task { await syncNow() }
    }

    /// "180.8 lb", "Neck 15.4 · Waist 34.6 in", "Chest 12 · Abdomen 20 · Thigh 15 mm".
    func bodySummary(_ kind: BodyKind, _ day: BodyDay) -> String {
        switch kind {
        case .weight:
            return day.values["weight_kg"].map { "\(TrainingMath.number(units.bodyWeight(fromKg: $0))) \(units.body_weight.rawValue)" } ?? ""
        case .tape:
            let parts = [("Neck", "neck_cm"), ("Waist", "waist_cm"), ("Hips", "hips_cm")].compactMap { label, type in
                day.values[type].map { "\(label) \(TrainingMath.number(units.length(fromCm: $0)))" }
            }
            return parts.joined(separator: " · ") + " \(units.lengthUnit)"
        case .calipers:
            // Seven sites don't fit on a line: their sum.
            if day.values.count > 3 { return "\(day.values.count) sites · sum \(TrainingMath.number(day.values.values.reduce(0, +))) mm" }
            let parts = kind.types.compactMap { type in
                day.values[type].map { "\(CaliperGuide.site(type).label) \(TrainingMath.number($0))" }
            }
            return parts.joined(separator: " · ") + " mm"
        case .scan:
            return "\(ScanKind(rawValue: day.source)?.title ?? "Scan") \(day.values["body_fat_pct"].map(percent) ?? "")"
        }
    }

    /// "Dec 7", or "Dec 7, 2025" in another year.
    func shortDay(_ day: String) -> String {
        guard let d = calendar.date(day) else { return day }
        let sameYear = day.prefix(4) == today.prefix(4)
        return sameYear ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// "Today", "Yesterday", "3 days ago", then the date.
    func agoDay(_ day: String) -> String {
        let n = calendar.days(from: day, to: today)
        switch n {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return "\(n) days ago"
        default: return shortDay(day)
        }
    }

    func percent(_ v: Double) -> String { "\(TrainingMath.number(v, places: 0))%" }
}

/// A kind's latest day on You › Body: its values and when. Body fat shows only in Estimated
/// body fat (owner, Dec 16).
struct BodyLatestRow: View {
    @Environment(AppModel.self) private var model
    let kind: BodyKind
    /// Passed in, so the row redraws when an entry is added, changed or deleted.
    let latest: BodyDay?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let latest {
                Text(model.bodySummary(kind, latest)).font(.headline).monospacedDigit().foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.agoDay(latest.date)).font(.subheadline).foregroundStyle(Palette.secondary)
            } else {
                Text("None yet").font(.headline).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the history")
    }
}

/// Estimated body fat (owner, Dec 16): this week's number from every method, weighted by each
/// one's margin and corrected by the latest scan, with each reading under it (BodyFat.swift).
/// Read-only; the arrow opens it by week. Missing pieces: what to add.
struct BodyFatSummary: View {
    @Environment(AppModel.self) private var model
    var openHistory: () -> Void

    var body: some View {
        let _ = model.bodyRevision
        let fat = model.bodyFat
        if let w = fat.latest {
            Button(action: openHistory) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.percent(w.estimate)).font(.stamped(34)).foregroundStyle(Palette.text)
                        Text("± \(Int(w.margin.rounded())) · \(model.bodyFatWhat(w))")
                            .font(.subheadline).foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Chevron()
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows body fat by week")
            ForEach(w.readings, id: \.method) { r in
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(model.percent(r.value)).font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.text)
                        Text(model.readingNote(r)).font(.footnote).foregroundStyle(Palette.secondary)
                    }
                } label: {
                    Text(r.method.title).foregroundStyle(Palette.text)
                }
                .accessibilityElement(children: .combine)
            }
            if let apart = w.apart {
                warning("\(Int(apart.rounded())) points apart. Check the waist and the skinfold sites.")
            }
            if let scan = fat.latestScan, model.calendar.days(from: scan.date, to: model.today) >= BodyFat.rescanDays {
                let months = model.calendar.days(from: scan.date, to: model.today) * 12 / 365
                warning("Your \(scan.kind.title) is \(months) months old. A new scan keeps the correction accurate.")
            }
        } else {
            Text(missingSteps).font(.subheadline).foregroundStyle(Palette.secondary)
                .padding(.vertical, 6)
        }
    }

    func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.secondary)
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// What to add for an estimate: by tape, by calipers, or a scan.
    var missingSteps: String {
        let p = model.profile
        var tape: [String] = []
        if p.sex == nil { tape.append("sex") }
        if p.height_cm == nil { tape.append("height") }
        tape.append(p.sex == "female" ? "neck, waist and hips in Tape" : "neck and waist in Tape")
        var cal: [String] = []
        if p.sex == nil { cal.append("sex") }
        if p.birth_year == nil { cal.append("birth year") }
        cal.append("all the sites in Calipers on one day")
        let list = { (w: [String]) in w.count <= 1 ? (w.first ?? "") : w.dropLast().joined(separator: ", ") + " and " + w.last! }
        return "Add your \(list(tape)), your \(list(cal)), or a scan."
    }
}

extension BodyFatMethod {
    var title: String {
        switch self { case .tape: "Tape"; case .calipers: "Calipers"; case .scale: "Scale"; case .other: "Logged" }
    }
}

extension AppModel {
    /// What a week's number is made of: "tape and calipers this week", "calipers, Dec 16",
    /// "this week, corrected by your DEXA", "DEXA, Jan 12".
    func bodyFatWhat(_ w: BodyFatWeek) -> String {
        if let scan = w.scan { return "\(scan.kind.title), \(shortDay(scan.date))" }
        let when = w.start == calendar.weekStart(today) ? "this week" : "week of \(shortDay(w.start))"
        if w.corrected, let scan = w.readings.compactMap(\.scan).last { return "\(when), corrected by your \(scan.kind.title)" }
        if w.readings.count == 1, let r = w.readings.first {
            return "\(r.method.title.lowercased()), \(r.method == .scale ? "2-week average" : shortDay(r.date))"
        }
        let names = w.readings.map { $0.method.title.lowercased() }
        let list = names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return "\(list) \(when)"
    }

    /// Under a reading: "measured 21 · Mar 3", "Dec 16", "2-week average".
    func readingNote(_ r: BodyFatReading) -> String {
        let when = r.method == .scale ? "2-week average" : shortDay(r.date)
        guard let _ = r.corrected else { return when }
        return "measured \(TrainingMath.number(r.measured, places: 0)) · \(when)"
    }
}

/// Body fat by week, newest first by month: each week's number and the readings that made it.
/// Read-only: readings change in Tape, Calipers and Scans.
struct BodyFatHistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.bodyRevision
        let fat = model.bodyFat
        let months = Dictionary(grouping: fat.weeks) { String($0.start.prefix(7)) }.sorted { $0.key > $1.key }
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                ForEach(months, id: \.key) { month, weeks in
                    CardGroup(heading: monthTitle(month)) {
                        ForEach(weeks, id: \.start) { w in BodyFatWeekRow(week: w).cardRowPadding() }
                    }
                }
                if let scan = fat.latestScan {
                    Text("Corrected by your \(scan.kind.title), \(model.shortDay(scan.date)).")
                        .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 20)
                }
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("Body fat")
        .navigationBarTitleDisplayMode(.inline)
    }

    func monthTitle(_ key: String) -> String {
        guard let d = model.calendar.date(key + "-01") else { return key }
        return key.prefix(4) == model.today.prefix(4) ? d.formatted(.dateTime.month(.wide)) : d.formatted(.dateTime.month(.wide).year())
    }
}

/// "Week of Dec 14 | 21% ± 3 | Tape 23 · Calipers 19".
struct BodyFatWeekRow: View {
    @Environment(AppModel.self) private var model
    let week: BodyFatWeek

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Week of \(model.shortDay(week.start))").font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                .frame(width: 66, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.percent(week.estimate)).font(.title3.weight(.heavy)).monospacedDigit().foregroundStyle(Palette.text)
                    Text("± \(Int(week.margin.rounded()))").font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    if let scan = week.scan { Text(scan.kind.title).font(.caption.weight(.bold)).foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(Palette.accent, in: Capsule()) }
                }
                if !week.readings.isEmpty {
                    Text(week.readings.map { "\($0.method.title) \(TrainingMath.number(week.scan != nil ? $0.measured : $0.value, places: 0))" }.joined(separator: " · ")
                         + (week.scan != nil ? ", measured" : ""))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// One kind's days, newest first by month: + adds, tap changes, swipe (or Delete in the sheet)
/// removes with Undo. Apple Health values are shown but changed in Health.
struct BodyHistoryView: View {
    @Environment(AppModel.self) private var model
    let kind: BodyKind
    @State private var adding = false
    @State private var editing: BodyDay?

    var body: some View {
        let _ = model.bodyRevision
        let days = model.bodyDays(kind)
        let months = Dictionary(grouping: days) { String($0.date.prefix(7)) }.sorted { $0.key > $1.key }
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                if days.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("No \(kind == .weight ? "weights" : kind == .tape ? "tape measurements" : kind == .scan ? "scans" : "caliper readings") yet")
                            .font(.headline).foregroundStyle(Palette.text)
                        Button(kind == .scan ? "Log scan" : "Log \(kind.title.lowercased())") { adding = true }.buttonStyle(PrimaryButtonStyle())
                    }
                    .card()
                }
                ForEach(months, id: \.key) { month, entries in
                    CardGroup(heading: monthTitle(month)) {
                        ForEach(entries) { d in
                            Button { editing = d } label: { BodyDayRow(kind: kind, day: d).cardRowPadding() }
                                .buttonStyle(.plain)
                                .swipeToDelete(name: "\(model.shortDay(d.date)), \(model.bodySummary(kind, d))",
                                               perform: d.fromHealth ? nil : { model.deleteBody(kind, d) })
                        }
                    }
                }
            }
            .padding(16)
        }
        .swipeContainer()
        .screenBackground()
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add \(kind.title.lowercased())")
            }
        }
        .sheet(isPresented: $adding) { BodyEntrySheet(kind: kind, entry: nil) }
        .sheet(item: $editing) { BodyEntrySheet(kind: kind, entry: $0) }
    }

    func monthTitle(_ key: String) -> String {
        guard let d = model.calendar.date(key + "-01") else { return key }
        return key.prefix(4) == model.today.prefix(4) ? d.formatted(.dateTime.month(.wide)) : d.formatted(.dateTime.month(.wide).year())
    }
}

/// "Dec 12 | 185.4 lb" or "Dec 7 | Neck 15.4 · Waist 34.6 in".
struct BodyDayRow: View {
    @Environment(AppModel.self) private var model
    let kind: BodyKind
    let day: BodyDay

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(model.shortDay(day.date)).font(.footnote.weight(.bold)).foregroundStyle(Palette.secondary)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.bodySummary(kind, day)).font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                if day.fromHealth || day.source == "assistant" {
                    Text(day.fromHealth ? "Apple Health" : "From your assistant").font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            Spacer(minLength: 8)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Add or change one day: its date and its numbers. Moving onto a day that has values warns,
/// then replaces them (tape and calipers: the sites typed). Delete at the bottom.
struct BodyEntrySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: BodyKind
    let entry: BodyDay?
    @State private var date = Date.now
    @State private var values: [String: Double] = [:]
    @State private var scanKind = ScanKind.dexa
    @State private var loaded = false
    @AppStorage("OpenWeightsCaliperSevenSites") private var sevenSites = false

    var body: some View {
        let units = model.units
        let day = model.calendar.day(date)
        // A scan replaces only that day's scan of the same kind.
        let clash = kind == .scan
            ? (model.bodyDays(.scan).first { $0.date == day && $0.source == scanKind.rawValue && $0.id != entry?.id }?.values ?? [:])
            : ((try? model.db.hasBodyDay(kind, on: day, except: entry)) ?? [:])
        let readOnly = entry?.fromHealth == true
        NavigationStack {
            Form {
                Group {
                Section {
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                } footer: {
                    if !clash.isEmpty, clash.keys.contains(where: { values[$0] != nil }) {
                        Text("\(model.shortDay(day)) already has \(model.bodySummary(kind, BodyDay(date: day, source: kind == .scan ? scanKind.rawValue : "user", values: clash))). Saving replaces it.")
                            .foregroundStyle(Palette.warning)
                    }
                }
                Section {
                    switch kind {
                    case .weight:
                        HStack {
                            Text("Weight").foregroundStyle(Palette.text)
                            Spacer()
                            NumberWell(unit: units.body_weight.rawValue, value: binding("weight_kg", toUser: units.bodyWeight(fromKg:), toStored: units.kg(fromBodyWeight:)), height: 44)
                                .frame(width: 120)
                        }
                    case .tape:
                        let unit = units.lengthUnit
                        MeasureRow(label: "Neck", how: TapeGuide.neck, unit: unit, value: binding("neck_cm", toUser: units.length(fromCm:), toStored: units.cm(fromLength:)))
                        MeasureRow(label: "Waist", how: TapeGuide.waist(model.profile.sex), unit: unit, value: binding("waist_cm", toUser: units.length(fromCm:), toStored: units.cm(fromLength:)))
                        if model.profile.sex == "female" || values["hips_cm"] != nil {
                            MeasureRow(label: "Hips", how: TapeGuide.hips, unit: unit, value: binding("hips_cm", toUser: units.length(fromCm:), toStored: units.cm(fromLength:)))
                        }
                    case .calipers:
                        CaliperRows(sex: model.profile.sex, seven: entry.map { $0.values.count > 3 } ?? sevenSites, values: $values)
                    case .scan:
                        Picker("Kind", selection: $scanKind) {
                            ForEach(ScanKind.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .foregroundStyle(Palette.text)
                        HStack {
                            Text("Body fat").foregroundStyle(Palette.text)
                            Spacer()
                            NumberWell(unit: "%", value: Binding(get: { values["body_fat_pct"] }, set: { values["body_fat_pct"] = $0 }), height: 44)
                                .frame(width: 120)
                        }
                    }
                } footer: {
                    Text(readOnly ? "From Apple Health. Change it in the Health app." : kind == .tape ? TapeGuide.footer : kind == .calipers ? CaliperGuide.footer : kind == .scan ? BodyView.scanFooter : "")
                }
                .disabled(readOnly)
                if let entry, !readOnly {
                    Section {
                        Button("Delete this \(kind == .weight ? "weight" : kind == .tape ? "measurement" : kind == .scan ? "scan" : "reading")", role: .destructive) {
                            model.deleteBody(kind, entry)
                            dismiss()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                }
                .solidRows()
            }
            .tint(Palette.accentText)
            .scrollContentBackground(.hidden)
            .background(Palette.ground)
            .navigationTitle(entry == nil ? (kind == .scan ? "Add scan" : "Add \(kind.title.lowercased())") : (kind == .scan ? "Scan" : kind.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
                if !readOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if kind == .scan, let v = values["body_fat_pct"] {
                                model.saveScan(scanKind, value: v, on: day, replacing: entry)
                            } else {
                                model.saveBody(kind, values: values, on: day, replacing: entry)
                            }
                            dismiss()
                        }
                        .disabled(values.isEmpty || (kind == .scan && !(2...75).contains(values["body_fat_pct"] ?? 0)))
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let entry {
                    values = entry.values
                    scanKind = ScanKind(rawValue: entry.source) ?? .dexa
                    date = model.calendar.date(entry.date) ?? .now
                }
            }
        }
        .presentationDetents([.large])
    }

    /// A stored value (kg, cm) shown and typed in the user's units.
    func binding(_ type: String, toUser: @escaping (Double) -> Double, toStored: @escaping (Double) -> Double) -> Binding<Double?> {
        Binding(get: { values[type].map { (toUser($0) * 10).rounded() / 10 } },
                set: { values[type] = $0.map(toStored) })
    }
}

/// "How this is estimated", from a workout's calories row.
struct CaloriesExplainer: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("An estimate, usually within about ±25%. Lifting is the roughest: one rate for the whole session. Runs and walks are closer.")
                    Text("Add neck and waist in You, Body for a closer number.")
                    Text("Wear an Apple Watch during the workout and its measured number is used instead, once Apple Health has it.")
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
