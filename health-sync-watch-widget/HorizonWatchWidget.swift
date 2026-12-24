import SwiftUI
import WidgetKit

@main
struct HorizonWatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "horizon-watch", provider: HorizonWatchProvider()) { _ in
            Text(verbatim: "—").containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName(Text(verbatim: "Health sync"))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct HorizonWatchEntry: TimelineEntry { let date: Date }

struct HorizonWatchProvider: TimelineProvider {
    func placeholder(in context: Context) -> HorizonWatchEntry { HorizonWatchEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (HorizonWatchEntry) -> Void) { completion(HorizonWatchEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<HorizonWatchEntry>) -> Void) {
        completion(Timeline(entries: [HorizonWatchEntry(date: Date())], policy: .never))
    }
}
