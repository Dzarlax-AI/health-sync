import Foundation
import WidgetKit

/// Keeps the widget in step with the app: its copy of the connection, and a
/// request for new values after a sync.
@MainActor
enum WidgetRefresh {
    /// iOS gives a widget a few dozen refreshes a day; syncs are more frequent.
    static let afterSyncInterval: TimeInterval = 30 * 60
    private static let lastKey = "widget.lastRefreshRequest"

    /// Called with every read of the configuration; nil means signed out.
    static func setConnection(_ connection: WidgetConnection?) {
        guard !SyncRuntime.isTestMode, WidgetStore.shared.setConnection(connection) else { return }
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
        guard case .accepted(let points, let workouts) = outcome, points + workouts > 0 else { return false }
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= afterSyncInterval
    }

    private static func reload(_ now: Date = Date()) {
        UserDefaults.standard.set(now, forKey: lastKey)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.kind)
    }
}
