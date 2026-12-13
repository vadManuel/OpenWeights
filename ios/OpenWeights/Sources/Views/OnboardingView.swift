import OpenWeightsKit
import SwiftUI
import UserNotifications

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 30
    @State private var step = max(1, UserDefaults.standard.integer(forKey: "OpenWeightsOnboardingStep")) // simulator: a step
    @State private var metric = Locale.current.measurementSystem == .metric
    @State private var experience = "beginner"
    @State private var goal = "general_fitness"
    @State private var sessions = 3
    @State private var minutes = 60
    @State private var presetId = "commercial_gym"
    @State private var server = ""
    // Optional body data, for calories (#12).
    @State private var sex: String?
    @State private var birthYear: Int?
    @State private var heightCm: Double?
    @State private var weight: Double?
    @State private var neck: Double?
    @State private var waist: Double?
    @State private var hips: Double?
    @State private var skinfolds: [String: Double] = [:]
    @State private var calipers = false
    @State private var ownServer = false
    /// Backups found in iCloud on a fresh install: offered once, before setup.
    @State private var found: [CloudBackup.Entry]?

    private var serverURL: URL? {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(url.scheme ?? ""), url.host() != nil else { return nil }
        return url
    }

    private let goals = [("strength", "Get stronger"), ("hypertrophy", "Build muscle"), ("general_fitness", "General fitness"),
                         ("endurance", "Endurance"), ("fat_loss", "Lose fat")]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(1...lastStep, id: \.self) { n in Capsule().fill(n <= step ? Palette.accent : Palette.stroke).frame(height: 5) }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            .accessibilityElement().accessibilityLabel("Step \(step) of \(lastStep)")

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    switch step {
                    case 1: aboutYou
                    case 2: yourBody
                    case 3: yourWeek
                    case 4: alerts
                    case 5 where model.healthAvailable: healthStep
                    default: connect
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)

            HStack(spacing: 10) {
                if step > 1 {
                    Button("Back") { withAnimation { step -= 1 } }.buttonStyle(SecondaryButtonStyle(height: 56)).frame(width: 110)
                }
                if step == 2 {
                    Button("Leave blank") { clearBody(); withAnimation { step += 1 } }.buttonStyle(SecondaryButtonStyle(height: 56)).frame(width: 110)
                }
                if step == 5 && model.healthAvailable {
                    Button("Not now") { withAnimation { step += 1 } }
                        .buttonStyle(SecondaryButtonStyle(height: 56)).frame(width: 110)
                    Button("Connect") {
                        Task {
                            await model.connectHealth(read: false)
                            withAnimation { step += 1 }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                } else if step == 4 {
                    Button("Not now") {
                        UserDefaults.standard.set(true, forKey: AppModel.alertsNotNowKey)
                        withAnimation { step += 1 }
                    }
                    .buttonStyle(SecondaryButtonStyle(height: 56)).frame(width: 110)
                    Button("Allow") {
                        UserDefaults.standard.set(false, forKey: AppModel.alertsNotNowKey)
                        Task {
                            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                            withAnimation { step += 1 }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                } else {
                    Button(step == lastStep ? "Get started" : "Continue") {
                        if step < lastStep { withAnimation { step += 1 } } else { finish() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(step == lastStep && serverURL == nil)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
        }
        .screenBackground()
        .onAppear { if server.isEmpty { server = model.serverURL.absoluteString } }
        .task {
            guard await model.backup.available(), let list = try? await model.backup.list(), !list.isEmpty else { return }
            found = list
        }
        .sheet(isPresented: .init(get: { found != nil }, set: { if !$0 { found = nil } })) {
            RestoreSheet(fromSettings: false, preloaded: found)
        }
    }

    // MARK: Steps

    @ViewBuilder var aboutYou: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Train with a coach that lives in your chat").font(.stamped(titleSize)).foregroundStyle(Palette.text)
            Text("Your history stays on this phone. Your assistant plans from a summary you control.")
                .font(.body).foregroundStyle(Palette.secondary)
        }
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Main goal")
            FlowLayout(spacing: 8) {
                ForEach(goals, id: \.0) { id, label in
                    Toggle(label, isOn: Binding(get: { goal == id }, set: { if $0 { goal = id } })).toggleStyle(ChipToggleStyle())
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Experience")
            Picker("Experience", selection: $experience) {
                Text("Beginner").tag("beginner")
                Text("Intermediate").tag("intermediate")
                Text("Advanced").tag("advanced")
            }
            .pickerStyle(.segmented).controlSize(.large)
        }
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Units")
            Picker("Units", selection: $metric) {
                Text("kg and km").tag(true)
                Text("lb and mi").tag(false)
            }
            .pickerStyle(.segmented).controlSize(.large)
        }
    }

    /// Optional: for calorie estimates. Nothing here is required.
    @ViewBuilder var yourBody: some View {
        let units: Units = metric ? .metric : .imperial
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow("Optional")
            Text("About your body").font(.stamped(titleSize)).foregroundStyle(Palette.text)
            Text("For calorie estimates. Without sex, birth year, height and weight, the app won't guess them.")
                .font(.body).foregroundStyle(Palette.secondary)
        }
        VStack(spacing: 0) {
            BodyBasicsRows(sex: $sex, birthYear: $birthYear, heightCm: $heightCm, units: units)
                .padding(.horizontal, 16).frame(minHeight: 50)
            HStack {
                Text("Weight").foregroundStyle(Palette.text)
                Spacer()
                NumberWell(unit: units.body_weight.rawValue, value: $weight, height: 44).frame(width: 104)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        .tint(Palette.text)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        VStack(alignment: .leading, spacing: 10) {
            Text("Have a tape measure? Neck and waist give a body-fat estimate, for closer numbers. Also optional.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
            VStack(spacing: 4) {
                MeasureRow(label: "Neck", how: TapeGuide.neck, unit: units.lengthUnit, value: $neck)
                MeasureRow(label: "Waist", how: TapeGuide.waist(sex), unit: units.lengthUnit, value: $waist)
                if sex == "female" { MeasureRow(label: "Hips", how: TapeGuide.hips, unit: units.lengthUnit, value: $hips) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            DisclosureGroup(isExpanded: $calipers) {
                VStack(spacing: 4) {
                    CaliperRows(sex: sex, values: $skinfolds)
                    Text(CaliperGuide.footer).font(.footnote).foregroundStyle(Palette.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 8)
            } label: {
                Text("I have skinfold calipers (optional)").foregroundStyle(Palette.text)
            }
            .tint(Palette.secondary)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text(BodyView.privacy).font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
        }
    }

    func clearBody() { sex = nil; birthYear = nil; heightCm = nil; weight = nil; neck = nil; waist = nil; hips = nil; skinfolds = [:] }

    @ViewBuilder var yourWeek: some View {
        Text("Your week").font(.stamped(titleSize)).foregroundStyle(Palette.text)
        VStack(spacing: 0) {
            Stepper(value: $sessions, in: 1...7) {
                Text("\(sessions) workouts a week").monospacedDigit().foregroundStyle(Palette.text)
            }
            .padding(.horizontal, 16).frame(minHeight: 56)
            Divider().overlay(Palette.hairline).padding(.leading, 16)
            Stepper(value: $minutes, in: 15...150, step: 15) {
                Text("\(minutes) minutes each").monospacedDigit().foregroundStyle(Palette.text)
            }
            .padding(.horizontal, 16).frame(minHeight: 56)
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Where you train")
            VStack(spacing: 0) {
                ForEach(Catalog.shared.presets) { p in
                    Button { presetId = p.id } label: {
                        HStack {
                            Text(p.name).foregroundStyle(Palette.text)
                            Spacer()
                            if p.id == presetId { Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Palette.accentText) }
                        }
                        .padding(.horizontal, 16).frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(p.id == presetId ? .isSelected : [])
                    if p.id != Catalog.shared.presets.last?.id { Divider().overlay(Palette.hairline).padding(.leading, 16) }
                }
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text("You can edit equipment and add gyms later, or ask your assistant to.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
        }
    }

    /// The one notification the app sends, shown before asking for it.
    /// Apple Health is a step of its own where the device has it (not on iPad).
    var lastStep: Int { model.healthAvailable ? 6 : 5 }

    @ViewBuilder var healthStep: some View {
        Text("Apple Health").font(.stamped(titleSize)).foregroundStyle(Palette.text)
        VStack(alignment: .leading, spacing: 0) {
            Text("FROM HEALTH").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).padding(.bottom, 8)
            ForEach(HealthItemsList.reads, id: \.1) { item in
                Label(item.1, systemImage: item.0).font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(minHeight: 44)
            }
            Text("TO HEALTH").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).padding(.top, 18).padding(.bottom, 8)
            Label("Workouts you do here", systemImage: "dumbbell").font(.body.weight(.semibold)).foregroundStyle(Palette.text).frame(minHeight: 44)
            Text(HealthView.privacy).font(.footnote).foregroundStyle(Palette.secondary).padding(.top, 12)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder var alerts: some View {
        Text("Know when rest is done").font(.stamped(titleSize)).foregroundStyle(Palette.text)
        Text("With the phone locked or in your pocket, OpenWeights tells you when it\u{2019}s time for the next set. Nothing else.")
            .font(.body.weight(.medium)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 18) {
            Text("6:42").font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(Palette.text)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "dumbbell.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.accent)
                    .frame(width: 38, height: 38)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rest\u{2019}s up").font(.subheadline.weight(.bold))
                    Text("Next: Back squat, \(metric ? "125 kg" : "280 lb") × 5").font(.subheadline)
                }
                .foregroundStyle(Palette.text)
                Spacer(minLength: 0)
                Text("now").font(.footnote).foregroundStyle(Palette.secondary)
            }
            .padding(14)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .padding(.top, 22).padding([.horizontal, .bottom], 14)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example: a lock screen alert saying Rest\u{2019}s up, next: back squat.")
    }

    @ViewBuilder var connect: some View {
        Text("You're set").font(.stamped(titleSize)).foregroundStyle(Palette.text)
        VStack(alignment: .leading, spacing: 18) {
            stepRow(1, "Copy your private connector link. It's on the Today screen once you start.")
            stepRow(2, "In Claude: Settings → Connectors → Add custom connector, and paste it.")
            stepRow(3, "Ask: \u{201C}Plan tomorrow's workout with OpenWeights.\u{201D}")
        }
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $ownServer) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("https://…", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 14).frame(minHeight: 50)
                        .background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if serverURL == nil {
                        Text("Enter a full address starting with https://").font(.footnote).foregroundStyle(Palette.warning)
                    }
                }
                .padding(.top, 10)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use my own server").foregroundStyle(Palette.text)
                    Text(serverURL?.host() ?? server).font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            .tint(Palette.secondary)
            .padding(16)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text("Where your encrypted summary syncs. Change this only if you run your own.")
                .font(.footnote).foregroundStyle(Palette.secondary).padding(.horizontal, 4)
        }
    }

    func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                .frame(width: 30, height: 30).background(Palette.well, in: Circle())
            Text(text).font(.body).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    func finish() {
        let preset = Catalog.shared.presets.first { $0.id == presetId }!
        let units: Units = metric ? .metric : .imperial
        model.completeOnboarding(units: units, experience: experience, goal: goal,
                                 sessionsPerWeek: sessions, minutes: minutes, preset: preset,
                                 server: serverURL ?? model.serverURL)
        // The optional body data, after the profile exists.
        if sex != nil || birthYear != nil || heightCm != nil {
            model.setProfile { $0.sex = sex; $0.birth_year = birthYear; $0.height_cm = heightCm }
        }
        if let weight { model.logWeight(weight) }
        if neck != nil || waist != nil || hips != nil { model.saveMeasurements(neck: neck, waist: waist, hips: hips) }
        if !skinfolds.isEmpty { model.saveSkinfolds(skinfolds) }
        Task { await model.readHealth(force: true, full: true) } // connected a step earlier
        model.message = nil
    }
}
