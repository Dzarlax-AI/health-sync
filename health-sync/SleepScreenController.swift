import Foundation
import Observation

/// Loads the server-driven Sleep screen (`/api/screens/sleep`) and keeps its
/// snapshot. Pure state lives in `ScreenLoadMachine`; this only wires it to
/// the network and the disk cache. Anything but a renderable screen means the
/// built-in Sleep content stays on screen.
@MainActor
@Observable
final class SleepScreenController {
    static let screenKey = "sleep"

    private(set) var machine: ScreenLoadMachine
    @ObservationIgnored private let cache: ScreenCache
    @ObservationIgnored private let fetch: @MainActor () async throws -> ScreenPayload
    @ObservationIgnored private let accountKey: @MainActor () -> String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    static let lastAccountDefaultsKey = "screens.lastAccountKey"

    init(cache: ScreenCache = .shared,
         fetch: @escaping @MainActor () async throws -> ScreenPayload = { try await ServerClient.shared.screenPayload(key: SleepScreenController.screenKey) },
         accountKey: @escaping @MainActor () -> String? = { ServerClient.shared.screenAccountKey() },
         now: @escaping @MainActor () -> Date = { Date() },
         defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.cache = cache
        self.fetch = fetch
        self.accountKey = accountKey
        self.now = now
        self.machine = ScreenLoadMachine(screen: Self.screenKey, account: accountKey())
    }

    var state: ScreenLoadState { machine.state }

    /// The response to render: fresh (savedAt nil) or last good snapshot.
    var renderable: (ScreenResponse, savedAt: Date?)? {
        switch machine.state {
        case .fresh(let response): return (response, nil)
        case .cached(let response, let savedAt): return (response, savedAt)
        case .loading, .error, .legacy, .accessDenied, .signedOut: return nil
        }
    }

    /// Reads the snapshot from disk; no network.
    func start() {
        let current = accountKey()
        // A recreated controller does not know the previous account: purge it from the persisted key.
        if let stored = defaults.string(forKey: Self.lastAccountDefaultsKey), stored != current {
            cache.removeAll(account: stored)
        }
        if let current {
            defaults.set(current, forKey: Self.lastAccountDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.lastAccountDefaultsKey)
        }
        if current != machine.account {
            cache.apply(.accountChanged(to: current), to: &machine)
        }
        guard let account = machine.account else { return }
        let token = machine.snapshotToken()
        guard let stored = cache.load(account: account, screen: Self.screenKey), let tokenAccount = token.account else { return }
        cache.apply(.snapshotLoaded(account: tokenAccount, generation: token.generation,
                                    response: stored.response, savedAt: stored.savedAt), to: &machine)
    }

    func refresh() async {
        let current = accountKey()
        if current != machine.account {
            cache.apply(.accountChanged(to: current), to: &machine)
        }
        guard machine.account != nil else { return }
        let generation = machine.beginRequest()
        let account: String
        let result: ScreenFetchResult
        do {
            let payload = try await fetch()
            account = payload.account
            result = .response(payload)
        } catch ServerError.configurationChanged {
            cache.apply(.accountChanged(to: accountKey()), to: &machine)
            return
        } catch ServerError.http(let code, _) {
            account = machine.account ?? ""
            result = .httpError(code)
        } catch {
            if Task.isCancelled { return }
            account = machine.account ?? ""
            result = .networkError
        }
        cache.apply(.finished(generation: generation, account: account, result: result, now: now()), to: &machine)
    }
}

/// An explanation sheet requested from a server-driven screen action.
struct ScreenExplanationTarget: Identifiable, Equatable {
    let key: String
    let date: String
    var id: String { key + "|" + date }

    init(_ action: ScreenAction) {
        key = action.key
        date = action.date
    }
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
