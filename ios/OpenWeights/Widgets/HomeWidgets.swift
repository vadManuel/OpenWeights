import SwiftUI
import WidgetKit

/// The program as a grid of days (#14): the block at a glance on the Home Screen.
struct ProgramWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsProgram", provider: HomeProvider()) { entry in
            ProgramWidgetView(summary: entry.summary, date: entry.date)
                .containerBackground(for: .widget) { WColor.ground }
                .widgetURL(URL(string: "openweights://today"))
        }
        .configurationDisplayName("Training")
        .description("Your program as a grid of days, or without one, this week and your next workout.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Next up (#14): today's session and what you'll load first.
struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsNextUp", provider: HomeProvider()) { entry in
            NextUpWidgetView(summary: entry.summary, date: entry.date)
                .containerBackground(for: .widget) { WColor.ground }
                .widgetURL(URL(string: "openweights://today"))
        }
        .configurationDisplayName("Next up")
        .description("Your next workout and what you'll load first.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The Lock Screen pair: the week as a ring, and the next lift.
struct LockWeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsLockWeek", provider: HomeProvider()) { entry in
            LockWeekView(summary: entry.summary)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(URL(string: "openweights://today"))
        }
        .configurationDisplayName("This week")
        .description("Workouts done of this week's plan.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct LockNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsLockNext", provider: HomeProvider()) { entry in
            LockNextView(summary: entry.summary, date: entry.date)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(URL(string: "openweights://today"))
        }
        .configurationDisplayName("Next lift")
        .description("What to load for your next workout's first lift.")
        .supportedFamilies([.accessoryRectangular])
    }
}

struct HomeEntry: TimelineEntry {
    var date: Date
    var summary: WidgetSummary?
}

struct HomeProvider: TimelineProvider {
    func placeholder(in context: Context) -> HomeEntry { HomeEntry(date: .now, summary: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (HomeEntry) -> Void) {
        completion(HomeEntry(date: .now, summary: context.isPreview ? (WidgetSummary.load() ?? .sample) : WidgetSummary.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeEntry>) -> Void) {
        // Redrawn when the app changes something, and at midnight for "Today" and the week.
        let now = Date.now
        completion(Timeline(entries: [HomeEntry(date: now, summary: WidgetSummary.load())],
                            policy: .after(WidgetDays().nextMidnight(after: now))))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

