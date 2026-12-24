import AppIntents
import SwiftUI
import WidgetKit

@main
struct HorizonWatchWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "horizon-watch", intent: HorizonWatchOptions.self, provider: HorizonWatchProvider()) { entry in
            HorizonWatchEntryView(entry: entry)
        }
        .configurationDisplayName(Text(verbatim: "Health sync"))
        .description(Text("The number you choose and the conclusion of the day.", tableName: "Widget"))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct HorizonWatchOptions: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("Today", table: "Widget")

    @Parameter(title: LocalizedStringResource("Main number", table: "Widget"), default: .energy)
    var metric: WidgetMetric
}

struct HorizonWatchEntry: TimelineEntry {
    let date: Date
    let state: WidgetState
    let metric: WidgetMetric
}

private struct HorizonWatchEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HorizonWatchEntry

    var body: some View {
        WidgetHorizonView(state: entry.state, family: family)
            // The arc and the bar; tinted faces use their own colour.
            .tint(Gradient(colors: WatchPalette.colors(entry.metric.onWatch)))
            .widgetURL(WatchPage.link(to: entry.metric.onWatch))
            // Only the Smart Stack shows it.
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular { WidgetColor.background }
            }
    }
}

private extension WidgetMetric {
    var onWatch: WatchMetric { WatchMetric(rawValue: rawValue) ?? .energy }
}

struct HorizonWatchProvider: AppIntentTimelineProvider {
    /// On the watch people pick a ready variant, one for each number.
    func recommendations() -> [AppIntentRecommendation<HorizonWatchOptions>] {
        WidgetMetric.allCases.map { metric in
            let options = HorizonWatchOptions()
            options.metric = metric
            let name = (WidgetContent.sample.values + WidgetContent.sample.tiles).first { $0.id == metric.rawValue }?.title ?? metric.rawValue
            return AppIntentRecommendation(intent: options, description: name)
        }
    }

    func placeholder(in context: Context) -> HorizonWatchEntry { example(.energy) }

    func snapshot(for options: HorizonWatchOptions, in context: Context) async -> HorizonWatchEntry {
        // The gallery shows an example, never the person's own values.
        if context.isPreview { return example(options.metric) }
        let now = Date()
        let content = WidgetStore.shared.content()?.shown(on: now)
        return HorizonWatchEntry(date: now, state: content.map { .content(fitted($0, options.metric)) } ?? .empty,
                                 metric: options.metric)
    }

    func timeline(for options: HorizonWatchOptions, in context: Context) async -> Timeline<HorizonWatchEntry> {
        let result = await WidgetLoader().load()
        let now = Date()
        var entries = [entry(result, on: now, options.metric)]
        // Without a new answer the values of today turn into dated ones at midnight.
        if let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
            entries.append(entry(result, on: midnight, options.metric))
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(result.refreshAfter)))
    }

    private func fitted(_ content: WidgetContent, _ metric: WidgetMetric) -> WidgetContent {
        content.watchLeading(with: metric.onWatch).fittedToWatch()
    }

    private func example(_ metric: WidgetMetric) -> HorizonWatchEntry {
        HorizonWatchEntry(date: Date(), state: .content(fitted(.sample, metric)), metric: metric)
    }

    private func entry(_ result: WidgetLoader.Result, on date: Date, _ metric: WidgetMetric) -> HorizonWatchEntry {
        let state: WidgetState = switch result.source {
        case .content(let content): .content(fitted(content.shown(on: date), metric))
        case .signedOut: .signedOut
        case .empty: .empty
        }
        return HorizonWatchEntry(date: date, state: state, metric: metric)
    }
}
