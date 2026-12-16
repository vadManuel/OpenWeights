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
                    .task { SupportStore.shared.start() }
                    .task { AccentStore.shared.syncIcon() } // the icon is in the accent's color
                    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in model.dayChanged() }
                    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in model.dayChanged() }
                    #if DEBUG
                    .task {
                        model.applyDebugLaunchArguments()
                        guard model.onboarded else { return } // onboarding creates the account
                        _ = try? await model.sync.account(server: model.serverURL)
                        model.reload()
                        await model.syncNow()
                        model.applyDebugLaunchArguments()
                        await model.launch()
                    }
                    #else
                    .task { // a cold launch may not report a phase change
                        await model.launch()
                    }
                    #endif
                    .onChange(of: phase) { _, p in
                        model.sceneChanged(p)
                        if p == .active { model.startLive() }
                        if p == .active, !model.launching { Task { await model.syncNow(); await model.readHealth(); await model.celebrateHistory() } }
                        if p == .background { model.stopLive(); model.backupIfDue() }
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
    static let gallery = UserDefaults.standard.bool(forKey: "OpenWeightsWidgetGallery")
    #else
    static let gallery = false
    #endif

    var body: some View {
        @Bindable var model = model
        Group {
            if Self.gallery {
                #if DEBUG
                WidgetGallery()
                #endif
            } else if !model.onboarded {
                OnboardingView()
                    .tint(Palette.accentText)
            } else {
                TabView(selection: $model.tab) {
                    Tab("Today", systemImage: "dumbbell.fill", value: AppTab.today) { TodayView() }
                    Tab("Plan", systemImage: "list.bullet.clipboard", value: AppTab.plan) { PlanView() }
                        .badge(model.planBadge)
                    Tab("Progress", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.progress) { ProgressTab() }
                    Tab("You", systemImage: "person.crop.circle", value: AppTab.you) { YouView() }
                }
                #if DEBUG
                .onAppear { // simulator checks: -OpenWeightsTab today|plan|progress|history|you|gyms|settings
                    if let name = UserDefaults.standard.string(forKey: "OpenWeightsTab") { model.open(tabNamed: name) }
                    // -OpenWeightsAccent cyan|pink
                    if let a = UserDefaults.standard.string(forKey: "OpenWeightsAccent").flatMap(Accent.init(rawValue:)) {
                        AccentStore.shared.accent = a
                    }
                }
                #endif
                .tint(Palette.accentText)
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: model.activeWorkout != nil && !model.workoutOpen) { WorkoutAccessory() }
                .fullScreenCover(isPresented: .init(get: { model.activeWorkout != nil && model.workoutOpen && !model.launching },
                                                    set: { if !$0 { model.workoutOpen = false } })) {
                    WorkoutView()
                }
                .fullScreenCover(item: $model.celebration) { CelebrationView(c: $0) }
                .sheet(item: $model.health.firstRead, onDismiss: { model.closeFirstRead() }) { HealthFirstReadSheet(first: $0) }
            }
        }
        .toast()
        // Over everything, messages too, until the app has loaded.
        .overlay { if model.launching && model.onboarded { LaunchView().transition(.opacity) } }
    }
}

/// The message toast (glass: it floats on the control layer), with Undo when there is one.
/// On the root and on the full-screen workout, which covers the root.
struct ToastModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    var bottom: CGFloat = 64

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let m = model.message {
                HStack(spacing: 14) {
                    Text(m)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.text)
                    if let undo = model.undo {
                        Button("Undo") { undo() }.buttonStyle(TextActionStyle(font: .subheadline.weight(.bold)))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, model.undo == nil ? 12 : 2)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 20)
                .padding(.bottom, bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { model.message = nil }
                .task(id: m) { try? await Task.sleep(for: .seconds(model.undo == nil ? 4 : 8)); if model.message == m { model.message = nil } }
            }
        }
    }
}

extension View {
    func toast(bottom: CGFloat = 64) -> some View { modifier(ToastModifier(bottom: bottom)) }
}
