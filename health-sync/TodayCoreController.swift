import Foundation
import Observation

/// Loads Today's core data (briefing, readiness history, latest night).
///
/// Loads overlap: the view's `.task`, pull-to-refresh, a check-in answer and
/// a day change can each start one, and SwiftUI cancels the task that started
/// a load when the view disappears or its task identity changes. Ownership is
/// therefore decided by what has been *published*, not by which load started
/// last: a successful answer is shown unless a newer load has already
/// published, even when a newer load is still running or was cancelled.
/// A cancelled load never publishes an error and never leaves the screen in
/// the "no data" state: `interrupted` asks the view to load again.
@MainActor
@Observable
final class TodayCoreController {
    private(set) var briefing: BriefingResponse?
    private(set) var history: [ReadinessPoint] = []
    private(set) var latestNight: SleepNight?
    private(set) var isLoading = false
    private(set) var loadError: DashboardError?
    private(set) var lastLoadedAt: Date?
    /// A load finished with an answer (data or a shown error) since the last reset.
    private(set) var hasAnswer = false
    /// The newest load was cancelled before anything could be shown.
    private(set) var interrupted = false

    @ObservationIgnored private var appearLoad: Task<Void, Never>?
    @ObservationIgnored private var started = 0
    @ObservationIgnored private var published = 0
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private let fetchBriefing: @MainActor () async throws -> BriefingResponse
    @ObservationIgnored private let fetchHistory: @MainActor () async throws -> [ReadinessPoint]
    @ObservationIgnored private let fetchNight: @MainActor () async throws -> SleepNight?
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(fetchBriefing: @escaping @MainActor () async throws -> BriefingResponse = { try await ServerClient.shared.healthBriefing() },
         fetchHistory: @escaping @MainActor () async throws -> [ReadinessPoint] = { try await ServerClient.shared.readinessHistory(days: 30) },
         fetchNight: @escaping @MainActor () async throws -> SleepNight? = { try await ServerClient.shared.latestSleepNight() },
         clock: @escaping @MainActor () -> Date = { Date() },
         calendar: Calendar = .current) {
        self.fetchBriefing = fetchBriefing
        self.fetchHistory = fetchHistory
        self.fetchNight = fetchNight
        self.clock = clock
        self.calendar = calendar
    }

    /// How long an answer counts as current when Today appears again (on the
    /// same local day only: after midnight Today always loads again).
    static let appearMaxAge: TimeInterval = 60

    /// The load for Today appearing (launch, a tab switch back to Today).
    ///
    /// A tab's `.task` runs on every appearance and SwiftUI cancels it when
    /// the tab disappears, which `TabView` reports about 0.8 s after the
    /// switch. Loading straight from that task restarted the slow briefing on
    /// every return to Today and aborted it whenever the user left mid-load.
    /// Here the fetch runs in its own task, so leaving Today does not cancel
    /// it; a load already running is joined, and a recent answer is kept.
    func loadOnAppear(maxAge: TimeInterval = TodayCoreController.appearMaxAge, capture: BriefingResponse? = nil) async {
        if let appearLoad {
            LoadTrace.event("today.loadOnAppear join")
            await appearLoad.value
            return
        }
        let now = clock()
        if briefing != nil, loadError == nil, let lastLoadedAt,
           now.timeIntervalSince(lastLoadedAt) < maxAge, calendar.isDate(lastLoadedAt, inSameDayAs: now) {
            LoadTrace.event("today.loadOnAppear fresh, skip")
            return
        }
        let task = Task { await self.load(capture: capture) }
        appearLoad = task
        await task.value
        if appearLoad == task { appearLoad = nil }
    }

    /// Clears everything for a new account; answers to earlier loads are dropped.
    func reset() {
        // An appearance load still running belongs to the old account: its
        // answer is dropped below, and the next appearance must not join it.
        appearLoad = nil
        // The reset takes a sequence of its own: a load that already published
        // its briefing would otherwise still own `published` and could write
        // the old account's history or night after the reset.
        started += 1
        published = started
        briefing = nil
        history = []
        latestNight = nil
        loadError = nil
        lastLoadedAt = nil
        hasAnswer = false
        interrupted = false
    }

    private func resolveBriefing(_ capture: BriefingResponse?) async throws -> BriefingResponse {
        if let capture { return capture }
        return try await fetchBriefing()
    }

    func load(capture: BriefingResponse? = nil) async {
        started += 1
        let sequence = started
        LoadTrace.event("today.load start #\(sequence)")
        inFlight += 1
        isLoading = true
        // The spinner stays while any load runs, so a cancelled newer load
        // cannot hide one that is still on its way.
        defer {
            inFlight -= 1
            if inFlight == 0 { isLoading = false }
        }
        async let briefingTask = resolveBriefing(capture)
        async let historyTask = fetchHistory()
        async let nightTask = fetchNight()

        do {
            let value = try await briefingTask
            // Only a newer load that already published (or a reset) wins.
            guard sequence > published else { return }
            published = sequence
            briefing = value
            loadError = nil
            hasAnswer = true
            interrupted = false
            LoadTrace.event("today.load finish #\(sequence)")
            do {
                let loaded = try await historyTask
                if published == sequence { history = loaded }
            } catch {
                // A failed history clears stale points; a cancelled one keeps them.
                if published == sequence, !DashboardError.isCancellation(error), !Task.isCancelled { history = [] }
            }
            // A failed lookup keeps the night already on screen; only a
            // successful answer (a night or none) replaces it.
            if let night = try? await nightTask, published == sequence {
                latestNight = night
            }
            if published == sequence { lastLoadedAt = clock() }
        } catch {
            if DashboardError.isCancellation(error) || Task.isCancelled {
                LoadTrace.event("today.load cancel #\(sequence)")
                if sequence == started, briefing == nil, loadError == nil { interrupted = true }
                return
            }
            guard sequence == started, sequence > published, let mapped = DashboardError.make(error) else { return }
            loadError = mapped
            hasAnswer = true
            interrupted = false
        }
    }
}
