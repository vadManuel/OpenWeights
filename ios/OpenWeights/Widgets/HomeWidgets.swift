import SwiftUI
import WidgetKit

/// Home and lock screen widgets (#14): the next workout, this week and the streak, from the
/// summary the app keeps in the App Group. Tapping opens the app at Today.
struct HomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenWeightsHome", provider: HomeProvider()) { entry in
            HomeWidgetView(entry: entry)
                .containerBackground(for: .widget) { homeCard }
                .widgetURL(URL(string: "openweights://today"))
        }
        .configurationDisplayName("Next workout")
        .description("Your next workout, this week, and your streak.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}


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

struct HomeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HomeEntry

    var body: some View {
        let s = HomeState(entry.summary, now: entry.date)
        switch family {
        case .systemMedium: MediumHome(s: s)
        case .accessoryRectangular: RectangularHome(s: s)
        case .accessoryCircular: CircularHome(s: s)
        case .accessoryInline:
            Label(s.inline, systemImage: s.kind == .doneToday ? "checkmark" : "dumbbell.fill")
        default: SmallHome(s: s)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

