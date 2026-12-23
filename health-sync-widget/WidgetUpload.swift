import Foundation
import HealthKit

/// Sends fresh readings from the widget itself, because a widget cannot open or
/// wake the app. It uses the app's own reader and uploader, so the server gets
/// the same records and drops what it already has. It never moves the app's
/// cursor: the app still sends everything, sleep and workouts included.
enum WidgetUpload {
    /// WidgetKit gives a run about 30 seconds, and the values are still to be asked for.
    static let limit: Duration = .seconds(12)
    /// Keep in step with `storage.WidgetAutomationName` on the server: these
    /// uploads must not look like a sync of the app.
    static let name = "widget"

    /// Returns the number of readings the server accepted, nil when nothing was sent.
    static func run(store: WidgetStore = .shared, now: Date = Date()) async -> Int? {
        guard case .ready(let connection) = store.connection(), let plan = store.uploadPlan,
              let since = plan.start(now: now, sentAt: store.uploadSentAt, triedAt: store.uploadTriedAt) else { return nil }
        store.uploadTriedAt = now
        let work = Task { try await send(connection, groups: Set(plan.groups.compactMap(MetricGroup.init(rawValue:))), since: since, until: now) }
        let timer = Task { try? await Task.sleep(for: limit); work.cancel() }
        defer { timer.cancel() }
        guard let sent = try? await work.value else { return nil }
        if sent > 0 { store.uploadSentAt = now }
        return sent
    }

    private static func send(_ connection: WidgetConnection, groups: Set<MetricGroup>, since: Date, until: Date) async throws -> Int {
        // The account or the permission may change while Apple Health is read or
        // the server is asked for its contract, so both steps check again.
        let allowed: @Sendable () -> Bool = {
            WidgetStore.shared.connection() == .ready(connection)
                && WidgetStore.shared.uploadPlan?.allows(groups) == true
        }
        let payload = try await HealthKitManager.shared.fetchMetrics(groups: groups.subtracting([.sleep]), since: since, until: until)
        guard payload.pointCount > 0, allowed() else { return 0 }
        try Task.checkCancellation()
        let configuration = SyncConfiguration(
            endpoint: connection.endpoint, apiKey: connection.key, fingerprint: "", metricGroups: groups,
            workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false, interval: 0,
            workoutHRTimeline: false, viewerOnly: false)
        let transport = URLSessionSyncTransport(automationName: name, mayUpload: allowed)
        _ = try await transport.uploadMetrics(payload, configuration: configuration, session: nil)
        return payload.pointCount
    }
}
