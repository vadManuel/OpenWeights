import OpenWeightsKit
import SwiftUI

// You › Apple Health (#13): connect, what comes in, whether workouts are saved.
// Canvas page "Apple Health: connect, read, save".

/// The kinds of workout Health can bring in, in the order they're listed.
enum HealthKinds {
    static let all: [(modality: String, name: String, symbol: String)] = [
        ("run", "Runs", "figure.run"), ("bike", "Rides", "figure.outdoor.cycle"), ("walk", "Walks", "figure.walk"),
        ("hike", "Hikes", "figure.hiking"), ("swim", "Swims", "figure.pool.swim"), ("row", "Rows", "figure.rower"),
        ("elliptical", "Elliptical", "figure.elliptical"), ("stair", "Stairs", "figure.stair.stepper"),
        ("jump_rope", "Jump rope", "figure.jumprope"), ("climb", "Climbing", "figure.climbing"),
        ("other", "Other workouts", "figure.mixed.cardio"),
    ]

    /// "All but walks", "All", or the ones on.
    static func summary(_ s: HealthSettings) -> String {
        let off = all.filter { !s.brings($0.modality) }.map { $0.name.lowercased() }
        let on = all.filter { s.brings($0.modality) }.map(\.name)
        if off.isEmpty { return "All" }
        if on.isEmpty { return "None" }
        if off.count <= 2 { return "All but " + off.joined(separator: " and ") }
        return on.count <= 2 ? on.joined(separator: ", ") : "\(on[0]), \(on[1].lowercased()) +\(on.count - 2)"
    }
}

/// The items read and saved, the same list before connecting and in onboarding.
struct HealthItemsList: View {
    static let reads: [(String, String)] = [("figure.run", "Runs, rides and other workouts"), ("scalemass", "Weight and body fat"),
                                             ("heart", "Resting heart rate and HRV"), ("bed.double", "Sleep"), ("lungs", "VO\u{2082} max")]
    var body: some View {
        Section("From Health") {
            ForEach(Self.reads, id: \.1) { RowLabel($0.1, systemImage: $0.0) }
        }
        Section {
            RowLabel("Workouts you do here", systemImage: "dumbbell")
        } header: { Text("To Health") } footer: {
            Text(HealthView.privacy)
        }
    }
}

struct HealthView: View {
    @Environment(AppModel.self) private var model
    static let settingsPath = "Settings › Health › Data Access & Devices › OpenWeights"
    static let privacy = "Workouts from Health go to your assistant like any workout. Body data only if you share it."

    var body: some View {
        Form {
            Group {
                if model.health.settings.connected { connected } else { HealthItemsList() }
            }
            .solidRows()
        }
        .toggleStyle(ChalkToggleStyle())
        .tint(Palette.accentText)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Apple Health")
        .navigationBarTitleDisplayMode(.inline)
        // Starts a read and lets go at once: a long read shows in the status row, not as a
        // list held pulled down for minutes.
        .refreshable { if model.health.settings.connected { Task { await model.readHealth(force: true) } } }
        .safeAreaInset(edge: .bottom) {
            if !model.health.settings.connected {
                Button("Connect Apple Health") { Task { await model.connectHealth() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder var connected: some View {
        Section { status }
        Section("From Health") {
            NavigationLink { HealthKindsView() } label: {
                LabeledContent { Text(HealthKinds.summary(model.health.settings)) } label: { RowLabel("Workouts", systemImage: "figure.run") }
            }
            metric("Weight", "scalemass", "weight_kg") { "\(TrainingMath.number(model.units.bodyWeight(fromKg: $0))) \(model.units.body_weight.rawValue)" }
            metric("Body fat", "percent", "body_fat_pct") { "\(TrainingMath.number($0, places: 0)) %" }
            metric("Resting heart rate", "heart", "resting_hr") { "\(Int($0.rounded())) bpm" }
            metric("HRV", "waveform.path.ecg", "hrv_ms") { "\(Int($0.rounded())) ms" }
            metric("Sleep", "bed.double", "sleep_hours", night: true) { h in
                let m = Int((h * 60).rounded())
                return "\(m / 60) h \(m % 60)"
            }
            metric("VO\u{2082} max", "lungs", "vo2max") { TrainingMath.number($0, places: 1) }
        }
        Section {
            Toggle("Save workouts", isOn: Binding(get: { model.health.settings.saveWorkouts }, set: { model.setSaveWorkouts($0) }))
        } header: { Text("To Health") } footer: {
            if model.health.saveDenied && model.health.settings.saveWorkouts {
                Text("iOS isn't letting OpenWeights save workouts. Turn it on in \(Self.settingsPath).").foregroundStyle(Palette.danger)
            } else {
                Text("To change what Health shares: \(Self.settingsPath).")
            }
        }
    }

    @ViewBuilder var status: some View {
        let h = model.health
        if h.reading && (h.lastRead == nil || h.readBackTo != nil) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ProgressView().fixedSize()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reading Health…").font(.headline).foregroundStyle(Palette.text)
                    if let back = h.readBackTo {
                        Text("Back to \(back.formatted(.dateTime.month(.abbreviated).year()))").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else if h.failed {
            notice("Couldn't read Health", "Pull down to try again.", warning: true)
        } else if h.nothingCameIn {
            notice("Nothing came in from Health", "Turn items on in \(Self.settingsPath).", warning: false)
        } else {
            HStack(spacing: 10) {
                Circle().fill(Palette.done).frame(width: 10, height: 10)
                Text(h.lastRead.map { "Read \($0.formatted(.relative(presentation: .named)))" } ?? "Connected").font(.headline)
                Spacer()
                if h.reading { ProgressView().fixedSize() }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
        }
    }

    func notice(_ title: String, _ line: String, warning: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: warning ? "exclamationmark.triangle" : "heart").foregroundStyle(warning ? Palette.danger : Palette.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Palette.text)
                Text(line).font(.subheadline).foregroundStyle(Palette.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    func metric(_ title: String, _ symbol: String, _ type: String, night: Bool = false, _ value: (Double) -> String) -> some View {
        let m = model.latestMetric(type)
        return LabeledContent {
            Text(m.map { "\(value($0.value)), \(when($0.date, night: night))" } ?? "–")
        } label: { RowLabel(title, systemImage: symbol) }
    }

    func when(_ day: String, night: Bool) -> String {
        if day == model.today { return night ? "last night" : "today" }
        if day == model.calendar.adding(days: -1, to: model.today) { return night ? "the night before" : "yesterday" }
        return model.calendar.date(day)?.formatted(.dateTime.month(.abbreviated).day()) ?? day
    }
}

/// Which kinds of workout come in from Health.
struct HealthKindsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Bring in") {
                ForEach(HealthKinds.all, id: \.modality) { k in
                    Toggle(isOn: Binding(get: { model.health.settings.brings(k.modality) }, set: { model.setHealthKind(k.modality, on: $0) })) {
                        RowLabel(k.name, systemImage: k.symbol)
                    }
                }
            }
        }
        .toggleStyle(ChalkToggleStyle())
        .tint(Palette.accentText)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Workouts from Health")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// After the first read: what came in, and which kinds to bring in.
struct HealthFirstReadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let first: HealthUI.FirstRead
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 34

    var body: some View {
        NavigationStack {
            Form {
                if first.timed > 0 || first.saved > 0 {
                    Section {
                        if first.timed > 0 { stat(first.timed, first.timed == 1 ? "imported workout now has its length" : "imported workouts now have their length") }
                        if first.saved > 0 { stat(first.saved, first.saved == 1 ? "workout saved to Health" : "workouts saved to Health") }
                    }
                }
                let kinds = HealthKinds.all.filter { (first.available[$0.modality] ?? 0) > 0 }
                if !kinds.isEmpty {
                    Section("Bring in") {
                        ForEach(kinds, id: \.modality) { k in
                            Toggle(isOn: Binding(get: { model.health.settings.brings(k.modality) }, set: { model.setHealthKind(k.modality, on: $0) })) {
                                HStack {
                                    RowLabel(k.name, systemImage: k.symbol)
                                    Spacer()
                                    Text("\(first.available[k.modality] ?? 0)").foregroundStyle(Palette.secondary).monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
            .toggleStyle(ChalkToggleStyle())
            .tint(Palette.accentText)
            .scrollContentBackground(.hidden)
            .navigationTitle("Connected")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle()).padding(.horizontal, 20).padding(.bottom, 8)
            }
        }
        .presentationDetents([.large])
    }

    func stat(_ n: Int, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(.stamped(numberSize)).foregroundStyle(Palette.text).monospacedDigit()
                .frame(minWidth: numberSize * 2.4, alignment: .trailing)
            Text(label).font(.headline).foregroundStyle(Palette.text)
        }
        .accessibilityElement(children: .combine)
    }
}
