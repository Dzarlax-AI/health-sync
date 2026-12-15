import Foundation
import Observation

/// The Sleep tab's view of its server-driven screen (`/api/screens/sleep`): a
/// thin wrapper over `ServerScreenHost` for the key `sleep` without
/// parameters. It keeps asking for catalog v1, so the response stays what
/// released servers send; the host does the loading, caching and purging.
@MainActor
@Observable
final class SleepScreenController {
    static let screenKey = "sleep"
    static let lastAccountDefaultsKey = ServerScreenHost.lastAccountDefaultsKey

    let host: ServerScreenHost

    init(cache: ScreenCache = .shared,
         fetch: @escaping @MainActor () async throws -> ScreenPayload = { try await ServerClient.shared.screenPayload(key: SleepScreenController.screenKey) },
         accountKey: @escaping @MainActor () -> String? = { ServerClient.shared.screenAccountKey() },
         now: @escaping @MainActor () -> Date = { Date() },
         defaults: UserDefaults = .standard) {
        host = ServerScreenHost(key: Self.screenKey, cache: cache, fetch: { _ in try await fetch() },
                                accountKey: accountKey, now: now, defaults: defaults)
    }

    var machine: ScreenLoadMachine { host.machine }
    var state: ScreenLoadState { host.state }
    var renderable: (ScreenResponse, savedAt: Date?)? { host.renderable }
    var isShowingServerScreen: Bool { host.isShowingServerScreen }

    func start() { host.start() }
    func refresh() async { await host.refresh() }
}

extension SleepScreenController {
    /// The date shown beside the title: nothing for today's device-local date
    /// on a fresh screen; a snapshot always shows its date.
    static func headerDate(_ response: ScreenResponse, savedAt: Date?, today: Date = Date()) -> String? {
        guard let date = response.date else { return nil }
        if savedAt != nil { return date }
        let local = MetricDateWindow.iso(today, timeZone: .current)
        return LatestDating.isToday(date, today: local) ? nil : date
    }
}
