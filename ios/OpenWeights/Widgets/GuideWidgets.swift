import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct OpenWeightsWidgets: WidgetBundle {
    var body: some Widget {
        GuideLiveActivity()
        ProgramWidget()
        NextUpWidget()
        LockWeekWidget()
        LockNextWidget()
    }
}

/// The lock screen card is dark iron in every mode; the app color (You › App color; chalk by
/// default) is the main action and "now". Read fresh on each update, so a new color shows at the
/// next set.
private var volt: Color { AccentChoice.saved.darkColor(.fill) }
/// The app color as text or a ring on the dark card.
private var voltText: Color { AccentChoice.saved.darkColor(.text) }
private var ink: Color { AccentChoice.saved.darkColor(.onFill) }
private let card = Color(red: 0x2A / 255, green: 0x2D / 255, blue: 0x31 / 255)
private let grey = Color(red: 0xA3 / 255, green: 0xA9 / 255, blue: 0xB3 / 255)

typealias GuideState = GuideActivityAttributes.ContentState

struct GuideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GuideActivityAttributes.self) { ctx in
            LockScreenCard(state: ctx.state.showing(stale: ctx.isStale), startedAt: ctx.attributes.startedAt)
                .activityBackgroundTint(card)
                .activitySystemActionForegroundColor(voltText)
        } dynamicIsland: { ctx in
            let s = ctx.state.showing(stale: ctx.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(s.phase == .rest ? "Rest" : s.progress, systemImage: symbol(s.phase))
                        .font(.caption.weight(.bold)).foregroundStyle(phaseColor(s.phase))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ClockText(state: s).font(.title3.weight(.heavy)).foregroundStyle(phaseColor(s.phase))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(s.title).font(.headline).lineLimit(1)
                            Spacer()
                            if let hero = s.hero { Text(hero).font(.headline.weight(.heavy)).monospacedDigit() }
                        }
                        Text(s.detail).font(.footnote).foregroundStyle(grey).lineLimit(1)
                        ActionButtons(state: s)
                    }
                }
            } compactLeading: {
                Image(systemName: symbol(s.phase)).foregroundStyle(phaseColor(s.phase))
            } compactTrailing: {
                if s.clockEnd != nil || s.pausedLeft != nil || s.elapsedFrom != nil {
                    ClockText(state: s).font(.caption.weight(.bold)).foregroundStyle(phaseColor(s.phase)).frame(maxWidth: 52)
                } else {
                    Text(s.hero ?? (s.phase == .paused ? "Paused" : "Go")).font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(phaseColor(s.phase)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: 64)
                }
            } minimal: {
                Image(systemName: symbol(s.phase)).foregroundStyle(phaseColor(s.phase))
            }
        }
    }
}

func symbol(_ p: GuideState.Phase) -> String {
    switch p {
    case .set: "figure.strengthtraining.traditional"
    case .rest: "timer"
    case .ready: "hourglass"
    case .hold: "stopwatch"
    case .interval: "waveform.path.ecg"
    case .cardio: "figure.run"
    case .paused: "pause.fill"
    case .done: "checkmark"
    }
}

func phaseColor(_ p: GuideState.Phase) -> Color { p == .rest || p == .paused ? grey : voltText }

/// Counts down by itself: the system keeps it right with the app asleep.
struct ClockText: View {
    /// How far a count-up clock runs: up to 9:59:59, so it's laid out no wider than that.
    static let countUpLimit: TimeInterval = 10 * 3600 - 1
    let state: GuideState
    var body: some View {
        if let left = state.pausedLeft {
            Text(Duration.seconds(Int(left.rounded())).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
        } else if let start = state.clockStart, let end = state.clockEnd, end > start {
            Text(timerInterval: start...end, countsDown: true).monospacedDigit().multilineTextAlignment(.trailing)
        } else if let from = state.elapsedFrom {
            // A bounded range: the text is laid out as wide as the range's longest value, and to
            // the distant future that's far wider than the island's slot, so nothing showed.
            Text(timerInterval: from...from.addingTimeInterval(Self.countUpLimit), countsDown: false)
                .monospacedDigit().multilineTextAlignment(.trailing)
        } else {
            Text(" ")
        }
    }
}

struct LockScreenCard: View {
    let state: GuideState
    /// When the workout started: the card shows time elapsed, counting by itself.
    var startedAt: Date? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ring
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.phase == .rest ? "REST · \(state.progress.uppercased())" : state.progress.uppercased())
                        .font(.caption2.weight(.bold)).foregroundStyle(grey)
                    if let hero = state.hero, state.phase == .set {
                        Text(hero).font(.title.weight(.heavy)).monospacedDigit().foregroundStyle(.white)
                    } else {
                        ClockText(state: state).font(.title.weight(.heavy)).foregroundStyle(.white)
                    }
                }
                Spacer(minLength: 0)
                if let startedAt {
                    Text(timerInterval: startedAt...startedAt.addingTimeInterval(ClockText.countUpLimit), countsDown: false)
                        .font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(grey)
                        .multilineTextAlignment(.trailing).frame(maxWidth: 70, alignment: .trailing)
                        .accessibilityLabel("Workout time")
                }
            }
            Text(state.phase == .rest ? state.detail : "\(state.title) · \(state.detail)")
                .font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
            ActionButtons(state: state)
        }
        .padding(16)
    }

    @ViewBuilder var ring: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 5)
            if let start = state.clockStart, let end = state.clockEnd, end > start, state.pausedLeft == nil {
                ProgressView(timerInterval: start...end, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular).tint(phaseColor(state.phase))
            }
            Image(systemName: symbol(state.phase)).font(.callout.weight(.bold)).foregroundStyle(phaseColor(state.phase))
        }
        .frame(width: 50, height: 50)
    }
}

/// The buttons for each state. Starting early is never the highlighted one.
struct ActionButtons: View {
    let state: GuideState

    var body: some View {
        HStack(spacing: 8) {
            switch state.phase {
            case .set: button("Set done", .setDone, primary: true)
            case .rest:
                button("+15 s", .plus15)
                button("Pause", .pause)
                button("Start now", .skipRest)
            case .ready:
                button("Start now", .startNow, primary: true)
                button("Pause", .pause)
            // Ending a hold or an interval early is never one tap: only in the app.
            case .hold, .interval:
                button("Pause", .pause)
            case .paused: button("Resume", .resume, primary: true)
            case .cardio, .done: EmptyView()
            }
        }
    }

    func button(_ title: String, _ action: GuideAction, primary: Bool = false) -> some View {
        Button(intent: GuideActionIntent(action)) {
            Text(title).font(.subheadline.weight(.bold)).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.plain)
        .foregroundStyle(primary ? ink : .white)
        .background(primary ? volt : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
