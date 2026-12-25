import Foundation
import Observation

/// Loads one server-driven screen (`GET /api/screens/{key}?catalog=5&…`) for a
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
    @ObservationIgnored private let reads = RefreshGate()
    @ObservationIgnored private let cache: ScreenCache
    @ObservationIgnored private let fetch: @MainActor ([String: String]) async throws -> ScreenPayload
    @ObservationIgnored private let accountKey: @MainActor () -> String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleeper: @MainActor (TimeInterval) async throws -> Void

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
        // A purge by any host clears this host's in-memory copy at once.
        cache.observePurges(owner: self) { [weak self] account, screen in
            self?.purged(account: account, screen: screen)
        }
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

    private var hasData: Bool {
        guard let content, case .success = ScreenOutcome.classify(content, expectedKey: key) else { return false }
        return true
    }

    /// Set while the screen shows a stored copy because the latest request failed (the banner state).
    var refreshFailed: Bool { machine.refreshFailed }
    var snapshotDate: Date? { machine.snapshot?.savedAt }
    var cachedSavedAt: Date? { machine.refreshFailed ? renderable?.savedAt : nil }

    /// True while the server screen is what the user sees. The legacy screen
    /// skips its own loaders then (plan P6) and runs them otherwise.
    var isShowingServerScreen: Bool { renderable != nil }

    /// Reads the snapshot of this identity from disk; no network.
    func start() {
        let current = accountKey()
        // A recreated host does not know the previous account: purge it from the persisted key.
        let stored = defaults.string(forKey: Self.lastAccountDefaultsKey)
        if let stored, stored != current {
            cache.removeAll(account: stored)
        }
        // Write only on a change: every appearance of a screen calls start().
        if stored != current {
            if let current {
                defaults.set(current, forKey: Self.lastAccountDefaultsKey)
            } else {
                defaults.removeObject(forKey: Self.lastAccountDefaultsKey)
            }
        }
        if current != machine.account {
            apply(.accountChanged(to: current))
        }
        guard let account = machine.account else { return }
        let token = machine.snapshotToken()
        guard let stored = cache.load(account: account, screen: key, params: params), let tokenAccount = token.account else { return }
        apply(.snapshotLoaded(account: tokenAccount, generation: token.generation,
                              response: stored.response, savedAt: stored.savedAt))
    }

    func refresh(quiet: Bool = false) async {
        guard let id = await reads.begin(automatic: quiet) else { return }
        defer { reads.finish(id) }
        await refresh(id: id, retryIfStale: true, quiet: quiet)
    }

    /// Start, refresh, then honour `refresh_after_seconds` of a fresh response
    /// (clamped to 30...900 s) until the task is cancelled. Run it from a
    /// view's `.task`, so the loop ends with the view.
    func run(poll: Bool = true) async {
        start()
        await refresh()
        while poll, !Task.isCancelled, case .fresh(let response) = machine.state, let interval = response.refreshInterval {
            do { try await sleeper(interval) } catch { return }
            await refresh()
        }
    }

    private func refresh(id: UUID, retryIfStale: Bool, quiet: Bool) async {
        let current = accountKey()
        if current != machine.account {
            apply(.accountChanged(to: current))
        }
        guard let account = machine.account else { return }
        let token = cache.generationToken(account: account, screen: key)
        let sequence = cache.beginRequest(account: account, screen: key)
        let generation = machine.beginRequest(quiet: quiet)
        let result: ScreenFetchResult
        var failure: Error?
        do {
            if quiet { PostSyncFixture.automaticRead(key) }
            result = .response(try await fetch(params))
        } catch {
            failure = error
            if case ServerError.http(let code, _) = error, code != 404 || ServerError.isMissingScreen(error) {
                result = .httpError(code)
            } else {
                result = .networkError
            }
        }
        // Whatever the outcome (cancellation included), it belongs to the account the request
        // was sent for. If the live account moved on meanwhile, purge the old account and show nothing of it.
        let live = accountKey()
        if live != account {
            apply(.accountChanged(to: live))
            return
        }
        guard id == reads.current, !quiet || !Task.isCancelled else { return }
        if let failure {
            guard !Task.isCancelled, !DashboardError.isCancellation(failure) else { return }
            if case ServerError.configurationChanged = failure { return }
            if case ServerError.missingConfig = failure {
                apply(.accountChanged(to: nil))
                return
            }
        }
        // A purge by any host (this account lost access, this screen disabled)
        // while the request was out makes its answer older than the cache: discard it.
        guard cache.isCurrent(token) else {
            if retryIfStale, !Task.isCancelled { await refresh(id: id, retryIfStale: false, quiet: quiet) }
            return
        }
        if let failure, !DashboardError.shouldPublish(failure, quiet: quiet, hasData: hasData) { return }
        // Only a validated success (renderable or empty, of this screen and account) takes part in the ordering:
        // an older answer must not replace what a newer one already delivered for the same stored identity.
        // Failed or unrenderable outcomes never touch the sequence.
        if case .response(let payload) = result, payload.account == account, payload.response.enabled {
            switch ScreenOutcome.classify(payload.response, expectedKey: key) {
            case .failed: break
            case .success, .empty:
                let effective = ScreenIdentity.effectiveParams(echoed: payload.response.params, requested: params)
                if !cache.acceptSuccess(sequence: sequence, account: account, screen: key, effectiveParams: effective) {
                    adoptStoredSnapshot(params: effective)
                    return
                }
            }
        }
        apply(.finished(generation: generation, account: account, result: result, now: now()))
    }

    /// Shows the newest stored copy (written by a newer request) instead of an older answer.
    private func adoptStoredSnapshot(params: [String: String]) {
        guard let account = machine.account else { return }
        let token = machine.snapshotToken()
        guard let stored = cache.load(account: account, screen: key, params: params), let tokenAccount = token.account else { return }
        apply(.snapshotLoaded(account: tokenAccount, generation: token.generation, response: stored.response, savedAt: stored.savedAt))
    }

    /// Reduce and perform the effects. The machine is reduced on a copy: effects notify every
    /// host (this one included) and a handler must not touch `machine` during the mutation.
    private func apply(_ event: ScreenLoadEvent) {
        var copy = machine
        cache.apply(event, to: &copy)
        machine = copy
    }

    /// Another host (or this one) purged: drop the in-memory copy of what was purged.
    private func purged(account: String, screen: String?) {
        guard account == machine.account, screen == nil || screen == key else { return }
        machine.reduce(.invalidated)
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
