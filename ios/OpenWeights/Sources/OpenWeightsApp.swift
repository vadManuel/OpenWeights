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
                    #else
                    .task { await model.syncNow() } // a cold launch may not report a phase change
                    #endif
                    .onChange(of: phase) { _, p in
                        model.sceneChanged(p)
                        if p == .active { Task { await model.syncNow() } }
                    }
            } else {
                ContentUnavailableView("OpenWeights couldn't open its database", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    #if DEBUG
    @State private var tab = UserDefaults.standard.string(forKey: "OpenWeightsTab") ?? "today" // simulator checks
    #else
    @State private var tab = "today"
    #endif

    var body: some View {
        @Bindable var model = model
        Group {
            if !model.onboarded {
                OnboardingView()
            } else {
                TabView(selection: $tab) {
                    Tab("Today", systemImage: "dumbbell.fill", value: "today") { TodayView() }
                    Tab("History", systemImage: "calendar", value: "history") { HistoryView() }
                    Tab("Gyms", systemImage: "mappin.and.ellipse", value: "gyms") { GymsView() }
                    Tab("Settings", systemImage: "gearshape", value: "settings") { SettingsView() }
                }
                .tint(Palette.voltText)
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.activeWorkout != nil && !model.workoutOpen) { WorkoutAccessory() }
                .fullScreenCover(isPresented: .init(get: { model.activeWorkout != nil && model.workoutOpen },
                                                    set: { if !$0 { model.workoutOpen = false } })) {
                    WorkoutView()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let m = model.message {
                Text(m)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { model.message = nil }
                    .task(id: m) { try? await Task.sleep(for: .seconds(4)); if model.message == m { model.message = nil } }
            }
        }
    }
}
