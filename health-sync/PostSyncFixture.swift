import Foundation

/// Synthetic figures change after a simulated sync or, for viewer tests,
/// with the clock. Both modes require `--ui-test-mode`.
@MainActor
enum PostSyncFixture {
    nonisolated static var enabled: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-test-mode") && arguments.contains("--post-sync-fixture")
    }
    nonisolated static var fastPolling: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--ui-test-mode") && arguments.contains("--fast-viewer-refresh")
    }

    static var tick: Int { Int(Date().timeIntervalSinceReferenceDate) % 100 }

    private static let notification = "com.dzarlax.health-sync.ui-test.sync"
    private static let calculation: TimeInterval = 5
    private static var syncs: [Date] = []

    static func start() {
        guard enabled else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in PostSyncFixture.accept() }
        }, notification as CFString, nil, .deliverImmediately)
    }

    private static func accept() {
        let date = Date()
        syncs.append(date)
        SyncEngine.shared.acceptFixtureSync(at: date)
    }

    private static var counted: Int { syncs.filter { Date().timeIntervalSince($0) >= calculation }.count }

    static var status: SyncCalculation { counted < syncs.count ? .running(retryAfter: 10) : .finished }

    static func screen(key: String, params: [String: String]) -> Data? {
        guard enabled, ["sleep", "energy", "section"].contains(key) else { return nil }
        var paragraphs = [fastPolling ? "Reading \(tick)" : "Counted syncs: \(counted)"]
        paragraphs += (1...30).map { "Synthetic line \($0)" }
        var body: [String: Any] = [
            "key": key, "enabled": true, "lang": "en", "title": "Synthetic", "date": "2026-01-15", "catalog": 9,
            "generated_at": "2026-01-15T08:00:00Z", "params": params,
            "blocks": [["id": "fixture.text", "type": "text", "text": ["title": "Figures", "paragraphs": paragraphs]]],
        ]
        if let days = params["days"].flatMap(Int.init) {
            body["range"] = ["param": "days", "options": key == "energy" ? [7, 14, 30] : [7, 30, 90], "selected": days]
        }
        return try? JSONSerialization.data(withJSONObject: body)
    }
}
