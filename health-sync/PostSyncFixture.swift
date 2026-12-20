import Foundation
import SwiftUI
import UIKit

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

    @Observable fileprivate final class Reads {
        var counts = ["sleep": 0, "trends": 0, "energy": 0, "section": 0, "metrics": 0, "metric": 0,
                      "background": 0, "early": 0]
        var last: [String: ContinuousClock.Instant] = [:]
    }
    private static let reads = Reads()

    // Record request starts after the busy/cancellation checks, including failed reads.
    static func automaticRead(_ key: String) {
        guard fastPolling else { return }
        reads.counts[key, default: 0] += 1
        if UIApplication.shared.applicationState == .background { reads.counts["background", default: 0] += 1 }
        // During the split-view check each column has its own uninterrupted timer.
        if key == "metrics" || key == "metric" {
            let now = ContinuousClock.now
            if let previous = reads.last.updateValue(now, forKey: key), now - previous < ViewerRefresh().interval {
                reads.counts["early", default: 0] += 1
            }
        }
    }

    struct ReadProbe: View {
        @Environment(\.scenePhase) private var phase

        var body: some View {
            let data = (try? JSONEncoder().encode(reads.counts)) ?? Data()
            Text(verbatim: String(decoding: data, as: UTF8.self))
                .font(.system(size: 1))
                .accessibilityIdentifier("viewer-reads")
                .allowsHitTesting(false)
                .task(id: phase) {
                    guard phase == .background else { return }
                    // Keep the process runnable. An independent timer proves the screen
                    // tasks had a chance to poll, even though XCUI cannot read the UI.
                    let id = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
                    defer { UIApplication.shared.endBackgroundTask(id) }
                    await ViewerRefresh(account: { "fixture" }).run(lastRead: nil) {
                        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                            CFNotificationName("com.dzarlax.health-sync.ui-test.background-tick" as CFString), nil, nil, true)
                    }
                }
        }
    }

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
