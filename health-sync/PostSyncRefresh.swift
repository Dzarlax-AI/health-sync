import SwiftUI

/// What the server says about the figures of the last upload.
enum SyncCalculation: Equatable {
    /// Still counting; ask again after this many seconds.
    case running(retryAfter: TimeInterval?)
    case finished
    /// No usable answer (offline, an older server, no access).
    case unknown

    /// Only the preview mode marks an upload that is not counted yet. In the
    /// other modes `generating` speaks of the insight texts.
    init(_ generation: TodayInsightsGeneration) {
        self = generation.narrativeMode == "preview" && generation.state == "generating"
            ? .running(retryAfter: generation.retryAfterSeconds.map(TimeInterval.init)) : .finished
    }
}

/// One refresh cycle after a sync: the screen is re-read at once and once more
/// when the server has counted the upload. A server that does not report the
/// calculation gets one late re-read instead. The cycle belongs to one account
/// and ends with its task.
@MainActor
struct PostSyncRefresh {
    /// The late re-read when the server does not report the calculation.
    static let fallbackDelay: TimeInterval = 45
    /// No poll starts after this; the last one and its pause may end later. The server reports at most three minutes.
    static let waitLimit: TimeInterval = 195
    static let retryRange: ClosedRange<TimeInterval> = 10...60
    static let defaultRetry: TimeInterval = 15

    var status: @MainActor () async -> SyncCalculation = { await ServerClient.shared.syncCalculation() }
    var account: @MainActor () -> String? = { ServerClient.shared.screenAccountKey() }
    var sleep: @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }

    /// Returns false when the cycle was cut short (cancelled, another account).
    func run(refreshNow: Bool, refresh: @MainActor () async -> Void) async -> Bool {
        guard let owner = account() else { return false }
        func isCurrent() -> Bool { !Task.isCancelled && account() == owner }

        if refreshNow {
            await refresh()
            guard isCurrent() else { return false }
        }
        let started = now()
        var wasRunning = false
        // Slow answers count too, not only the pauses between them.
        while now() - started < .seconds(Self.waitLimit) {
            let answer = await status()
            guard isCurrent() else { return false }
            if answer == .finished, wasRunning { break }
            let delay: TimeInterval
            switch answer {
            case .running(let retry):
                wasRunning = true
                delay = min(max(retry ?? Self.defaultRetry, Self.retryRange.lowerBound), Self.retryRange.upperBound)
            case .unknown where wasRunning: delay = Self.defaultRetry
            case .finished, .unknown: delay = Self.fallbackDelay
            }
            do { try await sleep(delay) } catch { return false }
            guard isCurrent() else { return false }
            if !wasRunning { break }
        }
        await refresh()
        return isCurrent()
    }
}

/// Decides which syncs a screen still has to show.
struct PostSyncTrigger {
    /// A screen opened this soon after a sync may have loaded uncounted data.
    static let recent: TimeInterval = 180

    private var shownAt = Date.distantPast
    private var handled: Date?

    /// The screen appeared and loads its content itself.
    mutating func appeared(now: Date) {
        shownAt = now
        if handled == nil { handled = now.addingTimeInterval(-Self.recent) }
    }

    /// Nil when the sync needs nothing; otherwise whether to re-read at once.
    func refreshNow(for sync: Date) -> Bool? {
        guard let handled, sync > handled else { return nil }
        return sync > shownAt
    }

    mutating func finished(_ sync: Date) { handled = sync }
}

private struct PostSyncRefreshModifier: ViewModifier {
    private struct Cycle: Equatable {
        let sync: Date?
        let active: Bool
    }

    let refresh: @MainActor () async -> Void
    private let syncEngine = SyncEngine.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var trigger = PostSyncTrigger()

    init(refresh: @escaping @MainActor () async -> Void) { self.refresh = refresh }

    func body(content: Content) -> some View {
        content
            .onAppear { trigger.appeared(now: Date()) }
            // A new sync replaces the running cycle; leaving the screen or the app ends it.
            .task(id: Cycle(sync: syncEngine.lastSync, active: scenePhase == .active)) {
                guard scenePhase == .active, let sync = syncEngine.lastSync,
                      let refreshNow = trigger.refreshNow(for: sync) else { return }
                if await PostSyncRefresh().run(refreshNow: refreshNow, refresh: refresh) { trigger.finished(sync) }
            }
    }
}

extension View {
    /// Re-reads a visible screen after a sync. `refresh` must keep what is shown.
    func refreshAfterSync(_ refresh: @escaping @MainActor () async -> Void) -> some View {
        modifier(PostSyncRefreshModifier(refresh: refresh))
    }
}
