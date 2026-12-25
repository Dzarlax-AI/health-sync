import Foundation
import HealthKit
import Observation
import OSLog
import UserNotifications

@MainActor
@Observable
final class SyncEngine {
    static let shared = SyncEngine()

    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var lastPointCount = 0
    private(set) var lastError: String?
    private(set) var history: [SyncEntry] = []
    /// History rows from before account association was introduced. These
    /// remain visible only as explicitly unassociated legacy attempts.
    private(set) var legacyHistory: [SyncEntry] = []
    private(set) var resyncProgress: (current: Int, total: Int)?
    private(set) var uiState: SyncUIState
    var status: SyncStatus { uiState.status }
    var metricsSnapshot: SyncChannelSnapshot { uiState.metrics }
    var workoutsSnapshot: SyncChannelSnapshot { uiState.workouts }
    var primaryAction: SyncPrimaryAction { uiState.primaryAction }
    var canSync: Bool { uiState.canSync }

    private let configuration: SyncConfigurationProviding
    private let health: HealthDataFetching
    private let transport: SyncTransport
    private let stateStore: SyncStateStoring
    private let candidateDelivery: SleepCandidateDelivery?
    private struct DeferredSleepCapture {
        let input: SleepCandidateCapture
        let authorization: SleepCandidateAuthorization
        let startedAt: Date
    }
    private var observerFollowUpQueued = false
    private var deferredSleepCaptures: [DeferredSleepCapture] = []
    private let defaults: UserDefaults
    private let historyStore: SyncHistoryStore
    private let clock: () -> Date
    private let log = Logger(subsystem: "health-sync", category: "sync")
    private let productionComposition: Bool
    private var state: SyncPersistedState?
    private var timer: Timer?
    private var task: Task<SyncOutcome, Never>?
    private var activeFingerprint: String?
    private var runOwner: UUID?
    private var historyScope: String?
    private var activeMetricsSince: Date?
    private var activeWorkoutsSince: Date?
    private var lastActiveLaunch: Date?
    private var transientPersistenceFailure: SyncFailure?
    /// True while the deep history runner owns a task.
    private(set) var isUploadingHistory = false
    /// True from a Start until its run owns the history task (covers the
    /// "All time" discovery), so a second Start cannot replace the job.
    private(set) var isStartingHistory = false
    /// The Diagnostics history export in progress (or its last result).
    private(set) var exportProgress: HistoryExportProgress?
    /// Set by Cancel or backgrounding; the export stops at its next step.
    private var exportStop: HistoryExportStop?
    /// Keeps the screen on during an export.
    var screenAwake: ScreenAwakeControlling = NoScreenAwake()
    /// The Start in progress. Backgrounding clears it, so a Start whose
    /// discovery finishes in the background never hands its plan to the runner.
    private var pendingHistoryStart: UUID?
    /// Test seam: runs once a regular sync has reserved its turn.
    var onRegularTurnReserved: (() -> Void)?
    /// Why the history runner last paused on its own (network, server).
    private(set) var historyFailure: SyncFailure?
    private var historyTask: Task<Void, Never>?
    /// The history chunk in flight. A regular sync waits for it so chunks and
    /// regular syncs never upload at the same time.
    private var historyChunkTask: Task<HistoryStep, Never>?
    /// Regular syncs that reserved their turn (waiting for the chunk in
    /// flight, or running). The history runner starts no chunk meanwhile.
    private var regularSyncReservations = 0
    private var regularTurnWaiters: [CheckedContinuation<Void, Never>] = []
    /// The encoded request of the history chunk in flight (lost-ACK replay).
    var historyInFlight: HistoryInFlightStoring = HistoryInFlightFileStore()
    /// The device time zone a new history job is planned in (test seam).
    var currentTimeZone: () -> TimeZone = { .current }
    /// Test seam for the local "Synced N data points" notification.
    var localNotificationHook: ((Int) -> Void)?

    private let legacyDateKey = "health-sync.last-sync-date"
    private let migrationKey = "health-sync.sync-state.legacy-migrated.v1"
    private let metricsOverlap: TimeInterval = 24 * 60 * 60
    /// Observer-driven syncs after a clean sync this recent are skipped. The
    /// 24-hour overlap of the next pass picks up what arrived meanwhile.
    static let observerThrottle: TimeInterval = 10 * 60
    /// The shortest retry delay after the server rejected or did not confirm
    /// an upload during automatic syncs.
    static let rejectedRetryFloor: TimeInterval = 60 * 60

    private func recentlySynced(_ config: SyncConfiguration) -> Bool {
        guard let current = (state?.fingerprint == config.accountScope ? state : nil)
                ?? (try? stateStore.load(fingerprint: config.accountScope)),
              current.fullResyncStart == nil,
              current.metrics.failure == nil || isOnlyOversizedFailure(current), current.metrics.pendingSince == nil,
              current.workouts.failure == nil, current.workouts.pendingSince == nil,
              current.followUpMetricsSince == nil, current.followUpWorkoutsSince == nil,
              let last = later(current.metrics.acceptedAt, current.metrics.scannedThrough) else { return false }
        let age = clock().timeIntervalSince(last)
        return age >= 0 && age < Self.observerThrottle
    }
    private let initialSleepHistoryDays = 90

    var isBuildingInitialSleepHistory: Bool {
        guard let state,
              state.initialSleepHistoryState == .pending,
              let config = try? configuration.snapshot() else {
            return false
        }
        return config.metricGroups.contains(.sleep)
    }

    private init() {
        configuration = UserDefaultsSyncConfiguration.shared
        health = HealthKitManager.shared
        screenAwake = IdleTimerScreenAwake()
        let uploader = URLSessionSyncTransport()
        transport = uploader
        candidateDelivery = SleepCandidateDelivery(journal: SleepCandidateJournal(), transport: uploader,
                                                   readChanges: { start, anchor in
            try await HealthKitManager.shared.sleepChangePage(start: start, savedAnchor: anchor)
        }) {
            // Always send candidates. The server decides per profile whether
            // they are stored and whether they affect results.
            SleepCandidateAuthorization.automatic(for: $0)
        }
        stateStore = SyncStateStore()
        defaults = .standard
        historyStore = SyncHistoryStore()
        clock = Date.init
        productionComposition = true
        history = []
        legacyHistory = []
        lastPointCount = 0
        uiState = Self.fixtureState ?? Self.ui(metrics: .idle, workouts: .idle, configured: false, syncing: false)
    }

    init(configuration: SyncConfigurationProviding, health: HealthDataFetching,
         transport: SyncTransport, stateStore: SyncStateStoring,
         defaults: UserDefaults, historyStore: SyncHistoryStore,
         clock: @escaping () -> Date = Date.init, candidateDelivery: SleepCandidateDelivery? = nil) {
        self.candidateDelivery = candidateDelivery
        self.configuration = configuration; self.health = health; self.transport = transport
        self.stateStore = stateStore; self.defaults = defaults; self.historyStore = historyStore; self.clock = clock
        self.productionComposition = false
        self.historyInFlight = InMemoryHistoryInFlightStore()
        self.screenAwake = NoScreenAwake()
        self.history = []
        self.legacyHistory = []
        self.lastPointCount = 0
        self.uiState = Self.ui(metrics: .idle, workouts: .idle, configured: false, syncing: false)
    }

    func refreshConfiguration() {
        // UI fixtures are an explicit, test-only launch contract. Keep the
        // injected state stable while Settings and dashboard views refresh
        // configuration during navigation; never inspect credentials or
        // touch persisted/network state for this path.
        if let fixture = Self.fixtureState {
            uiState = fixture
            return
        }
        if productionComposition { WidgetRefresh.setViewOnly(configuration.viewerOnly) }
        let config: SyncConfiguration
        do { config = try configuration.snapshot() }
        catch is APIKeyError {
            _ = configurationFailure()
            return
        } catch {
            state = nil; clearVisibleAccountState(); uiState = Self.ui(metrics: .idle, workouts: .idle, configured: false, syncing: isSyncing)
            if productionComposition { WidgetRefresh.setConnection(nil) }
            return
        }
        if productionComposition { WidgetRefresh.setConnection(WidgetConnection(endpoint: config.endpoint, key: config.apiKey)) }
        // A permission taken back, whole or in part, counts even if the saved state cannot be read.
        if productionComposition { WidgetRefresh.setUpload(config, appSentAt: WidgetStore.shared.uploadPlan?.appSentAt) }
        do {
            if historyScope != nil && historyScope != config.accountScope { clearVisibleAccountState() }
            historyScope = config.accountScope
            let loaded = try loadState(config)
            discardStaleHistoryRequest(config, loaded)
            history = loadVisibleHistory(config.accountScope)
            legacyHistory = loadLegacyHistory()
            state = loaded; lastSync = later(loaded.metrics.acceptedAt, loaded.workouts.acceptedAt)
            lastPointCount = loaded.metrics.acceptedCount + loaded.workouts.acceptedCount
            publish(config, loaded)
            if productionComposition { WidgetRefresh.setUpload(config, appSentAt: loaded.metrics.acceptedAt) }
            if timer != nil { startForegroundTimer() }
            if productionComposition { BackgroundSyncManager.shared.applyConfiguration() }
        } catch { setStateFailure() }
    }

    func startForegroundTimer() {
        stopForegroundTimer()
        guard !SyncRuntime.isTestMode, let config = try? configuration.snapshot(), !config.viewerOnly else { return }
        timer = Timer.scheduledTimer(withTimeInterval: config.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in _ = await self?.syncNow(reason: .foregroundTimer) }
        }
    }

    /// Stops uploads in flight when view only is turned on. The saved cursors
    /// stay, so turning it off later continues where the last upload ended.
    func viewerModeChanged() {
        if configuration.viewerOnly {
            pauseHistoryUpload()
            cancelHistoryExport()
            cancelCurrentSync()
        }
        refreshConfiguration()
        startForegroundTimer()
    }

    func stopForegroundTimer() { timer?.invalidate(); timer = nil }

    func handleAppBecameActive() {
        if productionComposition { BackgroundSyncManager.shared.recoverAfterUnlock() }
        // Loading durable status is independent from whether this activation
        // should trigger an upload. Settings must not look freshly installed
        // just because the user disabled sync-on-launch.
        refreshConfiguration()
        startForegroundTimer()
        guard let config = try? configuration.snapshot(), config.syncOnLaunch else { return }
        let now = clock()
        guard lastActiveLaunch.map({ now.timeIntervalSince($0) >= 60 }) ?? true else { return }
        lastActiveLaunch = now
        Task { _ = await syncNow(reason: .appActivation) }
    }

    func syncNow(reason: SyncReason = .manual, owner: UUID? = nil) async -> SyncOutcome {
        guard !Task.isCancelled else { return .cancelled }
        // XCTest and explicit UI fixtures must never wake HealthKit or send a
        // real request through the production singleton. Injected engines keep
        // exercising the same state machine with fakes.
        if productionComposition && SyncRuntime.isTestMode { return .disabled }
        // Reserve the turn before waiting for the history chunk in flight and
        // hold it until this run finishes, so the runner cannot slip the next
        // chunk in between.
        regularSyncReservations += 1
        defer { releaseRegularTurn() }
        onRegularTurnReserved?()
        if let historyChunkTask {
            _ = await historyChunkTask.value
            // A caller cancelled while waiting (e.g. an expired background
            // task) must not start a regular run nobody will cancel.
            guard !Task.isCancelled else { return .cancelled }
        }
        guard let config = try? configuration.snapshot() else { return configurationFailure() }
        if config.viewerOnly { return .disabled }
        let isObserver = reason == .observer || reason == .oxygenObserver
        if (reason == .backgroundTask || isObserver || reason == .dailyResync) && !config.backgroundEnabled {
            return .disabled
        }
        if let task {
            guard activeFingerprint == config.fingerprint else { return configurationFailure() }
            // HealthKit observers fire in bursts (steps, heart rate, energy,
            // sleep). Coalesce a burst into one follow-up pass: an update that
            // lands after this pass read its range is still uploaded.
            if isObserver, observerFollowUpQueued { return await waitForSyncTask(task) }
            do {
                try scheduleFollowUp(config)
                if isObserver { observerFollowUpQueued = true }
            }
            catch { return stateFailureOutcome() }
            return await waitForSyncTask(task)
        }
        if reason == .observer, recentlySynced(config) { return .acceptedNoData }
        do {
            var loaded = try loadState(config)
            loaded.requestedGeneration += 1
            try stateStore.save(loaded)
            state = loaded; activeFingerprint = config.fingerprint; runOwner = owner; isSyncing = true; publish(config, loaded)
            let newTask: Task<SyncOutcome, Never> = Task { @MainActor [weak self] in
                guard let self else { return SyncOutcome.cancelled }
                let outcome = await self.run(config: config, reason: reason)
                // Clear before the task publishes completion. A trigger that
                // arrives after the generation loop ends then starts a fresh
                // coordinator instead of writing work onto a dead task.
                self.isSyncing = false
                self.activeFingerprint = nil
                self.runOwner = nil
                self.activeMetricsSince = nil
                self.activeWorkoutsSince = nil
                self.refreshConfiguration()
                self.task = nil
                return outcome
            }
            task = newTask
            let result = await waitForSyncTask(newTask)
            return result
        } catch { return stateFailureOutcome() }
    }

    private func releaseRegularTurn() {
        regularSyncReservations -= 1
        guard regularSyncReservations == 0 else { return }
        let waiters = regularTurnWaiters
        regularTurnWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    /// The history runner's gate: waits while a regular sync holds its turn.
    fileprivate func waitForRegularTurn() async {
        while regularSyncReservations > 0 || task != nil {
            if let task {
                _ = await task.value
            } else {
                await withCheckedContinuation { regularTurnWaiters.append($0) }
            }
        }
    }

    func retryNow() async -> SyncOutcome { await syncNow(reason: .manual) }

    func syncAfterConnectionTest() async -> SyncOutcome {
        guard let config = try? configuration.snapshot(), config.syncOnLaunch else { return .disabled }
        // An explicit successful connection check must be able to retry a
        // persisted authentication failure from a temporary server outage.
        return await syncNow(reason: .manual)
    }

    func syncFullDays(daysBack: Int = 2, reason: SyncReason = .manual, owner: UUID? = nil) async -> SyncOutcome {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: clock())
        let start = calendar.date(byAdding: .day, value: -(max(1, daysBack) - 1), to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? clock()
        return await syncFullDays(in: DateInterval(start: start, end: end), reason: reason, owner: owner)
    }

    /// Replays the original calendar interval even after a delayed unlock.
    func syncFullDays(in interval: DateInterval, reason: SyncReason, owner: UUID? = nil) async -> SyncOutcome {
        guard !Task.isCancelled else { return .cancelled }
        guard let config = try? configuration.snapshot() else { return configurationFailure() }
        if config.viewerOnly { return .disabled }
        do {
            var loaded = try loadState(config)
            // A daily or unlock resync covers a fixed window. Extend it back to
            // the regular cursor so an older gap (server or background silent
            // longer than the window) is uploaded instead of being cleared.
            let start = min(interval.start, metricsSince(loaded, clock()))
            let nothingPending = loaded.metrics.pendingSince == nil && loaded.followUpMetricsSince == nil &&
                loaded.fullResyncStart == nil
            let scannedBefore = nothingPending ? loaded.metrics.scannedThrough : nil
            loaded.metrics.pendingSince = earlier(loaded.metrics.pendingSince, start)
            loaded.fullResyncStart = earlier(loaded.fullResyncStart, start)
            loaded.fullResyncEnd = max(loaded.fullResyncEnd ?? interval.end, interval.end)
            loaded.fullResyncRevision = (loaded.fullResyncRevision ?? 0) + 1
            let resyncStart = loaded.fullResyncStart ?? start
            if var progress = loaded.fullResyncProgress, progress.start == resyncStart {
                // Keep an interrupted resync's progress. A request that the
                // applied ones already cover (unlock recovery resubmits the
                // same interval) must not rewind it, or repeated interrupted
                // recoveries would upload the same prefix forever. A new
                // request re-uploads its own days even if they were sent.
                let covered = progress.request.map { $0.start <= interval.start && interval.end <= $0.end } ?? false
                if !covered {
                    progress.nextDay = min(progress.nextDay, interval.start)
                    progress.sleepUploadedThrough = progress.sleepUploadedThrough.map { min($0, interval.start) }
                    progress.request = progress.request.map {
                        DateInterval(start: min($0.start, interval.start), end: max($0.end, interval.end))
                    } ?? interval
                }
                loaded.fullResyncProgress = progress
            } else {
                loaded.fullResyncProgress = .init(start: resyncStart, nextDay: resyncStart,
                                                  sleepUploadedThrough: nil, request: interval,
                                                  scannedBefore: scannedBefore)
            }
            if config.workoutsEnabled { loaded.workouts.pendingSince = earlier(loaded.workouts.pendingSince, start) }
            try stateStore.save(loaded); state = loaded
        } catch { return stateFailureOutcome() }
        return await syncNow(reason: reason, owner: owner)
    }

    func cancelCurrentSync(owner: UUID? = nil) {
        guard owner == nil || owner == runOwner else { return }
        task?.cancel(); Task { await health.cancelActiveQueries() }
    }

    func testConnection() async -> ConnectionTestResult {
        if productionComposition && SyncRuntime.isTestMode {
            return .failed(.init(.configuration, .testModeDisabled))
        }
        guard let config = try? configuration.snapshot() else { return .failed(configurationAccessFailure) }
        do {
            try await transport.validate(configuration: config)
            guard isCurrent(config) else { return .failed(configurationFailureValue) }
            return .accepted
        }
        catch { return .failed(failure(error)) }
    }

    private func run(config: SyncConfiguration, reason: SyncReason) async -> SyncOutcome {
        defer { deferredSleepCaptures.removeAll() }
        var result: SyncOutcome = .acceptedNoData
        while !Task.isCancelled {
            guard var current = state, current.fingerprint == config.accountScope else { return configurationFailure() }
            let generation = current.requestedGeneration
            // A new pass reads fresh data; the next observer burst may queue
            // one more follow-up.
            observerFollowUpQueued = false
            let cutoff = clock()
            activeMetricsSince = metricsSince(current, cutoff)
            activeWorkoutsSince = workoutsSince(current, cutoff)
            if !config.metricGroups.isEmpty { current.metrics.pendingSince = earlier(current.metrics.pendingSince, activeMetricsSince) }
            if config.workoutsEnabled { current.workouts.pendingSince = earlier(current.workouts.pendingSince, activeWorkoutsSince) }
            // The queued lower bounds are consumed by this captured generation.
            // A later trigger writes a new value while an await is outstanding.
            current.followUpMetricsSince = nil; current.followUpWorkoutsSince = nil
            guard save(current, config) else { return stateFailureOutcome() }
            result = await runOne(config: config, cutoff: cutoff, reason: reason)
            guard isCurrent(config) else { return configurationFailure() }
            if Task.isCancelled { return await cancelled(config) }
            guard let after = state, after.fingerprint == config.accountScope else { return configurationFailure() }
            if after.requestedGeneration <= generation {
                var completed = after
                completed.completedGeneration = generation
                guard save(completed, config) else { return stateFailureOutcome() }
                // Candidate delivery runs after the legacy checkpoint. A
                // background expiry here must leave that checkpoint accepted.
                if let candidateDelivery, isCurrent(config), !Task.isCancelled {
                    let captures = deferredSleepCaptures
                    deferredSleepCaptures.removeAll()
                    for captured in captures {
                        guard isCurrent(config), !Task.isCancelled else { break }
                        await candidateDelivery.captureWithDeletionEvidence(captured.input, configuration: config,
                            authorization: captured.authorization, sampleReadStartedAt: captured.startedAt) {
                            self.isCurrent(config)
                        }
                    }
                    if Task.isCancelled || !isCurrent(config) { return result }
                    await readInitialSleepCandidates(config, cutoff)
                    await candidateDelivery.deliver(configuration: config, clock: clock) { self.isCurrent(config) }
                }
                guard !Task.isCancelled, isCurrent(config),
                      let latest = state, latest.requestedGeneration > generation else { return result }
            }
        }
        return await cancelled(config)
    }

    private func runOne(config: SyncConfiguration, cutoff: Date, reason: SyncReason) async -> SyncOutcome {
        if reason.mayRequestAuthorization {
            do { try await health.requestAuthorization() }
            catch { return await failBoth(config, cutoff, error) }
            guard isCurrent(config) else { return configurationFailure() }
        }
        await sendInitialSleepHistoryIfNeeded(config, cutoff, reason)
        if Task.isCancelled { return await cancelled(config) }
        await sendNewTypeBackfillIfNeeded(config, cutoff, reason)
        if Task.isCancelled { return await cancelled(config) }
        let metric = await sendMetrics(config, cutoff, reason)
        if Task.isCancelled { return await cancelled(config) }
        let workouts = await sendWorkouts(config, cutoff, reason)
        return finish(metric, workouts, config)
    }

    private func readInitialSleepCandidates(_ config: SyncConfiguration, _ cutoff: Date) async {
        guard let candidateDelivery, let authorization = candidateDelivery.authorized(for: config),
              candidateDelivery.needsInitialRead(config, authorization: authorization) else { return }
        let start = SleepCandidateAuthorization.historyReadStart(cutoff: cutoff, floor: authorization.notBefore)
        do {
            let sampleReadStartedAt = Date()
            let payload = try await health.fetchMetrics(groups: [.sleep], since: start, until: cutoff,
                                                        candidateBundles: authorization.verifiedBundleOnly)
            guard isCurrent(config), !Task.isCancelled else { return }
            await candidateDelivery.captureWithDeletionEvidence(payload.sleepCandidateCapture, configuration: config,
                authorization: authorization, sampleReadStartedAt: sampleReadStartedAt,
                initial: true, notBefore: start) { self.isCurrent(config) }
        } catch {
            // Keep the candidate-only history scan pending independently of legacy sync.
        }
    }

    private func fetchMetricsWithCandidates(_ groups: Set<MetricGroup>, since: Date, until: Date,
                                            configuration config: SyncConfiguration) async throws -> HealthPayload {
        guard groups.contains(.sleep), let candidateDelivery,
              let authorization = candidateDelivery.authorized(for: config) else {
            return try await health.fetchMetrics(groups: groups, since: since, until: until)
        }
        let sampleReadStartedAt = Date()
        let payload = try await health.fetchMetrics(groups: groups, since: since, until: until,
                                                    candidateBundles: authorization.verifiedBundleOnly)
        if isCurrent(config), !Task.isCancelled, let capture = payload.sleepCandidateCapture {
            if authorization.revisionBound && authorization.observeConfirmedDeletions {
                // Retain at most the history and last ordinary read. Anchored
                // I/O runs only after the legacy checkpoint has been saved.
                if deferredSleepCaptures.count == 2 { deferredSleepCaptures.removeFirst() }
                deferredSleepCaptures.append(.init(input: capture, authorization: authorization,
                                                    startedAt: sampleReadStartedAt))
            } else {
                candidateDelivery.capture(capture, configuration: config, authorization: authorization)
            }
        }
        return payload
    }

    /// Seeds the personal sleep reference without making a new user manually
    /// operate a long re-sync. It deliberately sends only the low-volume sleep
    /// family and never blocks the regular fresh-data path on a failed attempt.
    private func sendInitialSleepHistoryIfNeeded(_ config: SyncConfiguration,
                                                 _ cutoff: Date,
                                                 _ reason: SyncReason) async {
        guard reason.mayRequestAuthorization,
              config.metricGroups.contains(.sleep),
              let current = state,
              // An explicit full resync is already the stronger request and
              // includes the sleep-only history. Do not duplicate it with an
              // onboarding pass or alter its durable session accounting.
              current.fullResyncStart == nil,
              current.initialSleepHistoryState == .pending else {
            return
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: cutoff)
        let start = calendar.date(byAdding: .day, value: -(initialSleepHistoryDays - 1), to: today) ?? today
        do {
            let payload = try await fetchMetricsWithCandidates([.sleep], since: start, until: cutoff, configuration: config)
            guard isCurrent(config), !Task.isCancelled else { return }
            // Completion means the server actually received a complete period
            // snapshot, including the meaningful empty-period case. A query
            // with no uploadable evidence is not a receipt and stays pending.
            guard payload.hasUploadableContent else { return }
            _ = try await transport.uploadMetrics(payload, configuration: config, session: nil)
            guard isCurrent(config), !Task.isCancelled else { return }
            guard var updated = state else { return }
            updated.initialSleepHistoryState = .completed
            _ = save(updated, config)
        } catch {
            // Keep the durable pending marker. The next foreground/manual sync
            // may retry, but current-day metrics still proceed below.
        }
    }

    /// Uploads 365 days of every enabled type that has not been backfilled yet,
    /// in 30-day windows, on the shared history runner. Types are marked done
    /// only after every window was accepted by the server; a failure leaves
    /// them pending for the next sync (the server de-duplicates exact keys, so
    /// a repeat is harmless). Runs only for user-visible syncs, after HealthKit
    /// authorization has been requested, so an unanswered permission prompt
    /// cannot be mistaken for an empty history.
    private func sendNewTypeBackfillIfNeeded(_ config: SyncConfiguration,
                                             _ cutoff: Date,
                                             _ reason: SyncReason) async {
        guard reason.mayRequestAuthorization, let current = state else { return }
        let done = current.backfilledTypes ?? []
        let pending = HealthKitBackfill.pendingKeys(done: done, groups: config.metricGroups)
        guard !pending.isEmpty else { return }
        let calendar = Calendar.current
        var job = HistoryPlanner.newTypeBackfill(keys: pending, endingAt: cutoff, calendar: calendar)
        while let head = job.queue.first {
            guard isCurrent(config), !Task.isCancelled else { return }
            switch await sendHistoryChunk(head, job: job, config, calendar: calendar) {
            case .accepted(let points, _, _): HistoryPlanner.advance(&job, .accepted(points: points), calendar: calendar)
            case .tooLarge: HistoryPlanner.advance(&job, .tooLarge, calendar: calendar)
            case .failed, .stale, .unsupported: return // Leave the types pending; regular sync is unaffected.
            }
        }
        guard job.status == .completed, isCurrent(config), !Task.isCancelled, var updated = state else { return }
        updated.backfilledTypes = (updated.backfilledTypes ?? []).union(pending)
        _ = save(updated, config)
    }

    private enum ChannelResult { case accepted(Int), noData, disabled, deferred(SyncFailure) }
    private enum Channel { case metrics, workouts }

    private func sendMetrics(_ config: SyncConfiguration, _ cutoff: Date, _ reason: SyncReason) async -> ChannelResult {
        guard !config.metricGroups.isEmpty else { return .disabled }
        guard var current = state, current.fingerprint == config.accountScope else { return .deferred(configurationFailureValue) }
        if !reason.bypassesRetryDelay,
           let failure = current.metrics.failure,
           failure.code == .configuration || failure.code == .authorization || failure.code == .partialAck { return .deferred(failure) }
        if let retry = current.metrics.retryAt, retry > clock(), !reason.bypassesRetryDelay { return .deferred(current.metrics.failure ?? retryFailure) }
        await retryOversizedMetrics(config)
        guard isCurrent(config), !Task.isCancelled, let refreshed = state else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
        current = refreshed
        if let start = current.fullResyncStart, let end = current.fullResyncEnd {
            return await sendFullResyncMetrics(config, start, min(end, clock()), reason, current.fullResyncRevision)
        }
        let since = activeMetricsSince ?? metricsSince(current, cutoff)
        current.metrics.pendingSince = earlier(current.metrics.pendingSince, since)
        guard save(current, config) else { return .deferred(stateFailureValue) }
        do {
            let payload = try await fetchMetricsWithCandidates(config.metricGroups, since: since, until: cutoff, configuration: config)
            guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
            var updated = state!
            if !payload.hasUploadableContent {
                clear(&updated.metrics, scanned: cutoff, count: 0, accepted: false)
                markOversized(&updated)
                guard save(updated, config) else { return .deferred(stateFailureValue) }
                return .noData
            }
            _ = try await transport.uploadMetrics(payload, configuration: config, session: nil)
            guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
            updated = state!; let count = payload.pointCount
            clear(&updated.metrics, scanned: cutoff, count: count, accepted: true)
            markOversized(&updated)
            guard save(updated, config) else { return .deferred(stateFailureValue) }
            return .accepted(count)
        } catch {
            guard Self.isPayloadTooLarge(error), isCurrent(config), !Task.isCancelled,
                  var split = state else { return await fail(.metrics, config, since, error) }
            // Retrying the same window would only grow the payload with the
            // next cutoff. Upload it as per-day chunks instead.
            log.error("Metrics upload since \(since, privacy: .public) was too large; splitting it by day")
            split.fullResyncStart = earlier(split.fullResyncStart, since)
            split.fullResyncEnd = max(split.fullResyncEnd ?? cutoff, cutoff)
            split.fullResyncRevision = (split.fullResyncRevision ?? 0) + 1
            guard save(split, config), let start = split.fullResyncStart, let end = split.fullResyncEnd else {
                return .deferred(stateFailureValue)
            }
            return await sendFullResyncMetrics(config, start, min(end, clock()), reason, split.fullResyncRevision)
        }
    }

    fileprivate static func isPayloadTooLarge(_ error: Error) -> Bool {
        if case SyncTransportError.http(status: 413, _) = error { return true }
        return false
    }

    /// Uploads one resync chunk. A chunk the server still rejects as too
    /// large cannot shrink further. It returns nil so the caller records it
    /// for a later retry instead of blocking every newer day behind it.
    private func uploadResyncChunk(_ payload: HealthPayload, _ config: SyncConfiguration,
                                   _ session: SyncUploadSession, _ label: String) async throws -> Int? {
        do {
            _ = try await transport.uploadMetrics(payload, configuration: config, session: session)
            return payload.pointCount
        } catch let error where Self.isPayloadTooLarge(error) {
            log.error("Oversized metrics chunk \(label, privacy: .public) (HTTP 413); retrying it later")
            return nil
        }
    }

    private func recordOversized(_ config: SyncConfiguration, day: DateInterval? = nil, sleep: DateInterval? = nil) -> Bool {
        guard var updated = state else { return false }
        var chunks = updated.oversizedMetrics ?? .init(days: [], sleep: [], attempt: 0,
                                                       retryAt: clock().addingTimeInterval(Self.rejectedRetryFloor))
        if let day { chunks.days.append(day) }
        if let sleep { chunks.sleep.append(sleep) }
        updated.oversizedMetrics = chunks
        return save(updated, config)
    }

    private func oversizedFailure(_ chunks: OversizedMetricChunks) -> SyncFailure {
        .init(.rejectedAck, .oversized(chunks.days.count + chunks.sleep.count))
    }

    /// Keeps skipped oversized chunks visible after a metrics receipt clears
    /// the channel. It never sets retryAt, so newer metrics keep flowing.
    private func markOversized(_ updated: inout SyncPersistedState) {
        guard let chunks = updated.oversizedMetrics, !chunks.isEmpty else { return }
        updated.metrics.failure = oversizedFailure(chunks)
        updated.metrics.lastAttemptStatus = .error
    }

    private func isOnlyOversizedFailure(_ state: SyncPersistedState) -> Bool {
        guard let chunks = state.oversizedMetrics, !chunks.isEmpty else { return false }
        return state.metrics.failure == oversizedFailure(chunks) && state.metrics.retryAt == nil
    }

    /// Retries chunks the server rejected as too large, with exponential
    /// backoff, outside the regular cursor.
    private func retryOversizedMetrics(_ config: SyncConfiguration) async {
        guard let chunks = state?.oversizedMetrics, chunks.retryAt <= clock() else { return }
        func retry(_ groups: Set<MetricGroup>, _ interval: DateInterval) async -> Bool {
            guard !groups.isEmpty else { return true } // The group was disabled since.
            guard isCurrent(config), !Task.isCancelled else { return false }
            do {
                let payload = groups.contains(.sleep)
                    ? try await fetchMetricsWithCandidates(groups, since: interval.start, until: interval.end, configuration: config)
                    : try await health.fetchMetrics(groups: groups, since: interval.start, until: interval.end)
                guard isCurrent(config), !Task.isCancelled else { return false }
                if payload.hasUploadableContent {
                    _ = try await transport.uploadMetrics(payload, configuration: config, session: nil)
                }
                return true
            } catch {
                if Self.isPayloadTooLarge(error) { log.error("Metrics chunk from \(interval.start, privacy: .public) is still too large") }
                return false
            }
        }
        var days: [DateInterval] = [], sleep: [DateInterval] = []
        let other = config.metricGroups.subtracting([.sleep])
        let sleepGroups = config.metricGroups.intersection([.sleep])
        for day in chunks.days { if !(await retry(other, day)) { days.append(day) } }
        for interval in chunks.sleep { if !(await retry(sleepGroups, interval)) { sleep.append(interval) } }
        guard isCurrent(config), var updated = state else { return }
        let wasMarked = isOnlyOversizedFailure(updated)
        if days.isEmpty && sleep.isEmpty {
            updated.oversizedMetrics = nil
            if wasMarked { updated.metrics.failure = nil }
        } else {
            let attempt = chunks.attempt + 1
            updated.oversizedMetrics = .init(days: days, sleep: sleep, attempt: attempt,
                retryAt: clock().addingTimeInterval(min(24 * 3600, Self.rejectedRetryFloor * pow(2, Double(attempt)))))
            if wasMarked || updated.metrics.failure == nil { markOversized(&updated) }
        }
        _ = save(updated, config)
    }

    private func saveResyncProgress(_ config: SyncConfiguration, _ start: Date, _ revision: Int?,
                                    nextDay: Date, sleepUploadedThrough: Date?) -> Bool {
        guard var updated = state else { return false }
        // A newer request may have moved the resume point back; keep it.
        guard updated.fullResyncStart == start, updated.fullResyncRevision == revision else { return true }
        var progress = updated.fullResyncProgress.flatMap { $0.start == start ? $0 : nil }
            ?? .init(start: start, nextDay: start, sleepUploadedThrough: nil, request: nil, scannedBefore: nil)
        progress.nextDay = nextDay
        progress.sleepUploadedThrough = sleepUploadedThrough
        updated.fullResyncProgress = progress
        return save(updated, config)
    }

    private func sendFullResyncMetrics(_ config: SyncConfiguration, _ start: Date, _ end: Date, _ reason: SyncReason, _ revision: Int?) async -> ChannelResult {
        let calendar = Calendar.current
        let resume = state?.fullResyncProgress.flatMap { $0.start == start ? $0 : nil }
        let resumeFrom = max(start, resume?.nextDay ?? start)
        // Sleep is one chunk over the whole range. Record the time it was
        // actually read through (not the requested midnight), so a resume
        // days later uploads the nights after it.
        var sleepThrough = resume?.sleepUploadedThrough
        var days: [(Date, Date)] = []
        var cursor = start
        while cursor < end {
            let next = min(calendar.date(byAdding: .day, value: 1, to: cursor) ?? end, end)
            // Day boundaries stay anchored to `start`; skip days a previous
            // (expired) run already uploaded.
            if next > resumeFrom { days.append((cursor, next)) }
            cursor = next
        }
        let sleepSelected = config.metricGroups.contains(.sleep)
        let sleepNeeded = sleepSelected && (sleepThrough.map { $0 < end } ?? true)
        let other = config.metricGroups.subtracting([.sleep])
        let total = (other.isEmpty ? 0 : days.count) + (sleepNeeded ? 1 : 0)
        let session = SyncUploadSession(id: UUID().uuidString, total: total)
        var count = 0
        do {
            if sleepNeeded {
                let sleepSince = sleepThrough.map { max(start, $0.addingTimeInterval(-metricsOverlap)) } ?? start
                let sleep = try await fetchMetricsWithCandidates([.sleep], since: sleepSince, until: end, configuration: config)
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
                if let uploaded = try await uploadResyncChunk(sleep, config, session, "sleep") { count += uploaded }
                else { guard recordOversized(config, sleep: DateInterval(start: sleepSince, end: end)) else { return .deferred(stateFailureValue) } }
                sleepThrough = end
                guard saveResyncProgress(config, start, revision, nextDay: resumeFrom, sleepUploadedThrough: end) else { return .deferred(stateFailureValue) }
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
            }
            if !other.isEmpty { for (dayStart, dayEnd) in days {
                let metrics = try await health.fetchMetrics(groups: other, since: dayStart, until: dayEnd)
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
                if let uploaded = try await uploadResyncChunk(metrics, config, session, "\(dayStart)") { count += uploaded }
                else { guard recordOversized(config, day: DateInterval(start: dayStart, end: dayEnd)) else { return .deferred(stateFailureValue) } }
                // Record the receipt before honouring an expiry, so the next
                // run starts after this day.
                guard saveResyncProgress(config, start, revision, nextDay: dayEnd, sleepUploadedThrough: sleepThrough) else { return .deferred(stateFailureValue) }
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
            } }
            guard isCurrent(config), var updated = state else { return .deferred(configurationFailureValue) }
            // Replaying an interval older than the cursor must not move the
            // cursor back over data that was already accepted.
            let scannedBefore = updated.fullResyncProgress.flatMap { $0.start == start ? $0.scannedBefore : nil }
            // Even an empty full-resync payload is a strict server receipt: it
            // completes a session chunk and must be visible as accepted.
            clear(&updated.metrics, scanned: max(end, scannedBefore ?? end), count: count, accepted: total > 0)
            let firstRequiredHistoryDay = calendar.date(
                byAdding: .day,
                value: -(initialSleepHistoryDays - 1),
                to: calendar.startOfDay(for: clock())
            ) ?? start
            if sleepSelected,
               start <= firstRequiredHistoryDay,
               updated.oversizedMetrics?.sleep.isEmpty ?? true,
               updated.initialSleepHistoryState == .pending {
                updated.initialSleepHistoryState = .completed
            }
            if updated.fullResyncStart == start && updated.fullResyncRevision == revision {
                updated.fullResyncStart = nil; updated.fullResyncEnd = nil; updated.fullResyncRevision = nil; updated.fullResyncProgress = nil
            }
            markOversized(&updated)
            guard save(updated, config) else { return .deferred(stateFailureValue) }
            return .accepted(count)
        } catch { return await fail(.metrics, config, start, error) }
    }

    private func sendWorkouts(_ config: SyncConfiguration, _ cutoff: Date, _ reason: SyncReason) async -> ChannelResult {
        guard config.workoutsEnabled else { return .disabled }
        guard var current = state, current.fingerprint == config.accountScope else { return .deferred(configurationFailureValue) }
        if !reason.bypassesRetryDelay,
           let failure = current.workouts.failure,
           failure.code == .configuration || failure.code == .authorization || failure.code == .partialAck { return .deferred(failure) }
        if let retry = current.workouts.retryAt, retry > clock(), !reason.bypassesRetryDelay { return .deferred(current.workouts.failure ?? retryFailure) }
        let since = activeWorkoutsSince ?? workoutsSince(current, cutoff)
        current.workouts.pendingSince = earlier(current.workouts.pendingSince, since)
        guard save(current, config) else { return .deferred(stateFailureValue) }
        var cursor = Calendar.current.startOfDay(for: since), count = 0
        var acceptedAny = false
        while cursor < cutoff {
            let next = min(Calendar.current.date(byAdding: .day, value: 1, to: cursor) ?? cutoff, cutoff)
            do {
                let items = try await health.fetchWorkouts(since: cursor, until: next, includeHRTimeline: config.workoutHRTimeline)
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
                if !items.isEmpty {
                    _ = try await transport.uploadWorkouts(WorkoutsPayload(items: items), configuration: config)
                    count += items.count
                    acceptedAny = true
                }
                guard isCurrent(config), !Task.isCancelled else { return .deferred(Task.isCancelled ? cancelledFailure : configurationAccessFailure) }
                var updated = state!
                clear(&updated.workouts, scanned: next, count: count, accepted: !items.isEmpty)
                // The receipt timestamp records delivery, not the cursor. Keep
                // the next unsent boundary durable until every historical day
                // has been scanned, so a relaunch cannot skip the tail.
                updated.workouts.pendingSince = next < cutoff ? next : nil
                if acceptedAny { updated.workouts.lastAttemptStatus = .accepted }
                guard save(updated, config) else { return .deferred(stateFailureValue) }
            } catch { return await fail(.workouts, config, cursor, error) }
            cursor = next
        }
        return count == 0 ? .noData : .accepted(count)
    }

    private func clear(_ channel: inout ChannelSyncState, scanned: Date, count: Int, accepted: Bool) {
        channel.scannedThrough = scanned; channel.pendingSince = nil; channel.retryAttempt = 0; channel.retryAt = nil; channel.failure = nil
        channel.lastAttemptStatus = accepted ? .accepted : .noData
        if accepted { channel.acceptedAt = clock(); channel.acceptedCount = count }
    }

    private func fail(_ channel: Channel, _ config: SyncConfiguration, _ since: Date, _ error: Error) async -> ChannelResult {
        guard var updated = state, isCurrent(config) else { return .deferred(configurationAccessFailure) }
        var value = channel == .metrics ? updated.metrics : updated.workouts
        let valueFailure = failure(error)
        value.pendingSince = earlier(value.pendingSince, since); value.failure = valueFailure
        if valueFailure.code == .transport {
            value.retryAttempt += 1; value.retryAt = retryDate(value.retryAttempt, error)
        } else if valueFailure.code == .rejectedAck {
            // A non-JSON 2xx (captive portal, CDN page) or a 4xx during a deploy
            // must not stop background sync until a manual tap. Retry slowly.
            value.retryAttempt += 1
            value.retryAt = max(retryDate(value.retryAttempt, error), clock().addingTimeInterval(Self.rejectedRetryFloor))
        } else { value.retryAt = nil }
        value.lastAttemptStatus = value.retryAt == nil ? .error : .retryPending
        if channel == .metrics { updated.metrics = value } else { updated.workouts = value }
        guard save(updated, config) else { return .deferred(stateFailureValue) }
        return .deferred(valueFailure)
    }

    private func failBoth(_ config: SyncConfiguration, _ cutoff: Date, _ error: Error) async -> SyncOutcome {
        _ = await fail(.metrics, config, metricsSince(state ?? .empty(fingerprint: config.accountScope), cutoff), error)
        _ = await fail(.workouts, config, workoutsSince(state ?? .empty(fingerprint: config.accountScope), cutoff), error)
        let value = failure(error)
        return value.code == .locked ? .locked : .deferred(value)
    }

    private func finish(_ metrics: ChannelResult, _ workouts: ChannelResult, _ config: SyncConfiguration) -> SyncOutcome {
        let metricCount = count(metrics), workoutCount = count(workouts)
        let firstFailure = [metrics, workouts].compactMap { if case .deferred(let f) = $0 { return f }; return nil }.first
        let result: SyncOutcome
        if let firstFailure { result = metricCount + workoutCount > 0 ? .partial(accepted: metricCount + workoutCount, failed: firstFailure) : .deferred(firstFailure) }
        else if case .accepted = metrics { result = .accepted(points: metricCount, workouts: workoutCount) }
        else if case .accepted = workouts { result = .accepted(points: metricCount, workouts: workoutCount) }
        else if case .disabled = metrics, case .disabled = workouts { result = .disabled }
        else { result = .acceptedNoData }
        record(result, config)
        if productionComposition {
            if isCurrent(config) { WidgetRefresh.setUpload(config, appSentAt: state?.metrics.acceptedAt) }
            WidgetRefresh.afterSync(result)
        }
        return result
    }

    /// UI tests only: a sync as the screens see it, without HealthKit or a request.
    func acceptFixtureSync(at date: Date) {
        guard PostSyncFixture.enabled else { return }
        lastSync = date
    }

    private func count(_ result: ChannelResult) -> Int { if case .accepted(let n) = result { return n }; return 0 }

    private func record(_ result: SyncOutcome, _ config: SyncConfiguration) {
        guard isCurrent(config), state?.fingerprint == config.accountScope else { return }
        let date = clock()
        switch result {
        case .accepted(let p, let w): lastSync = date; lastPointCount = p + w; lastError = nil; recordHistory(.init(date: date, points: p + w, success: true, error: nil)); notify(p + w)
        case .acceptedNoData: lastError = nil; recordHistory(.init(date: date, points: 0, success: true, error: nil))
        case .partial(_, let f), .deferred(let f): lastError = f.message; recordHistory(.init(date: date, points: 0, success: false, error: f.message))
        default: break
        }
        if let state {
            publish(config, state)
        }
    }

    private func scheduleFollowUp(_ config: SyncConfiguration) throws {
        guard var updated = state, updated.fingerprint == config.accountScope else { throw SyncTransportError.configuration }
        updated.requestedGeneration += 1
        updated.followUpMetricsSince = earlier(updated.followUpMetricsSince, earlier(activeMetricsSince, updated.metrics.pendingSince))
        updated.followUpWorkoutsSince = earlier(updated.followUpWorkoutsSince, earlier(activeWorkoutsSince, updated.workouts.pendingSince))
        try stateStore.save(updated); state = updated
    }

    private func loadState(_ config: SyncConfiguration) throws -> SyncPersistedState {
        var loaded = try stateStore.load(fingerprint: config.accountScope)
        if loaded.initialSleepHistoryState == nil {
            let hasExistingCheckpoint = loaded.metrics.acceptedAt != nil ||
                loaded.metrics.scannedThrough != nil ||
                loaded.fullResyncStart != nil ||
                loaded.fullResyncEnd != nil
            loaded.initialSleepHistoryState = hasExistingCheckpoint ? .notRequired : .pending
        }
        if loaded.credential != config.fingerprint {
            // A new key of the same profile: the refusal was about the old key
            // and must not keep holding automatic syncs back.
            if loaded.credential != nil {
                for channel in [\SyncPersistedState.metrics, \.workouts]
                where [.configuration, .authorization].contains(loaded[keyPath: channel].failure?.code) {
                    loaded[keyPath: channel].failure = nil
                    loaded[keyPath: channel].lastAttemptStatus = nil
                    lastError = nil // History keeps the failed attempt.
                }
            }
            loaded.credential = config.fingerprint
        }
        // `load` deliberately returns a fresh state for a different account;
        // persist it immediately so A → B → A cannot revive A's pending work.
        try stateStore.save(loaded)
        let now = clock()
        // View only pauses every group without changing which ones are chosen.
        let oldGroups = config.viewerOnly ? config.metricGroups : loaded.enabledMetricGroups ?? []
        let disabledGroups = oldGroups.subtracting(config.metricGroups)
        if !disabledGroups.isEmpty {
            // A shared metrics cursor keeps moving while another group is
            // enabled. Preserve this group's last known cursor even when no
            // resync/failure is pending, otherwise re-enabling it would only
            // fetch the generic three-day fallback and skip older samples.
            let checkpoint = metricsCheckpoint(loaded)
            let heldSince = earlier(earlier(loaded.fullResyncStart, loaded.metrics.pendingSince), checkpoint)
            if let heldSince {
                var deferred = loaded.deferredMetricGroupSince ?? [:]
                for group in disabledGroups { deferred[group.rawValue] = earlier(deferred[group.rawValue], heldSince) }
                loaded.deferredMetricGroupSince = deferred
            }
        }
        let enabledGroups = config.metricGroups.subtracting(oldGroups)
        if !enabledGroups.isEmpty {
            var deferred = loaded.deferredMetricGroupSince ?? [:]
            var restored: Date?
            for group in enabledGroups {
                restored = earlier(restored, deferred.removeValue(forKey: group.rawValue))
            }
            if let restored {
                loaded.fullResyncStart = earlier(earlier(loaded.fullResyncStart, restored), loaded.metrics.pendingSince)
                loaded.fullResyncEnd = now
                loaded.fullResyncRevision = (loaded.fullResyncRevision ?? 0) + 1
                // The re-enabled group has not been uploaded for any day yet.
                loaded.fullResyncProgress = nil
            } else {
                let backfill = now.addingTimeInterval(-3 * 86400)
                loaded.metrics.pendingSince = earlier(loaded.metrics.pendingSince, backfill)
                // An interrupted resync would otherwise resume past the new
                // group's backfill and then clear it. Redo those days.
                if var progress = loaded.fullResyncProgress {
                    progress.nextDay = min(progress.nextDay, backfill)
                    if enabledGroups.contains(.sleep) {
                        progress.sleepUploadedThrough = progress.sleepUploadedThrough.map { min($0, backfill) }
                    }
                    progress.scannedBefore = nil
                    loaded.fullResyncProgress = progress
                }
            }
            loaded.deferredMetricGroupSince = deferred.isEmpty ? nil : deferred
        }
        if !config.viewerOnly, (loaded.workoutsEnabled == false && config.workoutsEnabled) ||
            (loaded.workoutHRTimeline == false && config.workoutHRTimeline) {
            loaded.workouts.pendingSince = earlier(loaded.workouts.pendingSince, now.addingTimeInterval(-7 * 86400))
        }
        if loaded.backfilledTypes == nil {
            // Types synced by the previous release must not be fetched again.
            loaded.backfilledTypes = HealthKitBackfill.preexistingKeys
        }
        if !config.viewerOnly {
            loaded.enabledMetricGroups = config.metricGroups
            loaded.workoutsEnabled = config.workoutsEnabled
            loaded.workoutHRTimeline = config.workoutHRTimeline
        }
        try stateStore.save(loaded)
        if !defaults.bool(forKey: migrationKey), let old = defaults.object(forKey: legacyDateKey) as? Date {
            loaded.metrics.acceptedAt = old; loaded.metrics.scannedThrough = old
            loaded.historyPrompt = nil // An account synced before this install's state existed.
            try stateStore.save(loaded); defaults.set(true, forKey: migrationKey)
        }
        return loaded
    }

    private func save(_ updated: SyncPersistedState, _ config: SyncConfiguration) -> Bool {
        guard updated.fingerprint == config.accountScope, isCurrent(config) else { return false }
        do { try stateStore.save(updated); transientPersistenceFailure = nil; state = updated; publish(config, updated); return true }
        catch { setStateFailure(); return false }
    }

    /// The device id only matters to push: learning it must not cancel a sync.
    private func isCurrent(_ config: SyncConfiguration) -> Bool {
        guard var current = try? configuration.snapshot() else { return false }
        current.deviceID = config.deviceID
        return current == config
    }
    /// acceptedAt is a receipt (wall-clock) time. After a delayed replay of an
    /// old interval it is newer than the data actually scanned, so only
    /// scannedThrough may advance the data cursor.
    private func metricsCheckpoint(_ state: SyncPersistedState) -> Date? {
        state.metrics.scannedThrough ?? state.metrics.acceptedAt
    }
    private func metricsSince(_ state: SyncPersistedState, _ cutoff: Date) -> Date {
        let checkpoint = metricsCheckpoint(state)
        let pending = earlier(state.followUpMetricsSince, state.metrics.pendingSince)
        return min(pending ?? checkpoint ?? cutoff.addingTimeInterval(-3 * 86400), cutoff.addingTimeInterval(-metricsOverlap))
    }
    private func workoutsSince(_ state: SyncPersistedState, _ cutoff: Date) -> Date {
        // acceptedAt is a receipt time and can be newer than an unfinished
        // historical cursor. Only scannedThrough advances fetch progression.
        let checkpoint = state.workouts.scannedThrough ?? state.workouts.acceptedAt
        let pending = earlier(state.followUpWorkoutsSince, state.workouts.pendingSince)
        return min(pending ?? checkpoint ?? cutoff.addingTimeInterval(-7 * 86400), cutoff.addingTimeInterval(-metricsOverlap))
    }
    private func retryDate(_ attempt: Int, _ error: Error) -> Date { if case SyncTransportError.http(_, let date) = error, let date { return date }; return clock().addingTimeInterval(min(21600, pow(2, Double(max(0, attempt - 1))) * 60)) }

    private func failure(_ error: Error) -> SyncFailure {
        if let keyError = error as? APIKeyError {
            return keyError == .locked
                ? .init(.locked, .apiKeyUnavailable)
                : .init(.credentialsUnavailable, .apiKeyUnavailable)
        }
        if let error = error as? SyncTransportError { switch error {
        case .configuration: return configurationFailureValue
        case .invalidAcknowledgement: return .init(.rejectedAck, .noAcknowledgement)
        case .partialAcknowledgement: return .init(.partialAck, .partialWorkoutUpload)
        case .cancelled: return cancelledFailure
        case .redirected, .unauthorized: return .init(.authorization, .authenticationRejected)
        case .http(let code, _):
            let transient = code == 408 || code == 429 || code >= 500
            return .init(transient ? .transport : .rejectedAck, .httpStatus(code))
        case .network: return .init(.transport, .network)
        } }
        if let error = error as? HKError { return error.code == .errorDatabaseInaccessible ? .init(.locked, .deviceLocked) : .init(.healthData, .healthUnavailable) }
        if error is CancellationError { return cancelledFailure }
        return .init(.healthData, .healthSyncFailed)
    }

    private var configurationAccessFailure: SyncFailure {
        do { _ = try configuration.snapshot() }
        catch let error as APIKeyError { return failure(error) }
        catch { }
        return configurationFailureValue
    }

    private func configurationFailure() -> SyncOutcome {
        let value = configurationAccessFailure
        lastError = value.message
        if value.code == .locked || value.code == .credentialsUnavailable {
            // Leave durable account state untouched and never reuse cached credentials.
            let channel = SyncChannelSnapshot(status: .error, lastAcceptedAt: nil, pendingSince: nil,
                                              retryAt: nil, acceptedCount: 0, failure: value)
            uiState = Self.ui(metrics: channel, workouts: channel, configured: true, syncing: isSyncing)
            if productionComposition { BackgroundSyncDiagnostics.shared.record(.credentialsUnavailable) }
        }
        return value.code == .locked ? .locked : .deferred(value)
    }
    private func stateFailureOutcome() -> SyncOutcome { setStateFailure(); return .deferred(stateFailureValue) }
    private func setStateFailure() {
        lastError = stateFailureValue.message
        transientPersistenceFailure = stateFailureValue
        let metrics = SyncChannelSnapshot(status: .error, lastAcceptedAt: uiState.metrics.lastAcceptedAt,
                                          pendingSince: uiState.metrics.pendingSince,
                                          retryAt: nil, acceptedCount: uiState.metrics.acceptedCount,
                                          failure: stateFailureValue)
        let workouts = SyncChannelSnapshot(status: .error, lastAcceptedAt: uiState.workouts.lastAcceptedAt,
                                           pendingSince: uiState.workouts.pendingSince,
                                           retryAt: nil, acceptedCount: uiState.workouts.acceptedCount,
                                           failure: stateFailureValue)
        uiState = Self.ui(metrics: metrics, workouts: workouts, configured: true, syncing: false)
    }
    private var configurationFailureValue: SyncFailure { .init(.configuration, .configurationMissing) }
    private var stateFailureValue: SyncFailure { .init(.statePersistence, .stateNotSaved) }
    private var cancelledFailure: SyncFailure { .init(.cancelled, .cancelled) }
    private var retryFailure: SyncFailure { .init(.transport, .retryScheduled) }
    private func cancelled(_ config: SyncConfiguration) async -> SyncOutcome {
        if var state, isCurrent(config) {
            // Keep a more specific failure: an expiry must not lift a block or
            // a retry delay that the server's answer established.
            if state.metrics.failure == nil || state.metrics.failure?.code == .cancelled { state.metrics.failure = cancelledFailure }
            if state.workouts.failure == nil || state.workouts.failure?.code == .cancelled { state.workouts.failure = cancelledFailure }
            _ = save(state, config)
        }
        return .cancelled
    }

    private func publish(_ config: SyncConfiguration, _ state: SyncPersistedState) {
        if let failure = transientPersistenceFailure {
            let metrics = SyncChannelSnapshot(status: .error, lastAcceptedAt: state.metrics.acceptedAt, pendingSince: state.metrics.pendingSince, retryAt: nil, acceptedCount: state.metrics.acceptedCount, failure: failure)
            let workouts = SyncChannelSnapshot(status: .error, lastAcceptedAt: state.workouts.acceptedAt, pendingSince: state.workouts.pendingSince, retryAt: nil, acceptedCount: state.workouts.acceptedCount, failure: failure)
            uiState = Self.ui(metrics: metrics, workouts: workouts, configured: true, syncing: false)
            return
        }
        let metrics = snapshot(state.metrics, config.metricGroups.isEmpty ? .disabled : (isSyncing ? .sending : channelStatus(state.metrics)))
        let workouts = snapshot(state.workouts, !config.workoutsEnabled ? .disabled : (isSyncing ? .sending : channelStatus(state.workouts)))
        uiState = Self.ui(metrics: metrics, workouts: workouts, configured: true, syncing: isSyncing)
    }
    private func channelStatus(_ value: ChannelSyncState) -> SyncStatus { if value.retryAt != nil { return .retryPending }; if value.failure != nil { return .error }; return value.lastAttemptStatus ?? (value.acceptedAt == nil ? .noData : .accepted) }
    private func snapshot(_ value: ChannelSyncState, _ status: SyncStatus) -> SyncChannelSnapshot { .init(status: status, lastAcceptedAt: value.acceptedAt, pendingSince: value.pendingSince, retryAt: value.retryAt, acceptedCount: value.acceptedCount, failure: value.failure) }
    private static func ui(metrics: SyncChannelSnapshot, workouts: SyncChannelSnapshot, configured: Bool, syncing: Bool) -> SyncUIState {
        let hasError = metrics.status == .error || workouts.status == .error || metrics.status == .retryPending || workouts.status == .retryPending
        let hasAccepted = metrics.status == .accepted || workouts.status == .accepted
        let status: SyncStatus = !configured ? .notConfigured : syncing ? .sending : (hasError && hasAccepted ? .partial : (hasError ? (metrics.status == .retryPending || workouts.status == .retryPending ? .retryPending : .error) : (metrics.status == .disabled && workouts.status == .disabled ? .disabled : (hasAccepted ? .accepted : .noData))))
        let needsConfig = metrics.failure?.code == .configuration || workouts.failure?.code == .configuration || metrics.failure?.code == .authorization || workouts.failure?.code == .authorization
        let hasRetry = metrics.status == .retryPending || workouts.status == .retryPending
        let action: SyncPrimaryAction = !configured || needsConfig ? .configure : (hasRetry ? .retry : .sync)
        return .init(status: status, metrics: metrics, workouts: workouts, primaryAction: action, canSync: configured && !syncing)
    }
    private static var fixtureState: SyncUIState? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--ui-test-mode"), let status = SyncRuntime.uiFixture else { return nil }
        let acceptedAt = Date().addingTimeInterval(-600)
        let pendingSince = Date().addingTimeInterval(-300)
        let retryAt = Date().addingTimeInterval(600)
        let retryFailure = SyncFailure(.transport, .network)

        switch status {
        case .notConfigured:
            return .init(status: .notConfigured, metrics: .idle, workouts: .idle,
                         primaryAction: .configure, canSync: false)
        case .noData:
            let channel = SyncChannelSnapshot(status: .noData, lastAcceptedAt: nil,
                                              pendingSince: nil, retryAt: nil,
                                              acceptedCount: 0, failure: nil)
            return .init(status: .noData, metrics: channel, workouts: channel,
                         primaryAction: .sync, canSync: true)
        case .accepted:
            let metrics = SyncChannelSnapshot(status: .accepted, lastAcceptedAt: acceptedAt,
                                              pendingSince: nil, retryAt: nil,
                                              acceptedCount: 42, failure: nil)
            let workouts = SyncChannelSnapshot(status: .accepted, lastAcceptedAt: acceptedAt,
                                               pendingSince: nil, retryAt: nil,
                                               acceptedCount: 2, failure: nil)
            return .init(status: .accepted, metrics: metrics, workouts: workouts,
                         primaryAction: .sync, canSync: true)
        case .partial:
            let metrics = SyncChannelSnapshot(status: .accepted, lastAcceptedAt: acceptedAt,
                                              pendingSince: nil, retryAt: nil,
                                              acceptedCount: 42, failure: nil)
            let workouts = SyncChannelSnapshot(status: .retryPending, lastAcceptedAt: nil,
                                               pendingSince: pendingSince, retryAt: retryAt,
                                               acceptedCount: 0, failure: retryFailure)
            return .init(status: .partial, metrics: metrics, workouts: workouts,
                         primaryAction: .retry, canSync: true)
        case .retryPending:
            let channel = SyncChannelSnapshot(status: .retryPending, lastAcceptedAt: nil,
                                              pendingSince: pendingSince, retryAt: retryAt,
                                              acceptedCount: 0, failure: retryFailure)
            return .init(status: .retryPending, metrics: channel, workouts: channel,
                         primaryAction: .retry, canSync: true)
        case .sending, .error, .disabled:
            return nil
        }
    }
    private func recordHistory(_ entry: SyncEntry) {
        guard let config = try? configuration.snapshot(), state?.fingerprint == config.accountScope else { return }
        let returned = historyStore.append(entry)
        var accounts = defaults.dictionary(forKey: "health-sync.history-accounts.v1") as? [String: String] ?? [:]
        accounts[entry.id.uuidString] = config.accountScope
        let retained = Set(returned.map { $0.id.uuidString })
        accounts = accounts.filter { retained.contains($0.key) }
        defaults.set(accounts, forKey: "health-sync.history-accounts.v1")
        history = returned.filter { accounts[$0.id.uuidString] == config.accountScope }
        legacyHistory = returned.filter { accounts[$0.id.uuidString] == nil }
    }
    private func loadVisibleHistory(_ fingerprint: String) -> [SyncEntry] {
        let accounts = defaults.dictionary(forKey: "health-sync.history-accounts.v1") as? [String: String] ?? [:]
        return historyStore.loadHistory().filter { accounts[$0.id.uuidString] == fingerprint }
    }
    private func loadLegacyHistory() -> [SyncEntry] {
        let accounts = defaults.dictionary(forKey: "health-sync.history-accounts.v1") as? [String: String] ?? [:]
        return historyStore.loadHistory().filter { accounts[$0.id.uuidString] == nil }
    }
    private func clearVisibleAccountState() {
        history = []; legacyHistory = []; lastError = nil; lastSync = nil; lastPointCount = 0; historyScope = nil; transientPersistenceFailure = nil
    }
    private func notify(_ count: Int) { guard defaults.bool(forKey: "notifyOnSync") else { return }; if let localNotificationHook { localNotificationHook(count); return }; guard !SyncRuntime.isTestMode else { return }; let content = UNMutableNotificationContent(); content.title = String(localized: "Health Sync"); content.body = String(localized: "Synced \(count) data points"); content.sound = .default; UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content: content, trigger: nil)) }
}

// MARK: - Deep history (plan §3.2–3.3)

/// The result of sending one history chunk.
enum HistoryStep: Sendable {
    /// Points sent, and wake dates the server's sleep package did not store.
    /// `posted`: a request was sent (false for an empty chunk).
    case accepted(Int, notStored: [String], posted: Bool = true)
    /// The server acknowledged a history chunk without the history marker.
    case unsupported
    case tooLarge
    case failed(SyncFailure)
    /// The account or configuration changed; drop the step.
    case stale
}

extension SyncEngine {
    var historyJob: HistoryJobState? { state?.historyJob }

    /// The one-time "upload history from HealthKit?" prompt for this account.
    var showsHistoryPrompt: Bool { HistoryPromptPolicy.shouldShow(state) }

    /// Remembers the dismissal for the current account.
    func dismissHistoryPrompt() {
        guard let config = try? configuration.snapshot(), var current = historyState(config),
              current.historyPrompt == .eligible else { return }
        current.historyPrompt = .dismissed
        _ = save(current, config)
    }

    /// Plans a new deep history run and starts it in the foreground.
    func startHistoryUpload(depth: HistoryDepth) async {
        if productionComposition && SyncRuntime.isTestMode { return }
        // Reserve ownership synchronously, before the first suspension.
        guard historyTask == nil, !isStartingHistory, let config = try? configuration.snapshot(),
              !config.viewerOnly else { return }
        isStartingHistory = true
        let token = UUID()
        pendingHistoryStart = token
        let job: HistoryJobState
        do {
            // Read access first, as regular sync does: without it HealthKit
            // returns no samples instead of an error.
            try await health.requestAuthorization()
            // Discovery reads samples: not after a stop or a switch to view only.
            guard pendingHistoryStart == token, isCurrent(config) else {
                isStartingHistory = false
                pendingHistoryStart = nil
                return
            }
            job = try await makeHistoryJob(depth: depth, config: config)
        } catch {
            // A failed discovery must not start a shorter run silently.
            isStartingHistory = false
            pendingHistoryStart = nil
            historyFailure = (error as? HistoryDiscoveryError).map { _ in Self.historyNoDataFailure } ?? failure(error)
            return
        }
        // Backgrounded meanwhile: drop this Start; nothing was saved.
        guard pendingHistoryStart == token, isCurrent(config), var current = historyState(config) else {
            isStartingHistory = false
            pendingHistoryStart = nil
            return
        }
        pendingHistoryStart = nil
        historyInFlight.delete()
        current.historyJob = job
        historyFailure = nil
        guard save(current, config) else { isStartingHistory = false; return }
        await resumeHistoryUpload(owningStart: true)
    }

    /// Continues a paused or interrupted run from its saved queue.
    func resumeHistoryUpload() async { await resumeHistoryUpload(owningStart: false) }

    /// `owningStart`: called by the Start that holds the reservation, which
    /// is released once this run owns the history task.
    private func resumeHistoryUpload(owningStart: Bool) async {
        defer { if owningStart { isStartingHistory = false } }
        if productionComposition && SyncRuntime.isTestMode { return }
        guard owningStart || !isStartingHistory else { return }
        guard historyTask == nil, let config = try? configuration.snapshot(), !config.viewerOnly,
              historyState(config)?.historyJob.map({ !$0.isFinished }) == true else { return }
        if !owningStart {
            // Chunk reads need read access too (a resume after a relaunch).
            do { try await health.requestAuthorization() } catch { historyFailure = failure(error); return }
            guard historyTask == nil, !isStartingHistory, isCurrent(config) else { return }
        }
        guard var current = historyState(config), var job = current.historyJob, !job.isFinished else { return }
        if job.status != .running {
            job.status = .running
            current.historyJob = job
            guard save(current, config) else { return }
        }
        historyFailure = nil
        isUploadingHistory = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runHistory(config)
        }
        historyTask = task
        if owningStart { isStartingHistory = false }
        await task.value
        historyTask = nil
        isUploadingHistory = false
    }

    /// Stops after the chunk in flight is cancelled; it is resent with the
    /// same number on resume.
    func pauseHistoryUpload() {
        // A Start still discovering samples is dropped (D8: foreground only).
        pendingHistoryStart = nil
        if let historyTask {
            historyTask.cancel()
            return
        }
        setHistoryStatus(.paused, onlyIf: .running)
    }

    func cancelHistoryUpload() {
        historyTask?.cancel()
        pendingHistoryStart = nil
        // Durably cancel first: the replay file may be the only copy of a
        // request whose ACK was lost. If the save fails, keep it.
        guard setHistoryStatus(.cancelled, onlyIf: nil) else {
            historyFailure = stateFailureValue
            return
        }
        historyInFlight.delete()
    }

    /// Diagnostics export for a dry run on a database copy (§3.7): writes the
    /// exact requests a run of this depth would send, workouts included,
    /// without sending them. The API key is never written. Returns the files.
    /// The export runs in the foreground only: it keeps the screen on,
    /// publishes `exportProgress`, and stops on Cancel or backgrounding. The
    /// result is ONE zip in `directory` (request pairs plus `manifest.json`);
    /// a stopped or failed export deletes the directory.
    func exportHistoryRequests(depth: HistoryDepth, to directory: URL) async throws -> [URL] {
        guard exportProgress?.isRunning != true else { throw HistoryExportStop.user }
        guard let exporter = transport as? SyncRequestExporting,
              let config = try? configuration.snapshot(), !config.viewerOnly else { throw SyncTransportError.configuration }
        exportStop = nil
        exportProgress = HistoryExportProgress(phase: .requestingAccess)
        screenAwake.begin()
        defer { screenAwake.end() }
        do {
            try await health.requestAuthorization()
            try checkExportStop()
            exportProgress?.phase = .discovering
            let archive = try await writeHistoryExport(depth: depth, config: config, exporter: exporter, to: directory)
            exportProgress?.phase = .finished
            return [archive]
        } catch {
            // A stopped or failed export leaves no partial health data behind.
            try? FileManager.default.removeItem(at: directory)
            if let stop = exportStop {
                exportStop = nil
                exportProgress?.phase = stop == .background ? .interrupted : .cancelled
                throw stop
            }
            exportProgress?.phase = .failed
            throw error
        }
    }

    /// Stops a running export at its next step and deletes its directory.
    func cancelHistoryExport(_ reason: HistoryExportStop = .user) {
        guard exportProgress?.isRunning == true, exportStop == nil else { return }
        exportStop = reason
        Task { await health.cancelActiveQueries() }
    }

    private func checkExportStop() throws {
        if let exportStop { throw exportStop }
        try Task.checkCancellation()
    }

    private func writeHistoryExport(depth: HistoryDepth, config: SyncConfiguration,
                                    exporter: SyncRequestExporting, to directory: URL) async throws -> URL {
        // The export walks the same queue as the runner, with the same
        // planner: an oversized request is split before it is written, an
        // empty chunk writes nothing, and every request carries the session
        // total the runner would send at that point.
        var job = try await makeHistoryJob(depth: depth, config: config)
        try checkExportStop()
        let calendar = job.calendar(fallback: currentTimeZone())
        let plannedChunks = job.queue.count
        exportProgress?.planned = plannedChunks
        exportProgress?.timeZoneID = calendar.timeZone.identifier
        let created = clock()
        let writer = try ZipArchiveWriter(url: HistoryExportWriter.archiveURL(in: directory, date: created), date: created)
        var counts = HistoryExportManifest.Counts()
        var splitNumbers: Set<Int> = []
        var pieceIndex: [Int: Int] = [:]
        var splits = 0
        while let chunk = job.queue.first {
            try checkExportStop()
            exportProgress?.phase = .reading(chunk.channel, chunk.start)
            let prepared = try await prepareHistoryRequest(chunk, job: job, config, wire: exporter, calendar: calendar)
            try checkExportStop()
            switch prepared {
            case .empty:
                HistoryPlanner.advance(&job, .accepted(points: 0, posted: false), calendar: calendar)
            case .tooLarge:
                splitNumbers.insert(chunk.number)
                if HistoryPlanner.split(chunk, calendar: calendar) != nil { splits += 1 }
                HistoryPlanner.advance(&job, .tooLarge, calendar: calendar)
            case .request(let request, let count):
                let label = switch chunk.channel { case .sleep: "sleep"; case .metrics: "metrics"; case .workouts: "workouts" }
                // Pieces of a split chunk keep its number and sort after it.
                var name = String(format: "%04d", chunk.number)
                if splitNumbers.contains(chunk.number) {
                    let index = (pieceIndex[chunk.number] ?? 0) + 1
                    pieceIndex[chunk.number] = index
                    name += String(format: "-%03d", index)
                }
                // Streamed into the archive right away: memory holds one body.
                for entry in try HistoryExportWriter.entries("\(name)-\(label)", request) {
                    try writer.add(entry.name, entry.data)
                }
                switch chunk.channel {
                case .sleep: counts.sleep += 1
                case .metrics: counts.metrics += 1
                case .workouts: counts.workouts += 1
                }
                exportProgress?.written += 1
                HistoryPlanner.advance(&job, .accepted(points: count), calendar: calendar)
            }
            exportProgress?.done += 1
            let done = exportProgress?.done ?? 0
            exportProgress?.planned = done + job.queue.count
            exportProgress?.bytes = Int64(writer.bytesWritten)
        }
        // Debug: which sleep sources HealthKit returns for the window.
        let sleepSources = HistoryUploadPolicy.scope(for: config).sleep
            ? try await health.sleepSourceCensus(since: job.start, until: job.end, timeZone: calendar.timeZone)
            : nil
        try checkExportStop()
        let info = Bundle.main.infoDictionary ?? [:]
        let manifest = HistoryExportManifest(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            timeZone: calendar.timeZone.identifier, depth: depth.rawValue,
            plannedChunks: plannedChunks, requests: counts,
            createdAt: ISO8601DateFormatter().string(from: created),
            sessionTotal: job.sessionTotal, splits: splits,
            tooLarge: job.oversized.isEmpty ? nil : job.incompleteDates,
            sleepSources: sleepSources)
        try writer.add("manifest.json", try manifest.encoded())
        try writer.finish()
        exportProgress?.bytes = Int64(writer.bytesWritten)
        return writer.url
    }

    /// Asks for HealthKit read access from the screen that opens Diagnostics
    /// (not from inside the sheet), so the system prompt has a presenter.
    func prepareHealthAccessIfNeeded() async {
        if productionComposition && SyncRuntime.isTestMode { return }
        guard !configuration.viewerOnly else { return }
        // View only may be turned on while the status is being read.
        guard await health.authorizationRequestNeeded(), !configuration.viewerOnly else { return }
        try? await health.requestAuthorization()
    }

    private func makeHistoryJob(depth: HistoryDepth, config: SyncConfiguration) async throws -> HistoryJobState {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = currentTimeZone()
        // Owned wake dates end yesterday; recent nights belong to regular sync.
        let end = calendar.startOfDay(for: clock())
        let scope = HistoryUploadPolicy.scope(for: config)
        var earliest: Date?
        if depth == .all {
            earliest = try await health.earliestSampleDate(scope: scope)
            // No readable sample at all (no data, or no read access, which
            // HealthKit does not reveal): never report an empty run as uploaded.
            if earliest == nil { throw HistoryDiscoveryError.noReadableSamples }
        }
        let start = HistoryPlanner.start(depth: depth, end: end, earliestSample: earliest, calendar: calendar)
        return HistoryPlanner.job(depth: depth, start: start, end: end, scope: scope, calendar: calendar)
    }

    private func historyState(_ config: SyncConfiguration) -> SyncPersistedState? {
        if let state, state.fingerprint == config.accountScope { return state }
        guard let loaded = try? loadState(config) else { return nil }
        state = loaded
        return loaded
    }

    /// False only when the new status could not be saved.
    @discardableResult
    private func setHistoryStatus(_ status: HistoryJobState.Status, onlyIf required: HistoryJobState.Status?) -> Bool {
        guard let config = try? configuration.snapshot(), var current = historyState(config),
              var job = current.historyJob, !job.isFinished else { return true }
        if let required, job.status != required { return true }
        job.status = status
        current.historyJob = job
        return save(current, config)
    }

    private func runHistory(_ config: SyncConfiguration) async {
        while !Task.isCancelled {
            // A regular sync gets its turn between chunks (D8), including one
            // that is still waiting for the chunk that just finished.
            if regularSyncReservations > 0 || task != nil {
                await waitForRegularTurn()
                continue
            }
            guard isCurrent(config), let job = state?.historyJob, job.status == .running else { return }
            let calendar = job.calendar(fallback: currentTimeZone())
            guard let head = job.queue.first else {
                // Nothing left (e.g. a job saved empty): finish it explicitly.
                if var current = state, var finished = current.historyJob {
                    HistoryPlanner.finishIfDone(&finished)
                    current.historyJob = finished
                    _ = save(current, config)
                }
                return
            }
            let chunkTask = Task { @MainActor [weak self] () -> HistoryStep in
                guard let self else { return .stale }
                return await self.sendHistoryChunk(head, job: job, config, calendar: calendar)
            }
            historyChunkTask = chunkTask
            let step = await withTaskCancellationHandler {
                await chunkTask.value
            } onCancel: {
                chunkTask.cancel()
            }
            historyChunkTask = nil
            guard var current = state, var updated = current.historyJob, updated.id == job.id,
                  updated.status == .running, updated.queue.first == head else { return }
            switch step {
            case .stale:
                return
            case .failed(let failure):
                updated.status = .paused
                current.historyJob = updated
                if failure.code != .cancelled { historyFailure = failure }
                _ = save(current, config)
                return
            case .unsupported:
                updated.status = .serverUnsupported
                current.historyJob = updated
                if save(current, config) { discardSentRequest(job: job, head: head) }
                return
            case .accepted(let points, let notStored, let posted):
                HistoryPlanner.advance(&updated, .accepted(points: points, notStored: notStored, posted: posted),
                                       calendar: calendar)
            case .tooLarge:
                HistoryPlanner.advance(&updated, .tooLarge, calendar: calendar)
            }
            current.historyJob = updated
            // Checkpoint first, then drop the replay file. If the checkpoint
            // fails, the file stays and the next resume resends its bytes.
            guard save(current, config) else { return }
            discardSentRequest(job: job, head: head)
        }
        setHistoryStatus(.paused, onlyIf: .running)
    }

    /// Fetches one chunk strictly from its saved descriptor and uploads it.
    /// History chunks never call `record`, so they never post the local
    /// "Synced N data points" notification or a sync-history row. A history
    /// chunk's encoded request is saved before it is sent; until it is
    /// acknowledged, every retry resends exactly those bytes.
    fileprivate func sendHistoryChunk(_ chunk: HistoryChunk, job: HistoryJobState,
                                      _ config: SyncConfiguration, calendar: Calendar) async -> HistoryStep {
        guard chunk.mode == .history else { return await sendBackfillChunk(chunk, config, calendar: calendar) }
        guard let wire = transport as? SyncRequestExporting else { return .failed(configurationFailureValue) }
        do {
            let inFlight: HistoryInFlightRequest
            if let saved = historyInFlight.load(), saved.fingerprint == config.accountScope,
               saved.jobID == job.id, saved.chunk == chunk {
                // Saved bytes are resent exactly, unless the server can never
                // accept them (a request saved by an older build).
                if saved.request.body.count > HistoryUploadPolicy.maxRequestBytes { return .tooLarge }
                inFlight = saved
            } else {
                historyInFlight.delete()
                let prepared = try await prepareHistoryRequest(chunk, job: job, config, wire: wire, calendar: calendar)
                guard isCurrent(config) else { return .stale }
                if Task.isCancelled { return .failed(cancelledFailure) }
                let request: ExportedSyncRequest
                let count: Int
                switch prepared {
                case .empty: return .accepted(0, notStored: [], posted: false)
                // Split before sending: no 413 round trip.
                case .tooLarge: return .tooLarge
                case .request(let built, let points): request = built; count = points
                }
                inFlight = HistoryInFlightRequest(fingerprint: config.accountScope, jobID: job.id, chunk: chunk,
                                                  request: request, count: count)
                do { try historyInFlight.save(inFlight) } catch { return .failed(stateFailureValue) }
            }
            if Task.isCancelled { return .failed(cancelledFailure) }
            if chunk.isWorkouts {
                _ = try await wire.sendPreparedWorkouts(inFlight.request, expected: inFlight.count, configuration: config)
                guard isCurrent(config) else { return .stale }
                return .accepted(inFlight.count, notStored: [])
            }
            let receipt = try await wire.sendPreparedMetrics(inFlight.request, configuration: config)
            guard isCurrent(config) else { return .stale }
            // An old server stores the chunk as a regular sync; stop instead
            // of sending the rest without the history marker.
            guard receipt.syncKind == HistoryUploadPolicy.syncKind else { return .unsupported }
            let notStored = receipt.sleepPackage.map {
                $0.notStoredDates ?? HistoryPlanner.incompleteEntries(chunk, calendar: calendar)
            } ?? []
            return .accepted(inFlight.count, notStored: notStored)
        } catch {
            // 413: the saved bytes can never be accepted; the pieces are new
            // reads. The file is dropped once the split queue is saved.
            if Self.isPayloadTooLarge(error) { return .tooLarge }
            return .failed(failure(error))
        }
    }

    /// The new-type backfill keeps its original requests (no session, no replay).
    private func sendBackfillChunk(_ chunk: HistoryChunk, _ config: SyncConfiguration,
                                   calendar: Calendar) async -> HistoryStep {
        do {
            guard case .metrics(let payload) = try await historyPayload(chunk, calendar: calendar) else {
                return .accepted(0, notStored: [])
            }
            guard isCurrent(config) else { return .stale }
            if Task.isCancelled { return .failed(cancelledFailure) }
            guard payload.hasUploadableContent else { return .accepted(0, notStored: []) }
            _ = try await transport.uploadMetrics(payload, configuration: config, session: nil)
            guard isCurrent(config) else { return .stale }
            return .accepted(payload.pointCount, notStored: [])
        } catch {
            return Self.isPayloadTooLarge(error) ? .tooLarge : .failed(failure(error))
        }
    }

    /// Drops the replay file of a chunk whose result is now checkpointed.
    private func discardSentRequest(job: HistoryJobState, head: HistoryChunk) {
        guard let saved = historyInFlight.load(), saved.jobID == job.id, saved.chunk == head else { return }
        historyInFlight.delete()
    }

    /// Drops a saved in-flight request that no longer belongs to the current
    /// account's unfinished job.
    private func discardStaleHistoryRequest(_ config: SyncConfiguration, _ loaded: SyncPersistedState) {
        guard let saved = historyInFlight.load() else { return }
        if saved.fingerprint != config.accountScope || loaded.historyJob?.id != saved.jobID
            || loaded.historyJob?.isFinished != false {
            historyInFlight.delete()
        }
    }

    enum HistoryPayload { case metrics(HealthPayload), workouts([WorkoutItem]) }

    /// One history request built from a chunk descriptor, the step shared by
    /// the runner and the export so both send exactly the same requests.
    enum PreparedHistoryRequest {
        /// Nothing to send for this chunk.
        case empty
        /// The encoded body is over the size target and the planner can still
        /// split it, or it is over the hard limit: never sent as is.
        case tooLarge
        /// The request and the points (metrics) or workouts it carries.
        case request(ExportedSyncRequest, count: Int)
    }

    func prepareHistoryRequest(_ chunk: HistoryChunk, job: HistoryJobState, _ config: SyncConfiguration,
                               wire: SyncRequestExporting, calendar: Calendar) async throws -> PreparedHistoryRequest {
        let request: ExportedSyncRequest
        let count: Int
        switch try await historyPayload(chunk, calendar: calendar) {
        case .workouts(let items):
            guard !items.isEmpty else { return .empty }
            request = try wire.exportWorkoutsRequest(WorkoutsPayload(items: items), configuration: config)
            count = items.count
        case .metrics(let payload):
            guard payload.hasUploadableContent else { return .empty }
            request = try await wire.exportMetricsRequest(payload, configuration: config,
                                                          session: historySession(chunk, job: job))
            count = payload.pointCount
        }
        if HistoryPlanner.isTooLarge(bytes: request.body.count, chunk, calendar: calendar) { return .tooLarge }
        return .request(request, count: count)
    }

    static let historyNoDataFailure = SyncFailure(.healthData, .historyNoReadableData)

    /// The payload of one chunk, built only from its descriptor and the job's
    /// calendar. History chunks use the regular reads of the window with
    /// start-instant ownership: full sleep (without empty periods or
    /// candidates), every enabled metric group, and workouts with the
    /// planned heart-rate setting.
    private func historyPayload(_ chunk: HistoryChunk, calendar: Calendar) async throws -> HistoryPayload {
        switch chunk.mode {
        case .history:
            switch chunk.channel {
            case .sleep:
                guard let owned = chunk.publishWakeDates else { return .metrics(HealthPayload(metrics: [])) }
                let sleep = try await health.fetchHistorySleep(since: chunk.start, until: chunk.end,
                                                               publishWakeDates: owned, timeZone: calendar.timeZone)
                return .metrics(HistoryPayloadOrder.canonical(sleep))
            case .metrics:
                // A piece split by metric reads and sends only its keys.
                guard !chunk.keys.isEmpty else {
                    let metrics = try await health.fetchHistoryMetrics(groups: chunk.groups, since: chunk.start,
                                                                       until: chunk.end, timeZone: calendar.timeZone)
                    return .metrics(HistoryPayloadOrder.canonical(metrics))
                }
                let keys = Set(chunk.keys)
                let metrics = try await health.fetchHistoryMetrics(groups: chunk.groups, keys: keys, since: chunk.start,
                                                                   until: chunk.end, timeZone: calendar.timeZone)
                return .metrics(HistoryPayloadOrder.canonical(HistoryPayloadOrder.restrict(metrics, to: keys)))
            case .workouts:
                let items = try await health.fetchHistoryWorkouts(since: chunk.start, until: chunk.end,
                                                                  includeHRTimeline: chunk.workoutHRTimeline ?? false)
                return .workouts(HistoryPayloadOrder.canonical(items))
            }
        case .newTypeBackfill:
            // One definition can emit several keys (menstrual flow and cycle
            // start); a key-split 413 piece sends only its own keys.
            let payload = try await health.fetchNewTypes(keys: Set(chunk.keys), since: chunk.start, until: chunk.end)
            return .metrics(HistoryPayloadOrder.restrict(payload, to: Set(chunk.keys)))
        }
    }

    private func historySession(_ chunk: HistoryChunk, job: HistoryJobState) -> SyncUploadSession? {
        guard chunk.mode == .history else { return nil }
        return SyncUploadSession(id: job.id, total: job.sessionTotal, chunk: chunk.number,
                                 kind: HistoryUploadPolicy.syncKind)
    }
}

private func earlier(_ a: Date?, _ b: Date?) -> Date? { switch (a, b) { case let (x?, y?): return min(x, y); case let (x?, nil): return x; case let (nil, y?): return y; case (nil, nil): return nil } }
private func later(_ a: Date?, _ b: Date?) -> Date? { switch (a, b) { case let (x?, y?): return max(x, y); case let (x?, nil): return x; case let (nil, y?): return y; case (nil, nil): return nil } }
