import Foundation
import WidgetKit

/// Keeps the widget in step with the app: its copy of the connection, and a
/// request for new values after a sync. The watch reads the same copy.
@MainActor
enum WidgetRefresh {
    /// iOS gives a widget a few dozen refreshes a day; syncs are more frequent.
    static let afterSyncInterval: TimeInterval = 30 * 60
    private static let lastKey = "widget.lastRefreshRequest"

    /// Called with every read of the configuration; nil means signed out.
    static func setConnection(_ connection: WidgetConnection?) {
        guard !SyncRuntime.isTestMode else { return }
        let changed = WidgetStore.shared.setConnection(connection)
        WatchLink.shared.publish()
        if changed { reload() }
    }

    /// Before anything that may fail: view only must reach the widget in any case.
    static func setViewOnly(_ on: Bool) {
        guard !SyncRuntime.isTestMode else { return }
        if WidgetStore.shared.setViewOnly(on) { reload() }
    }

    /// What the widget may send by itself. Called with every read of the
    /// configuration and after every sync.
    static func setUpload(_ config: SyncConfiguration, appSentAt: Date?) {
        guard !SyncRuntime.isTestMode else { return }
        WidgetStore.shared.setUploadPlan(uploadPlan(config, appSentAt: appSentAt))
    }

    static func uploadPlan(_ config: SyncConfiguration, appSentAt: Date?) -> WidgetUploadPlan? {
        guard !config.viewerOnly, config.backgroundEnabled else { return nil }
        let groups = config.metricGroups.subtracting([.sleep]).map(\.rawValue).sorted()
        return groups.isEmpty ? nil : WidgetUploadPlan(groups: groups, appSentAt: appSentAt)
    }

    /// A question answered in the app or in a notification leaves the widget at once.
    /// `connection` is the one that answered: after a change of the account nothing is marked.
    static func afterAnswer(_ promptID: String, for connection: WidgetConnection? = WidgetStore.shared.connection().ready) {
        guard !SyncRuntime.isTestMode, let connection else { return }
        WidgetStore.shared.updateQuestions(for: connection) { $0.answeredElsewhere(promptID) }
        reload()
    }

    static func afterSync(_ outcome: SyncOutcome, now: Date = Date()) {
        guard !SyncRuntime.isTestMode, shouldReload(after: outcome, last: UserDefaults.standard.object(forKey: lastKey) as? Date, now: now) else { return }
        reload(now)
    }

    /// On leaving the app the widget shows what the app has just shown.
    static func afterLeavingApp() {
        guard !SyncRuntime.isTestMode else { return }
        reload()
    }

    static func shouldReload(after outcome: SyncOutcome, last: Date?, now: Date) -> Bool {
        switch outcome {
        case .accepted(let points, let workouts) where points + workouts > 0: break
        case .partial(let accepted, _) where accepted > 0: break
        default: return false
        }
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= afterSyncInterval
    }

    private static func reload(_ now: Date = Date()) {
        UserDefaults.standard.set(now, forKey: lastKey)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
    }
}
