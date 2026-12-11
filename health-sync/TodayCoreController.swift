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

    @ObservationIgnored private var started = 0
    @ObservationIgnored private var published = 0
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private let fetchBriefing: @MainActor () async throws -> BriefingResponse
    @ObservationIgnored private let fetchHistory: @MainActor () async throws -> [ReadinessPoint]
    @ObservationIgnored private let fetchNight: @MainActor () async throws -> SleepNight?

    init(fetchBriefing: @escaping @MainActor () async throws -> BriefingResponse = { try await ServerClient.shared.healthBriefing() },
         fetchHistory: @escaping @MainActor () async throws -> [ReadinessPoint] = { try await ServerClient.shared.readinessHistory(days: 30) },
         fetchNight: @escaping @MainActor () async throws -> SleepNight? = { try await ServerClient.shared.latestSleepNight() }) {
        self.fetchBriefing = fetchBriefing
        self.fetchHistory = fetchHistory
        self.fetchNight = fetchNight
    }

    /// Clears everything for a new account; answers to earlier loads are dropped.
    func reset() {
        published = started
        briefing = nil
        history = []
        latestNight = nil
        loadError = nil
        lastLoadedAt = nil
        hasAnswer = false
        interrupted = false
    }

    func load() async {
        started += 1
        let sequence = started
        inFlight += 1
        isLoading = true
        // The spinner stays while any load runs, so a cancelled newer load
        // cannot hide one that is still on its way.
        defer {
            inFlight -= 1
            if inFlight == 0 { isLoading = false }
        }
        async let briefingTask = fetchBriefing()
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
            if published == sequence { lastLoadedAt = Date() }
        } catch {
            if DashboardError.isCancellation(error) || Task.isCancelled {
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
