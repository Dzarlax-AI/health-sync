import Foundation
import Observation

/// Loads one server-driven screen (`GET /api/screens/{key}?catalog=2&…`) for a
/// `(key, params)` identity and keeps its snapshot. Pure state lives in
/// `ScreenLoadMachine`; the host wires it to the network and `ScreenCache`.
/// Anything but a renderable screen means the built-in screen stays on screen.
///
/// Several hosts may be alive at once (same key, different params). They share
/// the cache's account and screen generations: a purge made by one host makes
/// the in-flight results of the others stale, and a stale result is discarded.
@MainActor
@Observable
final class ServerScreenHost {
    static let lastAccountDefaultsKey = "screens.lastAccountKey"

    let key: String
    /// Normalized request parameters (no empty names or values).
    let params: [String: String]

    private(set) var machine: ScreenLoadMachine
    @ObservationIgnored private let cache: ScreenCache
    @ObservationIgnored private let fetch: @MainActor ([String: String]) async throws -> ScreenPayload
    @ObservationIgnored private let accountKey: @MainActor () -> String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleeper: @MainActor (TimeInterval) async throws -> Void
    /// Generations this host last agreed with the cache on.
    @ObservationIgnored private var seen: ScreenGenerationToken?

    init(key: String,
         params: [String: String] = [:],
         cache: ScreenCache = .shared,
         fetch: (@MainActor ([String: String]) async throws -> ScreenPayload)? = nil,
         accountKey: @escaping @MainActor () -> String? = { ServerClient.shared.screenAccountKey() },
         now: @escaping @MainActor () -> Date = { Date() },
         defaults: UserDefaults = .standard,
         sleeper: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.key = key
        self.params = params.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        self.cache = cache
        self.fetch = fetch ?? { params in try await ServerClient.shared.screenPayload(key: key, params: params) }
        self.accountKey = accountKey
        self.now = now
        self.defaults = defaults
        self.sleeper = sleeper
        self.machine = ScreenLoadMachine(screen: key, account: accountKey())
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

    var content: ScreenResponse? { renderable?.0 }

    /// Set while the screen shows a stored copy because the latest request failed (the banner state).
    var cachedSavedAt: Date? { renderable?.savedAt }

    /// True while the server screen is what the user sees. The legacy screen
    /// skips its own loaders then (plan P6) and runs them otherwise.
    var isShowingServerScreen: Bool { renderable != nil }

    /// Reads the snapshot of this identity from disk; no network.
    func start() {
        let current = accountKey()
        // A recreated host does not know the previous account: purge it from the persisted key.
        if let stored = defaults.string(forKey: Self.lastAccountDefaultsKey), stored != current {
            cache.removeAll(account: stored)
        }
        if let current {
            defaults.set(current, forKey: Self.lastAccountDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.lastAccountDefaultsKey)
        }
        if current != machine.account {
            apply(.accountChanged(to: current))
        }
        guard let account = machine.account else { return }
        syncGenerations()
        let token = machine.snapshotToken()
        guard let stored = cache.load(account: account, screen: key, params: params), let tokenAccount = token.account else { return }
        apply(.snapshotLoaded(account: tokenAccount, generation: token.generation,
                              response: stored.response, savedAt: stored.savedAt))
    }

    func refresh() async {
        await refresh(retryIfStale: true)
    }

    /// Start, refresh, then honour `refresh_after_seconds` of a fresh response
    /// (clamped to 30...900 s) until the task is cancelled. Run it from a
    /// view's `.task`, so the loop ends with the view.
    func run() async {
        start()
        await refresh()
        while !Task.isCancelled, case .fresh(let response) = machine.state, let interval = response.refreshInterval {
            do { try await sleeper(interval) } catch { return }
            await refresh()
        }
    }

    private func refresh(retryIfStale: Bool) async {
        let current = accountKey()
        if current != machine.account {
            apply(.accountChanged(to: current))
        }
        guard let account = machine.account else { return }
        syncGenerations()
        let token = cache.generationToken(account: account, screen: key)
        let generation = machine.beginRequest()
        let resultAccount: String
        let result: ScreenFetchResult
        do {
            let payload = try await fetch(params)
            resultAccount = payload.account
            result = .response(payload)
        } catch ServerError.configurationChanged {
            apply(.accountChanged(to: accountKey()))
            return
        } catch ServerError.http(let code, _) {
            resultAccount = machine.account ?? ""
            result = .httpError(code)
        } catch {
            if Task.isCancelled { return }
            resultAccount = machine.account ?? ""
            result = .networkError
        }
        // A purge by any host (this account lost access, this screen disabled)
        // while the request was out makes its answer older than the cache: discard it.
        guard cache.isCurrent(token) else {
            if retryIfStale, !Task.isCancelled { await refresh(retryIfStale: false) }
            return
        }
        apply(.finished(generation: generation, account: resultAccount, result: result, now: now()))
    }

    /// Reduce, perform the effects, and record the generations they produced as seen.
    private func apply(_ event: ScreenLoadEvent) {
        cache.apply(event, to: &machine)
        if let account = machine.account { seen = cache.generationToken(account: account, screen: key) } else { seen = nil }
    }

    /// Another host purged since this one last looked: drop the in-memory content too.
    private func syncGenerations() {
        guard let account = machine.account else { seen = nil; return }
        let token = cache.generationToken(account: account, screen: key)
        if let seen, seen.account == account, seen != token {
            machine.reduce(.invalidated)
        }
        seen = token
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
