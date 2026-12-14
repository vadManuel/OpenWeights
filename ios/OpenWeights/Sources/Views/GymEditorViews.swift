import OpenWeightsKit
import SwiftUI

// A gym's page: name, days, then one drawn tile per area of the gym. Each tile opens its
// area: the things to tick, and the numbers for the ones that carry weight (dumbbells,
// plates, each machine's stack). Drawings are the shared ones from EquipmentViews.

/// The areas of a gym, each a tile with its own screen.
enum GymArea: String, CaseIterable, Identifiable, Hashable {
    case dumbbells, barbell, kettlebells, machines, cables, racks, cardio, gear, climbing, strongman
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dumbbells: "Dumbbells"
        case .barbell: "Barbell"
        case .kettlebells: "Kettlebells"
        case .machines: "Machines"
        case .cables: "Cables"
        case .racks: "Racks and benches"
        case .cardio: "Cardio"
        case .gear: "Small gear"
        case .climbing: "Climbing"
        case .strongman: "Strongman"
        }
    }

    static let machineSections: [(String, [String])] = [
        ("Stations", ["smith_machine"]),
        ("Legs", ["leg_press", "hack_squat_machine", "leg_extension_machine", "leg_curl_machine", "hip_abductor_machine",
                  "hip_adductor_machine", "calf_raise_machine"]),
        ("Chest and shoulders", ["chest_press_machine", "shoulder_press_machine", "pec_deck_machine"]),
        ("Back", ["lat_pulldown", "row_machine", "t_bar_row_machine", "assisted_pull_up_machine"]),
        ("Arms and core", ["biceps_curl_machine", "triceps_extension_machine", "seated_dip_machine", "ab_crunch_machine"]),
    ]

    /// What can be ticked here, in groups (a nil heading: one plain list).
    var sections: [(String?, [String])] {
        switch self {
        case .dumbbells: [(nil, ["dumbbells", "adjustable_dumbbells"])]
        case .barbell: [(nil, ["barbell", "ez_bar", "trap_bar", "landmine", "weight_plates"])]
        case .kettlebells: [(nil, ["kettlebells"])]
        case .machines: Self.machineSections.map { ($0.0, $0.1) }
        case .cables: [(nil, ["cable_machine"])]
        case .racks: [(nil, ["squat_rack", "bench", "incline_bench", "pull_up_bar", "dip_station", "back_extension_bench", "ghd"])]
        case .cardio: [(nil, ["treadmill", "elliptical", "rower", "bike", "air_bike", "stair_climber", "ski_erg", "pool",
                              "outdoor_running", "outdoor_cycling"])]
        case .gear: [(nil, ["resistance_bands", "rings", "suspension_trainer", "medicine_ball", "stability_ball", "foam_roller",
                            "ab_wheel", "plyo_box", "jump_rope", "battle_ropes", "sled", "balance_board", "heavy_bag", "neck_harness"]
                          + Self.unplaced)]
        case .climbing: [(nil, ["bouldering_wall", "rope_wall"])]
        case .strongman: [("Strongman", ["atlas_stones", "log", "yoke", "keg", "tire", "sledgehammer", "rickshaw", "circus_bell",
                                         "conans_wheel", "car_deadlift_frame"]),
                          ("Specialty", ["chains", "axle_bar", "climbing_rope"])]
        }
    }

    /// Old items that stand for a whole area's worth of things (kept until the user chooses).
    var legacy: [String] {
        switch self {
        case .machines: ["machines"]
        case .strongman: ["strongman_implements", "specialty"]
        case .climbing: ["climbing_wall"]
        default: []
        }
    }

    var items: [String] { sections.flatMap(\.1) }

    /// Equipment the catalog has that no area lists yet: shown under Small gear so it can
    /// always be ticked.
    static let unplaced: [String] = {
        let placed = Set(GymArea.allCases.filter { $0 != .gear }.flatMap { $0.items + $0.legacy } + [
            "resistance_bands", "rings", "suspension_trainer", "medicine_ball", "stability_ball", "foam_roller", "ab_wheel",
            "plyo_box", "jump_rope", "battle_ropes", "sled", "balance_board", "heavy_bag", "neck_harness"])
        return Catalog.shared.vocab.equipment.filter { $0.legacy != true && !placed.contains($0.id) }.map(\.id)
    }()

    /// Sentence-case names as a lifter says them; the vocabulary's label otherwise.
    static func name(_ id: String) -> String {
        let names: [String: String] = [
            "adjustable_dumbbells": "Adjustable dumbbells", "ez_bar": "EZ bar", "trap_bar": "Trap bar", "weight_plates": "Weight plates",
            "squat_rack": "Squat rack", "bench": "Flat bench", "incline_bench": "Adjustable bench", "pull_up_bar": "Pull-up bar",
            "dip_station": "Dip station", "back_extension_bench": "Back extension bench", "ghd": "GHD", "smith_machine": "Smith machine",
            "leg_press": "Leg press", "hack_squat_machine": "Hack squat", "leg_extension_machine": "Leg extension",
            "leg_curl_machine": "Leg curl", "hip_abductor_machine": "Hip abductor", "hip_adductor_machine": "Hip adductor",
            "calf_raise_machine": "Calf raise", "chest_press_machine": "Chest press", "shoulder_press_machine": "Shoulder press",
            "pec_deck_machine": "Pec deck", "lat_pulldown": "Lat pulldown", "row_machine": "Row machine", "t_bar_row_machine": "T-bar row",
            "assisted_pull_up_machine": "Assisted pull-up", "biceps_curl_machine": "Biceps curl",
            "triceps_extension_machine": "Triceps extension", "seated_dip_machine": "Seated dip", "ab_crunch_machine": "Ab crunch",
            "cable_machine": "Cable machine", "suspension_trainer": "Suspension trainer (TRX)", "rings": "Gymnastic rings",
            "sled": "Sled or prowler", "bike": "Stationary bike", "rower": "Rowing machine", "ski_erg": "Ski erg",
            "bouldering_wall": "Bouldering wall", "rope_wall": "Rope wall",
        ]
        if let n = names[id] { return n }
        let label = Catalog.shared.vocab.equipment.first { $0.id == id }?.shortLabel ?? id.replacingOccurrences(of: "_", with: " ")
        return label.prefix(1).uppercased() + label.dropFirst().lowercased()
    }

    /// A second line only where the name alone could be read two ways.
    static func sub(_ id: String) -> String? {
        [
            "hack_squat_machine": "Also pendulum and V-squat", "leg_curl_machine": "Seated, lying or standing",
            "hip_abductor_machine": "Outer thigh", "hip_adductor_machine": "Inner thigh", "pec_deck_machine": "Fly and rear delt",
            "row_machine": "Chest-supported or seated", "assisted_pull_up_machine": "Also assisted dip", "ghd": "Glute-ham raise",
        ][id]
    }

    /// Machines whose weight comes from a stack or horns: they have their own numbers.
    static func isWeighted(_ id: String) -> Bool { LoadResolver.machineIds.contains(id) && id != "machines" }
}

// MARK: The gym's page

struct GymEditor: View {
    @Environment(AppModel.self) private var model
    @State var gym: Gym
    @State private var open: GymArea?

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                GymChangeCard(gymId: gym.id) {
                    // The change was undone or redone underneath this screen: show what's saved now.
                    if let saved = model.gyms.first(where: { $0.id == gym.id }) { gym = saved }
                }
                CardGroup {
                    LabeledField(label: "Name") { TextField("Name", text: $gym.name) }
                    LabeledField(label: "Notes") {
                        TextField("e.g. racks busy 5–6pm", text: Binding(get: { gym.notes ?? "" }, set: { gym.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    GroupHeading("Train here on", inset: false)
                    HStack(spacing: 6) {
                        ForEach(AppModel.weekdayKeys, id: \.self) { key in
                            Toggle(String(key.prefix(1)).uppercased(), isOn: Binding(
                                get: { model.gymSettings?.by_day[key] == gym.id },
                                set: { model.setDay(key, gym: gym, on: $0) }))
                                .toggleStyle(DayChipStyle(day: key))
                        }
                    }
                }

                if gym.items.contains("machines") {
                    MachinesChoiceCard { open = .machines }
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(GymArea.allCases) { area in
                        Button { open = area } label: { GymTile(area: area, gym: gym) }
                            .buttonStyle(.plain)
                    }
                }
                .id("tiles")
            }
            .padding(16)
        }
        .task { if DebugFlags.bool("OpenWeightsGymTiles") { proxy.scrollTo("tiles", anchor: .top) } } // simulator screenshots
        }
        .screenBackground()
        .navigationTitle(gym.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { area in GymAreaView(area: area, gym: $gym) }
        .task { // simulator screenshots
            if let a = DebugFlags.string("OpenWeightsGymArea").flatMap(GymArea.init(rawValue:)) { open = a }
        }
        // Only an edit makes it the user's: looking at it doesn't.
        .onDisappear { if model.gyms.first(where: { $0.id == gym.id }) != gym { model.save(gym: gym) } }
    }
}

/// Shown while the gym still has the old "Gym machines" tick.
struct MachinesChoiceCard: View {
    let choose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Which machines are here?").font(.headline).foregroundStyle(Palette.text)
            Text("Tick the machines you have.")
                .font(.subheadline).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Button(action: choose) {
                Text("Choose machines").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(Palette.onAccent).background(Palette.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .card()
    }
}

struct GymTile: View {
    @Environment(AppModel.self) private var model
    let area: GymArea
    let gym: Gym

    var body: some View {
        let detail = GymSummary(gym: gym, unit: model.units.load.rawValue).detail(area)
        let empty = detail == nil
        VStack(alignment: .leading, spacing: 6) {
            GymAreaDrawing(area: area, gym: gym, size: .tile)
                .frame(maxWidth: .infinity).frame(height: 78)
                .opacity(empty ? 0.45 : 1)
            Text(area.title).font(.headline).foregroundStyle(empty ? Palette.secondary : Palette.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(detail ?? "Add").font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(empty ? Color.clear : Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .overlay {
            if empty { RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(Palette.stroke, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
        }
        .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(area.title), \(detail ?? "none yet")")
        .accessibilityAddTraits(.isButton)
    }
}

/// One line about what an area holds: "10–80 lb", "45 lb bar", "11 here", "2 stacks".
struct GymSummary {
    let gym: Gym
    let unit: String

    func ticked(_ area: GymArea) -> [String] { area.items.filter(gym.items.contains) }

    func detail(_ area: GymArea) -> String? {
        let w = gym.weights
        let n = ticked(area).count
        switch area {
        case .dumbbells:
            guard n > 0 else { return nil }
            let list = w?.dumbbells?.available ?? []
            guard let lo = list.first, let hi = list.last else { return "Weights not set" }
            return "\(TrainingMath.number(lo))–\(TrainingMath.number(hi)) \(unit)"
        case .barbell:
            guard n > 0 else { return nil }
            if gym.items.contains("barbell") { return "\(TrainingMath.number(w?.barbell ?? (unit == "kg" ? 20 : 45))) \(unit) bar" }
            return "\(n) here"
        case .kettlebells:
            guard n > 0 else { return nil }
            let unit = w?.kettlebell_unit ?? unit
            let list = (w?.kettlebells ?? []).sorted()
            guard let lo = list.first, let hi = list.last else { return "Weights not set" }
            return lo == hi ? "\(TrainingMath.number(lo)) \(unit)" : "\(TrainingMath.number(lo))–\(TrainingMath.number(hi)) \(unit)"
        case .machines:
            if gym.items.contains("machines") { return "All" }
            return n > 0 ? "\(n) here" : nil
        case .cables:
            guard n > 0 else { return nil }
            let stacks = w?.machines?["cable_machine"]?.stacks ?? 1
            return stacks == 2 ? "2 stacks" : "1 stack"
        case .climbing:
            let b = gym.items.contains("bouldering_wall") || gym.items.contains("climbing_wall")
            let r = gym.items.contains("rope_wall") || gym.items.contains("climbing_wall")
            return b && r ? "Bouldering, ropes" : b ? "Bouldering" : r ? "Ropes" : nil
        case .strongman:
            let old = area.legacy.filter(gym.items.contains).count
            return n + old > 0 ? (old > 0 && n == 0 ? "All" : "\(n) here") : nil
        default:
            return n > 0 ? "\(n) here" : nil
        }
    }
}

/// The drawing for an area: the shared equipment drawings, at tile or header size.
struct GymAreaDrawing: View {
    enum Size { case tile, header }
    @Environment(AppModel.self) private var model
    let area: GymArea
    let gym: Gym
    let size: Size

    var body: some View {
        let big = size == .header
        let kg = model.units.load == .kg
        let unit = model.units.load.rawValue
        Group {
            switch area {
            case .dumbbells:
                let top = gym.weights?.dumbbells?.available.last ?? (kg ? 20 : 50)
                DumbbellSideView(weight: top, unit: unit).scaleEffect(big ? 0.9 : 0.5).frame(width: big ? 170 : 90, height: big ? 104 : 58)
            case .barbell:
                let plates = Array(Set(gym.weights?.plates ?? (kg ? [20, 10, 5, 2.5] : [45, 25, 10, 5]))).sorted(by: >)
                BarbellView(plates: plates, kg: kg, scale: big ? 0.8 : 0.42)
            case .kettlebells:
                let top = gym.weights?.kettlebells?.max() ?? (kg ? 16 : 35)
                KettlebellView(label: TrainingMath.number(top), scale: big ? 0.8 : 0.42)
            case .machines: WeightStackView(pin: 50, step: 10, rows: big ? 7 : 5, scale: big ? 0.8 : 0.55).frame(width: big ? 170 : 110)
            case .cables: CableColumnView(stacks: gym.weights?.machines?["cable_machine"]?.stacks ?? 1, scale: big ? 1 : 0.6)
            case .racks: RackView(scale: big ? 1.3 : 0.8)
            case .cardio: InclineView(scale: big ? 1.6 : 1)
            case .gear: BandLoopView(scale: big ? 1.2 : 0.75)
            case .climbing:
                ClimbingWallView(rope: !gym.items.contains("bouldering_wall") && gym.items.contains("rope_wall"), scale: big ? 1.2 : 0.7)
            case .strongman: TireView(scale: big ? 1.1 : 0.7)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: An area's screen

struct GymAreaView: View {
    @Environment(AppModel.self) private var model
    let area: GymArea
    @Binding var gym: Gym

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GymAreaDrawing(area: area, gym: gym, size: .header).frame(maxWidth: .infinity).frame(minHeight: 120)
                switch area {
                case .dumbbells: DumbbellsEditor(gym: $gym)
                case .barbell: BarbellEditor(gym: $gym)
                case .kettlebells: KettlebellsEditor(gym: $gym)
                case .machines: MachinesEditor(gym: $gym)
                case .cables: CablesEditor(gym: $gym)
                case .climbing: ClimbingEditor(gym: $gym)
                default: checklist
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
        }
        .screenBackground()
        .navigationTitle(area.title)
        .navigationDestination(isPresented: $debugMachine) { // simulator screenshots
            MachineEditor(id: DebugFlags.string("OpenWeightsGymMachine") ?? "lat_pulldown", gym: $gym)
        }
        .task { debugMachine = DebugFlags.string("OpenWeightsGymMachine") != nil }
    }

    @State private var debugMachine = false

    var checklist: some View {
        VStack(alignment: .leading, spacing: 18) {
            let old = area.legacy.filter(gym.items.contains)
            if !old.isEmpty {
                ItemList(rows: old.map { id in
                    GymCheckRow(on: true, name: Catalog.shared.vocab.equipment.first { $0.id == id }?.shortLabel ?? id,
                                sub: "Old: stands for all of them") { gym.items.removeAll { $0 == id } }
                })
            }
            ForEach(Array(area.sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 6) {
                    if let h = section.0 { GroupHeading(h, inset: false) }
                    ItemList(rows: section.1.map { id in GymCheckRow.item(id, gym: $gym) })
                }
            }
        }
    }
}

/// Rows on one card.
struct ItemList<Row: View>: View {
    let rows: [Row]
    var body: some View {
        CardGroup {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                row.padding(.horizontal, Metrics.rowInset)
            }
        }
    }
}

/// A thing to tick, with its numbers behind a chevron once it's ticked.
struct GymCheckRow: View {
    let on: Bool
    let name: String
    var sub: String? = nil
    var detail: String? = nil
    var detailDimmed = false
    var destination: AnyView? = nil
    let toggle: () -> Void

    init(on: Bool, name: String, sub: String? = nil, detail: String? = nil, detailDimmed: Bool = false,
         destination: AnyView? = nil, toggle: @escaping () -> Void) {
        self.on = on; self.name = name; self.sub = sub; self.detail = detail; self.detailDimmed = detailDimmed
        self.destination = destination; self.toggle = toggle
    }

    static func item(_ id: String, gym: Binding<Gym>, detail: String? = nil, detailDimmed: Bool = false, destination: AnyView? = nil) -> GymCheckRow {
        let on = gym.wrappedValue.items.contains(id)
        return GymCheckRow(on: on, name: GymArea.name(id), sub: GymArea.sub(id), detail: detail, detailDimmed: detailDimmed,
                           destination: destination) {
            if on { gym.wrappedValue.items.removeAll { $0 == id } } else { gym.wrappedValue.items.append(id) }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2)
                        .foregroundStyle(on ? Palette.text : Palette.stroke)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                        if let sub { Text(sub).font(.footnote).foregroundStyle(Palette.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: sub == nil ? 50 : 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(on ? .isSelected : [])
            if on, let destination {
                NavigationLink { destination } label: {
                    HStack(spacing: 6) {
                        if let detail {
                            Text(detail).font(.subheadline).monospacedDigit()
                                .foregroundStyle(detailDimmed ? Palette.tertiary : Palette.secondary)
                        }
                        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Palette.tertiary)
                    }
                    .frame(minHeight: 50).contentShape(Rectangle())
                }
                .accessibilityLabel("\(name) weights\(detail.map { ": \($0)" } ?? "")")
            }
        }
    }
}

/// − n + for a count.
struct CountStepper: View {
    let label: String
    @Binding var count: Int
    var body: some View {
        HStack(spacing: 10) {
            round("minus", "One fewer \(label)") { count = max(0, count - 1) }.disabled(count == 0)
            Text("\(count)").font(.title3.weight(.heavy)).monospacedDigit().frame(minWidth: 28)
                .accessibilityLabel("\(count) \(label)")
            round("plus", "One more \(label)") { count += 1 }
        }
    }

    func round(_ symbol: String, _ a11y: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.bold)).frame(width: 44, height: 44)
                .foregroundStyle(Palette.text).overlay { Circle().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a11y)
    }
}

/// Two to four choices side by side, 44 pt tall, the chosen one solid.
struct ChoiceRow<T: Hashable>: View {
    let label: String
    let options: [(String, T)]
    @Binding var selection: T
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupHeading(label, inset: false)
            HStack(spacing: 6) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                    let on = o.1 == selection
                    Button { selection = o.1 } label: {
                        Text(o.0).font(.subheadline.weight(.bold)).frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(on ? Palette.onAccent : Palette.text)
                            .background(on ? Palette.accent : Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay { if !on { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// A number field with its name above it.
struct LabeledWell: View {
    let label: String
    let unit: String
    @Binding var value: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Not Eyebrow: names like "EZ bar" keep their capitals.
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.tertiary).lineLimit(1).minimumScaleFactor(0.8)
            NumberWell(unit: unit, value: $value, height: 56)
                .accessibilityLabel("\(label), \(unit)")
        }
    }
}

/// Tap-to-remove chips of numbers, and a field to add one.
struct NumberChips: View {
    let unit: String
    @Binding var values: [Double]
    var addLabel = "Add"
    @State private var adding: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(values.sorted(), id: \.self) { v in
                    Button { values.removeAll { $0 == v } } label: {
                        Text(TrainingMath.number(v)).font(.stamped(17)).frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(Palette.text)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(TrainingMath.number(v)) \(unit)")
                    .accessibilityHint("Removes it")
                }
            }
            HStack(spacing: 10) {
                NumberWell(unit: unit, value: $adding, height: 48).frame(width: 130)
                Button {
                    if let a = adding, a > 0, !values.contains(a) { values.append(a); values.sort() }
                    adding = nil
                } label: {
                    Text(addLabel).font(.subheadline.weight(.semibold)).padding(.horizontal, 18).frame(minHeight: 44)
                        .foregroundStyle(Palette.text).overlay { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                }
                .buttonStyle(.plain)
                .disabled((adding ?? 0) <= 0)
            }
        }
    }
}

extension Binding where Value == Gym {
    /// The gym's weights, made when first written.
    var weights: Binding<AvailableWeights> {
        Binding<AvailableWeights>(get: { wrappedValue.weights ?? AvailableWeights() }, set: { wrappedValue.weights = $0 })
    }
}

// MARK: Dumbbells

struct DumbbellsEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var gym: Gym
    @State private var extra: Double?

    var body: some View {
        let unit = model.units.load.rawValue
        let has = gym.items.contains("dumbbells") || gym.items.contains("adjustable_dumbbells")
        VStack(alignment: .leading, spacing: 18) {
            ItemList(rows: GymArea.dumbbells.items.map { GymCheckRow.item($0, gym: $gym) })
            if has {
                let r = range
                HStack(spacing: 10) {
                    LabeledWell(label: "From", unit: unit, value: Binding(get: { r.min }, set: { setRange(min: $0, max: r.max, step: r.step) }))
                    LabeledWell(label: "To", unit: unit, value: Binding(get: { r.max }, set: { setRange(min: r.min, max: $0, step: r.step) }))
                    LabeledWell(label: "Every", unit: unit, value: Binding(get: { r.step }, set: { setRange(min: r.min, max: r.max, step: $0) }))
                }
                VStack(alignment: .leading, spacing: 8) {
                    GroupHeading("On the rack", inset: false)
                    Text("Tap a pair that’s missing.").font(.subheadline).foregroundStyle(Palette.secondary)
                    let have = Set(available)
                    let shown = Array(Set(full).union(have)).sorted()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(shown, id: \.self) { w in
                            let on = have.contains(w)
                            Button { toggle(w) } label: {
                                Text(TrainingMath.number(w)).font(.stamped(17)).strikethrough(!on)
                                    .frame(maxWidth: .infinity, minHeight: 52)
                                    .foregroundStyle(on ? Palette.onIron : Palette.secondary)
                                    .background(on ? Palette.iron : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay { if !on { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.stroke, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) } }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(TrainingMath.number(w)) \(unit) pair")
                            .accessibilityValue(on ? "On the rack" : "Missing")
                        }
                    }
                    HStack(spacing: 10) {
                        Text(pairsWords(have: have)).font(.subheadline).foregroundStyle(Palette.secondary)
                        Spacer()
                        NumberWell(unit: unit, value: $extra, height: 44).frame(width: 110)
                        Button {
                            if let e = extra, e > 0 { var l = available; if !l.contains(e) { l.append(e) }; store(l) }
                            extra = nil
                        } label: {
                            Text("+ Pair").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                                .foregroundStyle(Palette.text).overlay { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                        }
                        .buttonStyle(.plain)
                        .disabled((extra ?? 0) <= 0)
                    }
                }
            }
        }
    }

    var defaults: (min: Double, max: Double, step: Double) { model.units.load == .kg ? (2, 40, 2) : (5, 80, 5) }

    var available: [Double] { gym.weights?.dumbbells?.available ?? AvailableWeights.Dumbbells.range(min: defaults.min, max: defaults.max, step: defaults.step).available }

    /// From, to and every: the stored range, or the one a list was cut from.
    var range: (min: Double?, max: Double?, step: Double?) {
        switch gym.weights?.dumbbells {
        case let .range(lo, hi, step)?: return (lo, hi, step)
        case let .list(l)?:
            let s = l.sorted()
            let gaps = zip(s, s.dropFirst()).map { (($1 - $0) * 1000).rounded() / 1000 }
            let step = Dictionary(grouping: gaps, by: { $0 }).max { $0.value.count < $1.value.count }?.key
            return (s.first, s.last, step ?? defaults.step)
        case nil: return (defaults.min, defaults.max, defaults.step)
        }
    }

    var full: [Double] {
        let r = range
        return AvailableWeights.Dumbbells.range(min: r.min ?? defaults.min, max: r.max ?? defaults.max, step: r.step ?? defaults.step).available
    }

    func setRange(min: Double?, max: Double?, step: Double?) {
        guard let min, let max, let step, step > 0, max >= min else { return }
        $gym.weights.wrappedValue.dumbbells = .range(min: min, max: max, step: step)
    }

    func toggle(_ w: Double) {
        var l = available
        if l.contains(w) { l.removeAll { $0 == w } } else { l.append(w) }
        store(l)
    }

    /// A full run is kept as a range; anything missing or extra as the list itself.
    func store(_ list: [Double]) {
        let l = Array(Set(list)).sorted()
        $gym.weights.wrappedValue.dumbbells = l == full ? range.min.flatMap { lo in range.max.flatMap { hi in range.step.map { .range(min: lo, max: hi, step: $0) } } } : .list(l)
    }

    func pairsWords(have: Set<Double>) -> String {
        let missing = full.filter { !have.contains($0) }
        let pairs = "\(have.count) \(have.count == 1 ? "pair" : "pairs")"
        guard !missing.isEmpty else { return pairs }
        return pairs + ", no " + missing.map { TrainingMath.number($0) + "s" }.joined(separator: ", ")
    }
}

// MARK: Barbell and plates

struct BarbellEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var gym: Gym

    var body: some View {
        let lb = model.units.load == .lb
        let unit = model.units.load.rawValue
        VStack(alignment: .leading, spacing: 18) {
            ItemList(rows: GymArea.barbell.items.map { GymCheckRow.item($0, gym: $gym) })
            let bars: [(String, String, WritableKeyPath<AvailableWeights, Double?>, Double)] = [
                ("barbell", "Barbell", \.barbell, lb ? 45 : 20), ("ez_bar", "EZ bar", \.ez_bar, lb ? 25 : 10),
                ("trap_bar", "Trap bar", \.trap_bar, lb ? 55 : 25),
            ].filter { gym.items.contains($0.0) }
            if !bars.isEmpty {
                HStack(spacing: 10) {
                    ForEach(bars, id: \.0) { bar in
                        LabeledWell(label: bar.1, unit: unit, value: Binding(
                            get: { gym.weights?[keyPath: bar.2] ?? bar.3 },
                            set: { v in $gym.weights.wrappedValue[keyPath: bar.2] = v.flatMap { $0 > 0 && ($0 != bar.3 || bar.0 == "barbell") ? $0 : nil } }))
                    }
                }
            }
            if gym.items.contains("barbell") || gym.items.contains("weight_plates") || gym.items.contains("ez_bar") || gym.items.contains("trap_bar") {
                VStack(alignment: .leading, spacing: Metrics.headingSpacing) {
                    let plates = gym.weights?.plates ?? []
                    let sizes = Array(Set((lb ? [55, 45, 35, 25, 15, 10, 5, 2.5] : [25, 20, 15, 10, 5, 2.5, 1.25]) + plates)).sorted(by: >)
                    CardGroup(heading: "Plates, each side") {
                    ForEach(sizes, id: \.self) { size in
                        HStack(spacing: 14) {
                            PlateView(weight: size, kg: !lb, scale: 0.36).frame(width: 22)
                            Text("\(TrainingMath.number(size)) \(unit)").font(.title3.weight(.bold)).monospacedDigit()
                            Spacer()
                            CountStepper(label: "\(TrainingMath.number(size)) \(unit) plates", count: Binding(
                                get: { plates.filter { $0 == size }.count },
                                set: { n in
                                    var p = (gym.weights?.plates ?? []).filter { $0 != size }
                                    p += Array(repeating: size, count: n)
                                    $gym.weights.wrappedValue.plates = p.sorted(by: >)
                                }))
                        }
                        .padding(.horizontal, Metrics.rowInset).frame(minHeight: 60)
                    }
                    }
                    let bar = gym.weights?.barbell ?? (lb ? 45 : 20)
                    if gym.items.contains("barbell"), !plates.isEmpty {
                        HStack(alignment: .firstTextBaseline) {
                            Text("All on").font(.subheadline).foregroundStyle(Palette.secondary)
                            Spacer()
                            Text("\(TrainingMath.number(bar + 2 * plates.reduce(0, +))) \(unit)").font(.title2.weight(.heavy)).monospacedDigit()
                        }
                        .padding(.top, 14)
                    }
                }
            }
        }
    }
}

// MARK: Kettlebells

struct KettlebellsEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var gym: Gym

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ItemList(rows: GymArea.kettlebells.items.map { GymCheckRow.item($0, gym: $gym) })
            if gym.items.contains("kettlebells") {
                let user = model.units.load.rawValue
                let unit = gym.weights?.kettlebell_unit ?? user
                // The numbers stay as typed: switching says what's printed on them.
                ChoiceRow(label: "Marked in", options: [("lb", "lb"), ("kg", "kg")], selection: Binding(
                    get: { unit }, set: { $gym.weights.wrappedValue.kettlebell_unit = $0 == user ? nil : $0 }))
                VStack(alignment: .leading, spacing: 8) {
                    GroupHeading("Bells here, \(unit)", inset: false)
                    if !(gym.weights?.kettlebells ?? []).isEmpty {
                        Text("Tap one to take it off.").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    NumberChips(unit: unit, values: Binding(
                        get: { gym.weights?.kettlebells ?? [] },
                        set: { $gym.weights.wrappedValue.kettlebells = $0.isEmpty ? nil : $0 }))
                }
            }
        }
    }
}

// MARK: Machines

struct MachinesEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var gym: Gym

    var body: some View {
        let unit = model.units.load.rawValue
        VStack(alignment: .leading, spacing: 18) {
            if gym.items.contains("machines") {
                Text("“Gym machines” is now this list. Until you tick one, plans can still pick any of them.")
                    .font(.subheadline).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            CardGroup {
            HStack {
                    Text("Step for new machines").font(.body.weight(.semibold))
                    Spacer()
                    NumberWell(unit: unit, value: Binding(
                        get: { gym.weights?.machine_step ?? (unit == "kg" ? 5 : 10) },
                        set: { v in $gym.weights.wrappedValue.machine_step = v.flatMap { $0 > 0 ? $0 : nil } }), height: 48)
                        .frame(width: 120)
                }
    .padding(.horizontal, Metrics.rowInset).frame(minHeight: 60)
            }
            ForEach(GymArea.machineSections, id: \.0) { section in
                VStack(alignment: .leading, spacing: 6) {
                    GroupHeading(section.0, inset: false)
                    ItemList(rows: section.1.map { id in
                        let d = MachineSummary.detail(id, gym: gym, unit: unit)
                        var row = GymCheckRow.item(id, gym: $gym, detail: d.text, detailDimmed: d.isDefault,
                                                   destination: AnyView(MachineEditor(id: id, gym: $gym)))
                        let toggle = row.toggle
                        // The first named machine replaces the old "every machine" tick.
                        row = GymCheckRow(on: row.on, name: row.name, sub: row.sub, detail: row.detail, detailDimmed: row.detailDimmed,
                                          destination: row.destination) {
                            toggle()
                            if gym.items.contains(id) { gym.items.removeAll { $0 == "machines" } }
                        }
                        return row
                    })
                }
            }
        }
    }
}

enum MachineSummary {
    /// "5 kg steps", "Uneven", "Plates", "Bar 15 lb"; dimmed when it's still the gym's step.
    static func detail(_ id: String, gym: Gym, unit: String) -> (text: String, isDefault: Bool) {
        let w = gym.weights
        if id == "smith_machine" {
            return w?.smith_bar.map { ("Bar \(TrainingMath.number($0)) \(unit)", false) } ?? ("Bar not set", true)
        }
        guard let m = w?.machines?[id] else {
            if id == "leg_press" { return ("Plates", true) }
            return ("\(TrainingMath.number(w?.machine_step ?? (unit == "kg" ? 5 : 10))) \(unit) steps", true)
        }
        if m.all.count > 1 { return ("\(m.all.count) here", false) }
        if m.plates ?? (id == "leg_press") { return ("Plates", false) }
        if m.values != nil { return ("Uneven", false) }
        let u = m.unit ?? unit
        return ("\(TrainingMath.number(m.step ?? w?.machine_step ?? (u == "kg" ? 5 : 10))) \(u) steps", false)
    }
}

/// One machine's numbers: how it loads, what's printed on its stack, and add-ons.
struct MachineEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String
    @Binding var gym: Gym
    @State private var adding: Double?
    /// Which of the gym's machines of this kind is open (0 is the first).
    @State private var index = 0
    @State private var guess: MachineHistory.Guess?
    @State private var confirmRemove = false

    /// Every machine of this kind: the entry, with its others.
    var base: Binding<MachineWeights> {
        Binding(get: { gym.weights?.machines?[id] ?? MachineWeights() },
                set: { new in
                    var all = gym.weights?.machines ?? [:]
                    all[id] = new == MachineWeights() ? nil : new
                    $gym.weights.wrappedValue.machines = all.isEmpty ? nil : all
                })
    }

    /// The one open now.
    var m: Binding<MachineWeights> {
        Binding(get: { base.wrappedValue.variant(index) },
                set: { new in
                    var b = base.wrappedValue
                    if index == 0 {
                        var first = new
                        first.others = b.others
                        b = first
                    } else if (b.others ?? []).indices.contains(index - 1) {
                        let k = index - 1
                        var o = new
                        o.others = nil
                        b.others?[k] = o
                    }
                    base.wrappedValue = b
                })
    }

    var count: Int { base.wrappedValue.all.count }
    var label: (Int) -> String { { base.wrappedValue.label($0, machine: GymArea.name(id)) } }

    /// Two or more of this machine: pick the one to edit, and its name.
    @ViewBuilder var whichOne: some View {
        if count > 1 {
            if count <= 3 {
                ChoiceRow(label: "Which one", options: (0..<count).map { (label($0), $0) }, selection: $index)
            } else {
                Picker("Which one", selection: $index) { ForEach(0..<count, id: \.self) { Text(label($0)).tag($0) } }
                    .pickerStyle(.menu).tint(Palette.text)
            }
            CardGroup {
                LabeledField(label: "Name") {
                    TextField("\(GymArea.name(id)) \(index + 1)", text: Binding(get: { m.wrappedValue.name ?? "" },
                                                                             set: { m.wrappedValue.name = $0.isEmpty ? nil : $0 }))
                }
            }
        }
    }

    /// "+ Another lat pulldown", and taking an extra one away.
    @ViewBuilder var anotherOne: some View {
        HStack(spacing: 10) {
            if count < 6 {
                Button {
                    var b = base.wrappedValue
                    b.others = (b.others ?? []) + [MachineWeights()]
                    base.wrappedValue = b
                    index = count - 1
                } label: {
                    Text("+ Another \(GymArea.name(id).lowercased())").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                        .foregroundStyle(Palette.text).overlay { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if index > 0 {
                Button(role: .destructive) { confirmRemove = true } label: {
                    Text("Remove").font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: 44)
                }
                .buttonStyle(.plain).foregroundStyle(Palette.danger)
                .accessibilityLabel("Remove \(label(index))")
                .confirmationDialog("Remove \(label(index))?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) {
                        var b = base.wrappedValue
                        b.others?.remove(at: index - 1)
                        if b.others?.isEmpty == true { b.others = nil }
                        index -= 1
                        base.wrappedValue = b
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    /// "47.5 and 70 kg, logged as 104.5 and 154 lb": round numbers in the other unit.
    @ViewBuilder func history(unit: String, userUnit: String) -> some View {
        // The history can't tell two of a kind apart, so it speaks only when there's one.
        if let g = guess, count == 1 {
            let list = { (v: [Double]) in v.map { TrainingMath.number($0) }.joined(separator: " and ") }
            VStack(alignment: .leading, spacing: 6) {
                GroupHeading("In your history", inset: false)
                Text("\(list(g.printed)) \(g.unit), logged as \(list(g.logged)) \(userUnit)")
                    .font(.body).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                if unit != g.unit {
                    Button { m.wrappedValue.unit = g.unit == userUnit ? nil : g.unit } label: {
                        Text("Mark it in \(g.unit)").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                            .foregroundStyle(Palette.text).overlay { Capsule().strokeBorder(Palette.stroke, lineWidth: 1.5) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    var body: some View {
        let userUnit = model.units.load.rawValue
        let w = m.wrappedValue
        let unit = w.unit ?? userUnit
        let plates = w.plates ?? (id == "leg_press")
        let fallback = unit == userUnit ? (gym.weights?.machine_step ?? (unit == "kg" ? 5 : 10)) : (unit == "kg" ? 5 : 10)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                drawing(plates: plates, unit: unit, fallback: fallback).frame(maxWidth: .infinity).frame(minHeight: 120)
                if id != "smith_machine" { whichOne }
                if id == "smith_machine" {
                    LabeledWell(label: "The bar counts as", unit: userUnit, value: Binding(
                        get: { gym.weights?.smith_bar }, set: { $gym.weights.wrappedValue.smith_bar = $0.flatMap { $0 >= 0 ? $0 : nil } }))
                    Text(userUnit == "kg" ? "Smith bars vary: many count as 7–11 kg, some are counterbalanced."
                         : "Smith bars vary: many count as 15–25 lb, some are counterbalanced.")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                } else {
                    if id == "cable_machine" {
                        ChoiceRow(label: "Stacks", options: [("1 stack", 1), ("2 stacks", 2)], selection: Binding(
                            get: { w.stacks ?? 1 }, set: { m.wrappedValue.stacks = $0 == 1 ? nil : $0 }))
                    } else {
                        ChoiceRow(label: "Loads with", options: [("Weight stack", false), ("Plates", true)], selection: Binding(
                            get: { plates }, set: { m.wrappedValue.plates = $0 == (id == "leg_press") ? nil : $0 }))
                    }
                    if plates && id != "cable_machine" { plateSettings(userUnit: userUnit, unit: unit) } else {
                        stackSettings(unit: unit, userUnit: userUnit, fallback: fallback)
                        history(unit: unit, userUnit: userUnit)
                    }
                    anotherOne
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
        }
        .screenBackground()
        .navigationTitle(GymArea.name(id))
        .task {
            let (db, units, gymId, machine) = (model.db, model.units, gym.id, id)
            guess = await Task.detached { MachineHistory.guess(kg: (try? MachineHistory.loads(db, machine: machine, gymId: gymId)) ?? [], units: units) }.value
            if DebugFlags.bool("OpenWeightsGymAnother"), count == 1 { // simulator screenshots
                var b = base.wrappedValue
                b.others = [MachineWeights(unit: "kg", min: 5, step: 5, max: 100, name: "By the window")]
                base.wrappedValue = b
                index = 1
            }
        }
    }

    @ViewBuilder func drawing(plates: Bool, unit: String, fallback: Double) -> some View {
        let w = m.wrappedValue
        if id == "smith_machine" {
            BarbellView(plates: [], kg: model.units.load == .kg, scale: 1, kind: "smith_machine")
        } else if plates && id != "cable_machine" {
            let sizes = Array(Set(gym.weights?.plates ?? [])).sorted(by: >)
            EdgeBarView(plates: sizes.isEmpty ? (model.units.load == .kg ? [20, 10] : [45, 25]) : sizes, kg: model.units.load == .kg,
                        unit: model.units.load.rawValue, machine: true)
        } else {
            let pins = w.pins(defaultStep: w.step ?? fallback)
            WeightStackView(pins: pins, pin: pins[min(pins.count - 1, pins.count / 2)], rows: 8, scale: 0.85).frame(width: 190)
        }
    }

    @ViewBuilder func stackSettings(unit: String, userUnit: String, fallback: Double) -> some View {
        let w = m.wrappedValue
        ChoiceRow(label: "Stack marked in", options: [("lb", "lb"), ("kg", "kg")], selection: Binding(
            get: { unit }, set: { m.wrappedValue.unit = $0 == userUnit ? nil : $0 }))
        ChoiceRow(label: "Plates on the stack", options: [("Even steps", false), ("Uneven", true)], selection: Binding(
            get: { w.values != nil },
            set: { uneven in
                if uneven { m.wrappedValue.values = w.pins(defaultStep: w.step ?? fallback).prefix(12).map { $0 } }
                else { m.wrappedValue.values = nil }
            }))
        if w.values != nil {
            VStack(alignment: .leading, spacing: 8) {
                GroupHeading("Stack, lightest first (\(unit))", inset: false)
                NumberChips(unit: unit, values: Binding(get: { w.values ?? [] }, set: { m.wrappedValue.values = $0 }), addLabel: "+ Number")
            }
        } else {
            HStack(spacing: 10) {
                LabeledWell(label: "Lightest", unit: unit, value: Binding(get: { w.min ?? w.step ?? fallback },
                                                                         set: { m.wrappedValue.min = $0.flatMap { $0 > 0 ? $0 : nil } }))
                LabeledWell(label: "Step", unit: unit, value: Binding(get: { w.step ?? fallback },
                                                                     set: { m.wrappedValue.step = $0.flatMap { $0 > 0 ? $0 : nil } }))
                LabeledWell(label: "Heaviest", unit: unit, value: Binding(get: { w.max }, set: { m.wrappedValue.max = $0.flatMap { $0 > 0 ? $0 : nil } }))
            }
        }
        // Add-ons smaller than the smallest jump between pins.
        let pins = w.pins(defaultStep: w.step ?? fallback)
        let gap = zip(pins, pins.dropFirst()).map { $1 - $0 }.min() ?? (w.step ?? fallback)
        let options = (unit == "kg" ? [1.25, 2.5, 5] : [2.5, 5, 10]).filter { $0 < gap - 0.001 }
        if !options.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                GroupHeading("Add-on weights, \(unit)", inset: false)
                HStack(spacing: 8) {
                    ForEach(options, id: \.self) { a in
                        Toggle(TrainingMath.number(a), isOn: Binding(
                            get: { (w.addons ?? []).contains(a) },
                            set: { on in
                                var l = (w.addons ?? []).filter { $0 != a }
                                if on { l.append(a) }
                                m.wrappedValue.addons = l.isEmpty ? nil : l.sorted()
                            }))
                            .toggleStyle(ChipToggleStyle())
                    }
                }
            }
        }
    }

    @ViewBuilder func plateSettings(userUnit: String, unit: String) -> some View {
        let w = m.wrappedValue
        CardGroup {
            Toggle("Count the sled", isOn: Binding(get: { w.sled != nil }, set: { m.wrappedValue.sled = $0 ? (w.sled ?? 0) : nil }))
                .font(.body.weight(.semibold)).toggleStyle(ChalkToggleStyle()).cardRowPadding()
        }
        if w.sled != nil {
            LabeledWell(label: "The sled weighs", unit: unit, value: Binding(get: { w.sled }, set: { m.wrappedValue.sled = $0 ?? 0 }))
        }
        let plates = Array(Set(gym.weights?.plates ?? [])).sorted(by: >)
        HStack(alignment: .firstTextBaseline) {
            Text("Plates").font(.body.weight(.semibold))
            Spacer()
            Text(plates.isEmpty ? "Set under Barbell" : plates.map { TrainingMath.number($0) }.joined(separator: ", ") + " \(userUnit)")
                .font(.subheadline).monospacedDigit().foregroundStyle(Palette.secondary)
        }
        .frame(minHeight: 44)
    }
}

// MARK: Cables

struct CablesEditor: View {
    @Binding var gym: Gym
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ItemList(rows: GymArea.cables.items.map { GymCheckRow.item($0, gym: $gym) })
            if gym.items.contains("cable_machine") {
                CardGroup {
                    NavigationLink { MachineEditor(id: "cable_machine", gym: $gym) } label: { CardRow(title: "Stacks and weights") }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: Climbing

struct ClimbingEditor: View {
    @Binding var gym: Gym
    static let walls: [(id: String, kind: Climb.Kind)] = [("bouldering_wall", .boulder), ("rope_wall", .rope)]

    var body: some View {
        ItemList(rows: Self.walls.map { wall in
            GymCheckRow.item(wall.id, gym: $gym, detail: ClimbingGrades.scaleName(gym.grades.scale(wall.kind)),
                             destination: AnyView(WallGradesView(gym: $gym, kind: wall.kind)))
        })
    }
}
