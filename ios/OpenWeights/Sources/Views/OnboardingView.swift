import OpenWeightsKit
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var metric = Locale.current.measurementSystem == .metric
    @State private var experience = "beginner"
    @State private var goal = "general_fitness"
    @State private var sessions = 3
    @State private var minutes = 60
    @State private var presetId = "commercial_gym"
    @State private var server = ""

    private var serverURL: URL? {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(url.scheme ?? ""), url.host() != nil else { return nil }
        return url
    }

    private let goals = [("strength", "Get stronger"), ("hypertrophy", "Build muscle"), ("general_fitness", "General fitness"),
                         ("endurance", "Endurance"), ("fat_loss", "Lose fat")]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your training data stays on this phone. Your AI assistant plans workouts from a summary you control.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Units") {
                    Picker("Units", selection: $metric) {
                        Text("kg / km").tag(true)
                        Text("lb / mi").tag(false)
                    }.pickerStyle(.segmented)
                }
                Section("You") {
                    Picker("Experience", selection: $experience) {
                        Text("Beginner").tag("beginner")
                        Text("Intermediate").tag("intermediate")
                        Text("Advanced").tag("advanced")
                    }
                    Picker("Main goal", selection: $goal) {
                        ForEach(goals, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Stepper("\(sessions) workouts a week", value: $sessions, in: 1...7)
                    Stepper("\(minutes) minutes each", value: $minutes, in: 15...150, step: 15)
                }
                Section {
                    Picker("Where you train", selection: $presetId) {
                        ForEach(Catalog.shared.presets) { Text($0.name).tag($0.id) }
                    }
                } header: { Text("Gym") } footer: {
                    Text("You can edit equipment and add more gyms later, or ask your assistant to.")
                }
                Section {
                    TextField("Server", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Server") } footer: {
                    Text("Where your encrypted summary syncs. Change this only if you run your own server.")
                }
                Button("Get started") {
                    let preset = Catalog.shared.presets.first { $0.id == presetId }!
                    model.completeOnboarding(units: metric ? .metric : .imperial, experience: experience, goal: goal,
                                             sessionsPerWeek: sessions, minutes: minutes, preset: preset,
                                             server: serverURL ?? model.serverURL)
                }
                .frame(maxWidth: .infinity)
                .disabled(serverURL == nil)
            }
            .onAppear { if server.isEmpty { server = model.serverURL.absoluteString } }
            .navigationTitle("OpenWeights")
        }
    }
}
