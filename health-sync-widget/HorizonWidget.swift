import AppIntents
import HealthKit
import SwiftUI
import WidgetKit

@main
struct HorizonWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetStore.kind, intent: HorizonOptions.self, provider: HorizonProvider()) { entry in
            HorizonEntryView(entry: entry)
        }
        .configurationDisplayName(Text("Today", tableName: "Widget"))
        .description(Text("The number you choose and the conclusion of the day.", tableName: "Widget"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

/// "Edit Widget": every widget has its own main number.
struct HorizonOptions: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("Today", table: "Widget")

    @Parameter(title: LocalizedStringResource("Main number", table: "Widget"), default: .energy)
    var metric: WidgetMetric
}

struct HorizonEntry: TimelineEntry {
    let date: Date
    let state: WidgetState
    var question: WidgetQuestions.Shown? = nil
}

private struct HorizonEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HorizonEntry

    var body: some View {
        WidgetHorizonView(state: entry.state, family: family, question: entry.question)
            .containerBackground(for: .widget) {
                switch family {
                case .accessoryInline, .accessoryCircular, .accessoryRectangular: Color.clear
                default: WidgetHorizonBackground(family: family)
                }
            }
    }
}

struct HorizonProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> HorizonEntry { HorizonEntry(date: Date(), state: .content(.sample)) }

    func snapshot(for options: HorizonOptions, in context: Context) async -> HorizonEntry {
        let now = Date()
        // The gallery shows an example, never the person's own values.
        let content = context.isPreview ? .sample : WidgetStore.shared.content()?.shown(on: now)
        return HorizonEntry(date: now, state: content.map { .content($0.leading(with: options.metric)) } ?? .empty)
    }

    func timeline(for options: HorizonOptions, in context: Context) async -> Timeline<HorizonEntry> {
        // Right after a button the result is drawn from what is stored: the upload
        // and the server would hold it back for many seconds.
        let owner = WidgetStore.shared.connection()
        let answered = WidgetStore.shared.questions()
        if answered.justAnswered(Date()) {
            let result = WidgetLoader.Result(source: WidgetStore.shared.content().map { .content($0) } ?? .empty, refreshAfter: WidgetLoader.retry)
            // The question and the numbers are two reads: both of one account.
            if WidgetStore.shared.connection() == owner { return timeline(result, answered, options) }
        }
        // Readings go out first, so that the answer below is as fresh as it can be.
        let health = await OxygenProbe.read()
        let sent = health == .readable || health == .failed ? await WidgetUpload.run() : nil
        let account = WidgetStore.shared.connection()
        async let questions: Void = WidgetStore.shared.loadQuestions()
        let result = await WidgetLoader().load()
        await questions
        // The numbers belong to the account that was there before the wait.
        guard WidgetStore.shared.connection() == account else {
            return timeline(WidgetLoader.Result(source: .empty, refreshAfter: WidgetLoader.retry), WidgetQuestions(), options)
        }
        WidgetStore.shared.record(.init(at: Date(), health: health, sent: sent))
        return timeline(result, WidgetStore.shared.questions(), options)
    }

    private func timeline(_ result: WidgetLoader.Result, _ questions: WidgetQuestions, _ options: HorizonOptions) -> Timeline<HorizonEntry> {
        let now = Date()
        // Without a new answer the values of today turn into dated ones at midnight.
        let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        let entries = ([now, midnight].compactMap(\.self) + questions.changes(after: now)).sorted().map {
            HorizonEntry(date: $0, state: result.state(on: $0, leading: options.metric), question: questions.shown(at: $0))
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(result.refreshAfter)))
    }
}

/// Asks whether this run can read Apple Health at all: a locked phone cannot, and
/// Apple does not say how widgets are treated. A locked phone or a missing permission
/// stops the upload; no oxygen readings does not. Counted for the hidden diagnostics.
private enum OxygenProbe {
    /// A slow answer of HealthKit must not hold the values back.
    static func read() async -> WidgetStore.HealthRead {
        let (answers, continuation) = AsyncStream.makeStream(of: WidgetStore.HealthRead.self)
        let query = Task { continuation.yield(await ask()) }
        let limit = Task { try? await Task.sleep(for: .seconds(5)); continuation.yield(.failed) }
        defer { query.cancel(); limit.cancel() }
        for await answer in answers { return answer }
        return .failed
    }

    private static func ask() async -> WidgetStore.HealthRead {
        guard HKHealthStore.isHealthDataAvailable() else { return .failed }
        let store = HKHealthStore(), type = HKQuantityType(.oxygenSaturation)
        if let status = try? await store.statusForAuthorizationRequest(toShare: [], read: [type]), status == .shouldRequest { return .notAsked }
        let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type)],
                                            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        do { return try await query.result(for: store).isEmpty ? .failed : .readable }
        catch let error as HKError where error.code == .errorDatabaseInaccessible { return .locked }
        catch { return .failed }
    }
}
