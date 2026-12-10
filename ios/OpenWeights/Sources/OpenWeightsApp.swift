import OpenWeightsKit
import SwiftUI

@main
struct OpenWeightsApp: App {
    @State private var model: AppModel? = try? AppModel.live()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView()
                    .environment(model)
                    .onOpenURL { model.handle(url: $0) }
                    #if DEBUG
                    .task {
                        model.applyDebugLaunchArguments()
                        guard model.onboarded else { return } // onboarding creates the account
                        _ = try? await model.sync.account(server: model.serverURL)
                        model.reload()
                        await model.syncNow()
                        model.applyDebugLaunchArguments()
                    }
                    #endif
                    .onChange(of: phase) { _, p in if p == .active { Task { await model.syncNow() } } }
            } else {
                ContentUnavailableView("OpenWeights couldn't open its database", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if !model.onboarded {
                OnboardingView()
            } else {
                TabView {
                    Tab("Today", systemImage: "figure.strengthtraining.traditional") { TodayView() }
                    Tab("History", systemImage: "calendar") { HistoryView() }
                    Tab("Gyms", systemImage: "dumbbell") { GymsView() }
                    Tab("Settings", systemImage: "gearshape") { SettingsView() }
                }
                .fullScreenCover(isPresented: .init(get: { model.activeWorkout != nil }, set: { if !$0 { model.discardWorkout() } })) {
                    WorkoutView()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let m = model.message {
                Text(m)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 60)
                    .onTapGesture { model.message = nil }
                    .task(id: m) { try? await Task.sleep(for: .seconds(4)); if model.message == m { model.message = nil } }
            }
        }
    }
}
