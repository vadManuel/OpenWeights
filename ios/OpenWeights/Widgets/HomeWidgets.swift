import SwiftUI
import WidgetKit

/// The program as a grid of days (#14): the block at a glance on the Home Screen.
struct ProgramWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsProgram", provider: HomeProvider()) { entry in
            ProgramWidgetView(summary: entry.summary, date: entry.date)
                .containerBackground(for: .widget) { WColor.ground }
                .widgetURL(URL(string: "openweights://plan"))
        }
        .configurationDisplayName("Program")
        .description("Your program as a grid of days: done, missed, today and what's left.")
        .supportedFamilies([.systemSmall, .systemMedium])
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

