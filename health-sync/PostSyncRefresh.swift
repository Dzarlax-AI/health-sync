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

/// A viewer read can outlive its cancelled task (for example, when joining
/// Sleep's initial load). Keep one waiter in the new foreground task. A user
/// request supersedes both the current generation and any queued read.
@MainActor
final class RefreshGate {
    private(set) var current: UUID?
    private var pending: CheckedContinuation<UUID?, Never>?
    var hasPendingRead: Bool { pending != nil }

    func begin(automatic: Bool) async -> UUID? {
        guard !Task.isCancelled else { return nil }
        if automatic, let active = ViewerRefresh.isCurrent, !active() { return nil }
        if automatic, current != nil {
            // Post-sync reads keep their existing skip-when-busy behavior.
            guard let active = ViewerRefresh.isCurrent else { return nil }
            let reserved = await withCheckedContinuation { next in
                pending?.resume(returning: nil)
                pending = next
            }
            guard let reserved, reserved == current else { return nil }
            guard !Task.isCancelled, active() else {
                finish(reserved)
                return nil
            }
            return reserved
        }
        invalidate()
        let id = UUID()
        current = id
        return id
    }

    func finish(_ id: UUID) {
        guard current == id else { return }
        current = pending == nil ? nil : UUID()
        pending?.resume(returning: current)
        pending = nil
    }

    func invalidate() {
        current = nil
        pending?.resume(returning: nil)
        pending = nil
    }
}

/// The screen loads itself on appearance. Only a return to the foreground
/// can bring the next read forward.
@MainActor
struct ViewerRefresh {
    // Nested loaders inherit the same account check and the view task's cancellation.
    @TaskLocal static var isCurrent: (@MainActor @Sendable () -> Bool)?
    var reads = RefreshGate()
    var interval: Duration = PostSyncFixture.fastPolling ? .seconds(2) : .seconds(120)
    var account: @MainActor () -> String? = { ServerClient.shared.screenAccountKey() }
    var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }

    func run(lastRead: ContinuousClock.Instant?, refresh: @MainActor () async -> Void) async {
        let age = lastRead.map { now() - $0 } ?? .zero
        var delay = age >= .seconds(15) ? .zero : max(.zero, interval - age)
        while !Task.isCancelled {
            let owner = account()
            if delay > .zero {
                do { try await sleep(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            delay = interval
            // A changed account gets its own interval. With no account yet,
            // check for a first configuration at the end of the wait.
            guard let current = account(), owner == nil || current == owner else { continue }
            await Self.$isCurrent.withValue({ account() == current }) {
                guard let id = await reads.begin(automatic: true) else { return }
                defer { reads.finish(id) }
                await refresh()
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var dashboardTabSelected = true
}

private struct PostSyncRefreshModifier: ViewModifier {
    private struct Cycle: Equatable {
        let sync: Date?
        let active: Bool
        let viewer: Bool
        let pulling: Bool
    }

    let manual: @MainActor () async -> Void
    let refresh: @MainActor () async -> Void
    private let syncEngine = SyncEngine.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.inlineTodayPane) private var inlinePane
    @Environment(\.dashboardTabSelected) private var tabSelected
    @ViewerSetting private var viewer
    @State private var lastRead: ContinuousClock.Instant?
    @State private var reads = RefreshGate()
    @State private var trigger = PostSyncTrigger()

    @State private var pullID: UUID?
    @State private var registration = UUID()

    init(manual: @escaping @MainActor () async -> Void, refresh: @escaping @MainActor () async -> Void) {
        self.manual = manual
        self.refresh = refresh
    }

    // Pause the viewer timer during a pull and measure the next interval from completion.
    private func pull() async {
        let id = UUID()
        pullID = id
        await manual()
        if pullID == id {
            lastRead = .now
            pullID = nil
        }
    }

    func body(content: Content) -> some View {
        let active = scenePhase == .active && (!viewer || tabSelected)
        let pulling = viewer && pullID != nil
        content
            .refreshable { await pull() }
            .onAppear {
                if let pane = inlinePane, let target = pane.selected?.target {
                    pane.sessions.inlineRefresh = (registration, target, pull)
                }
                trigger.appeared(now: Date())
                lastRead = ContinuousClock.now
            }
            .onDisappear {
                if inlinePane?.sessions.inlineRefresh?.id == registration {
                    inlinePane?.sessions.inlineRefresh = nil
                }
                lastRead = nil
            }
            // A new sync replaces the running cycle; leaving the screen or the app ends it.
            .task(id: Cycle(sync: viewer ? nil : syncEngine.lastSync, active: active, viewer: viewer, pulling: pulling)) {
                guard active, !pulling else { return }
                if viewer {
                    await ViewerRefresh(reads: reads).run(lastRead: lastRead) {
                        lastRead = ContinuousClock.now
                        await refresh()
                        if !Task.isCancelled { lastRead = ContinuousClock.now }
                    }
                    return
                }
                guard let sync = syncEngine.lastSync,
                      let refreshNow = trigger.refreshNow(for: sync) else { return }
                if await PostSyncRefresh().run(refreshNow: refreshNow, refresh: refresh) { trigger.finished(sync) }
            }
    }
}

extension View {
    /// Re-reads a visible screen after a sync. `refresh` must keep what is shown.
    @MainActor func refreshAfterSync(manual: @escaping @MainActor () async -> Void,
                                     _ refresh: @escaping @MainActor () async -> Void) -> some View {
        modifier(PostSyncRefreshModifier(manual: manual, refresh: refresh))
    }
}
