import Foundation
import HealthKit
import Testing
@testable import health_sync

/// Plan §3.4 tests 4–8 and 10 for the deep history runner.
@MainActor
struct HistoryJobTests {
    private let calendar = Calendar.current
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))! }

    /// A sleep payload as the HealthKit fetcher returns it for one chunk: a
    /// covered night and an uncovered zero night on the first owned date,
    /// plus every object the minimal package must drop.
    private func sleepPayload(_ owned: ClosedRange<String>) -> HealthPayload {
        let date = owned.lowerBound
        let metricDate = "\(date) 00:00:00 +0100"
        return HealthPayload(
            metrics: [
                .init(name: "sleep_analysis", units: "hr",
                      data: [.sleep(date: metricDate, deep: 1, rem: 1, core: 4, awake: 0.2, total: 6, source: "Watch")]),
                .init(name: "night_sleep_total", units: "hr",
                      data: [.qty(date: metricDate, value: 6, source: "Watch"),
                             .qty(date: metricDate, value: 0, source: "Phone")]),
                .init(name: "nap_total", units: "hr", data: [.qty(date: metricDate, value: 0.5, source: "Watch")]),
                .init(name: "sleep_deep", units: "hr", data: [.qty(date: "\(date) 02:00:00 +0100", value: 1, source: "Watch")]),
            ],
            nightSleepCoverage: [.init(wakeDate: date, metricDate: metricDate, source: "Watch",
                                       sourceEpoch: "health-sync-ios-v1", captureCompleteness: "complete",
                                       syncGeneration: "night-\(date)", coveredIntervalStart: "a", coveredIntervalEnd: "b")],
            sleepPeriodCoverage: [
                .init(wakeDate: date, sourceEpoch: "health-sync-ios-v1", captureCompleteness: "complete",
                      syncGeneration: "period-\(date)", coveredIntervalStart: "a", coveredIntervalEnd: "b"),
                .init(wakeDate: owned.upperBound + "x", sourceEpoch: "health-sync-ios-v1", captureCompleteness: "complete",
                      syncGeneration: "orphan", coveredIntervalStart: "a", coveredIntervalEnd: "b"),
            ],
            completedSleepEpisodes: [.init(wakeDate: date, start: "s", end: "e", source: "Watch",
                                           sourceEpoch: "health-sync-ios-v1", syncGeneration: "period-\(date)")]
        )
    }

    private func stepsPayload(_ since: Date) -> HealthPayload {
        HealthPayload(metrics: [
            .init(name: "step_count", units: "count",
                  data: [.qty(date: formatForServer(since), value: 120, source: "iPhone")]),
            .init(name: "active_energy", units: "kcal",
                  data: [.qty(date: formatForServer(since), value: 12, source: "iPhone")]),
        ])
    }

    private func makeHealth() -> EmptyTestHealthData {
        let health = EmptyTestHealthData()
        health.historySleep = { _, _, owned in self.sleepPayload(owned) }
        health.metricsPayload = { groups, since, _ in
            groups.contains(.sleep) ? HealthPayload(metrics: []) : self.stepsPayload(since)
        }
        health.newTypePayload = { keys, since, _ in
            let all = self.stepsPayload(since)
            return HealthPayload(metrics: all.data.metrics.filter { keys.contains($0.name) })
        }
        health.workouts = [WorkoutItem(id: "w", name: "Walk", start: "s", end: "e", duration: 60, isIndoor: false,
                                       location: "Outdoor", avgHeartRate: nil, maxHeartRate: nil, activeEnergyBurned: nil,
                                       intensity: nil, distance: nil, avgSpeed: nil, maxSpeed: nil, elevationUp: nil,
                                       temperature: nil, humidity: nil, heartRateData: [], stepCount: [])]
        return health
    }

    private func makeEngine(_ state: InMemoryTestSyncState, _ health: EmptyTestHealthData,
                        _ transport: SuccessTestTransport, defaults: UserDefaults? = nil,
                        provider: TestSyncConfiguration? = nil) throws -> SyncEngine {
        try makeTestSyncEngine(state: state, health: health, transport: transport, workoutsEnabled: true,
                               groups: [.sleep, .activity, .vitals], provider: provider,
                               clock: { self.now }, defaults: defaults)
    }

    private func wire(_ payload: HealthPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.userInfo[healthMetricsContractCodingKey] = true
        return try encoder.encode(payload)
    }

    private let sleepAndActivity = HistoryScope(sleep: true, metricGroups: [.activity], workouts: false, workoutHRTimeline: false)
    private let sleepOnly = HistoryScope(sleep: true, metricGroups: [], workouts: false, workoutHRTimeline: false)
    private let workoutsOnly = HistoryScope(sleep: false, metricGroups: [], workouts: true, workoutHRTimeline: true)

    /// A job saved but not yet started, with a fixed id.
    private func savedJob(_ state: InMemoryTestSyncState, days: Int = 75, scope: HistoryScope? = nil) {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -days, to: end)!
        state.value.initialSleepHistoryState = .notRequired
        state.value.historyJob = HistoryPlanner.job(depth: .oneYear, start: start, end: end,
                                                    scope: scope ?? sleepAndActivity, calendar: calendar, id: "job-1")
    }

    private func workout(_ id: String, _ start: Date) -> WorkoutItem {
        WorkoutItem(id: id, name: "Walk", start: formatForServer(start), end: formatForServer(start.addingTimeInterval(1800)),
                    duration: 1800, isIndoor: false, location: "Outdoor", avgHeartRate: nil, maxHeartRate: nil,
                    activeEnergyBurned: nil, intensity: nil, distance: nil, avgSpeed: nil, maxSpeed: nil,
                    elevationUp: nil, temperature: nil, humidity: nil, heartRateData: [], stepCount: [])
    }

    // MARK: Plan and descriptor

    @Test func startPlansAFullUploadOfEveryEnabledChannel() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        let engine = try makeEngine(state, health, transport)
        await engine.startHistoryUpload(depth: .oneYear)
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(job.sleepChunks == 13) // 365 days in 30-day windows
        #expect(job.metricChunks == 13 && job.workoutChunks == 13)
        #expect(job.end == calendar.startOfDay(for: now))
        #expect(HistoryUploadPolicy.metricGroups == Set(MetricGroup.allCases))
        #expect(HistoryUploadPolicy.includesWorkouts)
        // Every enabled non-sleep group, through the regular metrics read.
        #expect(health.newTypeFetches.isEmpty)
        #expect(health.fetches.count == 13)
        #expect(health.fetches.allSatisfy { $0.groups == [.activity, .vitals] })
        // Workouts in the same windows with the user's heart-rate setting.
        #expect(health.workoutFetches.count == 13)
        #expect(health.workoutHRFlags.allSatisfy { $0 == false })
        #expect(transport.workoutUploadCount == 13)
        // Every metrics request carries the session, its chunk number and the history kind.
        let sessions = transport.sessions.compactMap { $0 }
        #expect(sessions.count == transport.metricUploadCount)
        #expect(Set(sessions.map(\.id)) == [job.id])
        // The total counts only the /health chunks (workouts go elsewhere).
        #expect(sessions.allSatisfy { $0.total == job.sleepChunks + job.metricChunks && $0.kind == "history" })
        let metricNumbers = (1...job.totalChunks).filter { $0 % 3 != 0 } // sleep, metrics, workouts per window
        #expect(sessions.map { $0.chunk! } == metricNumbers)
        // Oldest first.
        #expect(health.historySleepFetches.map(\.since) == health.historySleepFetches.map(\.since).sorted())
    }

    @Test func allAvailableStartsAtTheEarliestSampleButNotBefore2000() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        health.earliestSample = calendar.date(from: DateComponents(year: 1999, month: 5, day: 1))!
        let engine = try makeEngine(state, health, transport)
        transport.metricError = .network // Plan only; stop at the first chunk.
        await engine.startHistoryUpload(depth: .all)
        let job = try #require(state.value.historyJob)
        #expect(job.start == calendar.date(from: DateComponents(year: 2000, month: 1, day: 1))!)
        #expect(job.status == .paused)
    }

    // MARK: 4. Interruption, resume, byte-identical repeat, lost ACK

    @Test func resumeRepeatsTheSameRequestsAndALostAckResendsTheSameChunkNumber() async throws {
        // Run A: the fifth request's acknowledgement is lost, then resume.
        let stateA = InMemoryTestSyncState(); savedJob(stateA)
        let healthA = makeHealth(), transportA = SuccessTestTransport()
        transportA.metricErrorsByUpload = [5: .network]
        let engineA = try makeEngine(stateA, healthA, transportA)
        await engineA.resumeHistoryUpload()
        #expect(stateA.value.historyJob?.status == .paused)
        #expect(engineA.historyFailure?.code == .transport)
        await engineA.resumeHistoryUpload()
        #expect(stateA.value.historyJob?.status == .completed)

        // Run B: the same saved job without interruption.
        let stateB = InMemoryTestSyncState(); savedJob(stateB)
        let healthB = makeHealth(), transportB = SuccessTestTransport()
        await (try makeEngine(stateB, healthB, transportB)).resumeHistoryUpload()
        #expect(stateB.value.historyJob?.status == .completed)

        let chunksA = try transportA.sessions.map { try #require($0?.chunk) }
        let chunksB = try transportB.sessions.map { try #require($0?.chunk) }
        try #require(chunksB.count >= 5)
        try #require(chunksA.count == chunksB.count + 1)
        #expect(chunksB == Array(1...chunksB.count))
        var expectedA = chunksB; expectedA.insert(5, at: 5)
        #expect(chunksA == expectedA)
        let bytesA = try transportA.metricPayloads.map(wire)
        var bytesB = try transportB.metricPayloads.map(wire)
        bytesB.insert(bytesB[4], at: 5)
        #expect(bytesA == bytesB)
        #expect(transportA.sessions == { var s = transportB.sessions; s.insert(s[4], at: 5); return s }())
    }

    @Test func pauseCancelsAndResumeContinuesFromTheSavedQueue() async throws {
        let state = InMemoryTestSyncState(); savedJob(state)
        let health = makeHealth(), transport = SuccessTestTransport()
        let engine = try makeEngine(state, health, transport)
        transport.onMetricUploadAsync = {
            if transport.metricUploadCount == 3 { engine.pauseHistoryUpload() }
        }
        await engine.resumeHistoryUpload()
        let paused = try #require(state.value.historyJob)
        #expect(paused.status == .paused)
        #expect(!engine.isUploadingHistory)
        let sentBefore = transport.metricUploadCount
        #expect(sentBefore == 3)
        transport.onMetricUploadAsync = nil
        await engine.resumeHistoryUpload()
        #expect(state.value.historyJob?.status == .completed)
        // Nothing accepted is sent again; the job ends with every chunk once.
        let chunks = transport.sessions.map { $0!.chunk! }
        #expect(chunks == Array(1...paused.totalChunks))
    }

    // MARK: 5. HTTP 413 follows the saved descriptor

    @Test func oversizedSleepChunkIsHalvedDownToOneDayFromItsDescriptor() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30, scope: sleepOnly)
        let health = makeHealth(), transport = SuccessTestTransport()
        // Reject any sleep request covering more than three days.
        transport.metricErrorProvider = { _, _ in
            guard let last = health.historySleepFetches.last else { return nil }
            let days = self.calendar.dateComponents([.day], from: last.since, to: last.until).day ?? 0
            return days > 3 ? .http(status: 413, retryAfter: nil) : nil
        }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        // 30 → 15 → 7/8 → 3/4 … pieces; accepted pieces partition the month.
        let accepted = health.historySleepFetches.filter {
            (self.calendar.dateComponents([.day], from: $0.since, to: $0.until).day ?? 0) <= 3
        }
        for pair in zip(accepted, accepted.dropFirst()) { #expect(pair.0.until == pair.1.since) }
        #expect(accepted.first?.since == job.start)
        #expect(accepted.last?.until == job.end)
        // Pieces keep the chunk number and the history descriptor.
        #expect(Set(transport.sessions.map { $0!.chunk! }) == [1])
        #expect(health.fetches.isEmpty && health.candidateFetchCount == 0)
    }

    @Test func unsendableSleepDayMakesTheJobIncompleteWithItsDate() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30, scope: sleepOnly)
        let health = makeHealth(), transport = SuccessTestTransport()
        let end = calendar.startOfDay(for: now)
        let badDay = calendar.date(byAdding: .day, value: -10, to: end)!
        let bad = HistoryPlanner.wakeDate(badDay, calendar: calendar)
        transport.metricErrorProvider = { _, _ in
            guard let last = health.historySleepFetches.last, last.owned.contains(bad) else { return nil }
            return .http(status: 413, retryAfter: nil)
        }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .incomplete)
        #expect(job.incompleteDates == [bad])
        #expect(job.oversized.count == 1)
        #expect(job.oversized.first?.publishWakeDates == bad...bad)
        #expect(job.oversized.first?.emitEmptyPeriods == false)
    }

    @Test func oneDayMetricsChunkSplitsByGroupAndBackfillByMetric() {
        let start = calendar.startOfDay(for: now)
        let chunk = HistoryChunk(number: 4, mode: .history, groups: [.vitals, .activity], keys: [],
                                 start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!,
                                 publishWakeDates: nil, emitEmptyPeriods: false, candidates: false)
        let pieces = try! #require(HistoryPlanner.split(chunk, calendar: calendar))
        #expect(pieces.map(\.groups) == [[.activity], [.vitals]])
        #expect(pieces.allSatisfy { $0.number == 4 && $0.start == chunk.start && $0.end == chunk.end })
        // A single group then splits by metric (see HistoryByteCapTests).
        #expect(HistoryPlanner.split(pieces[0], calendar: calendar)?.allSatisfy { !$0.keys.isEmpty } == true)
        #expect(HistoryPlanner.incompleteEntries(pieces[0], calendar: calendar)
                == ["\(HistoryPlanner.wakeDate(start, calendar: calendar)) activity"])
        var backfill = chunk; backfill.mode = .newTypeBackfill; backfill.groups = []
        backfill.keys = ["active_energy", "step_count"]
        #expect(HistoryPlanner.split(backfill, calendar: calendar)?.map(\.keys) == [["active_energy"], ["step_count"]])
        var sleep = chunk; sleep.groups = [.sleep]
        #expect(HistoryPlanner.split(sleep, calendar: calendar) == nil)
        var workouts = chunk; workouts.groups = []; workouts.workouts = true
        #expect(HistoryPlanner.split(workouts, calendar: calendar) == nil)
    }

    // MARK: 6. Candidates and account change

    @Test func historyNeverReadsCandidatesAndAnAccountChangeDropsTheJob() async throws {
        let state = InMemoryTestSyncState(); savedJob(state)
        let health = makeHealth(), transport = SuccessTestTransport()
        let provider = TestSyncConfiguration()
        transport.metricErrorsByUpload = [2: .network]
        let engine = try makeEngine(state, health, transport, provider: provider)
        await engine.resumeHistoryUpload()
        #expect(health.candidateFetchCount == 0)
        #expect(health.fetches.allSatisfy { !$0.groups.contains(.sleep) })
        #expect(state.value.historyJob?.queue.allSatisfy { !$0.candidates && !$0.emitEmptyPeriods } == true)

        provider.value = SyncConfiguration(endpoint: URL(string: "https://other.test")!, apiKey: "k2",
                                           fingerprint: "other-account", metricGroups: [.sleep],
                                           workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false,
                                           interval: 60, workoutHRTimeline: false)
        engine.refreshConfiguration()
        #expect(engine.historyJob == nil)
        let sent = transport.metricUploadCount
        await engine.resumeHistoryUpload()
        #expect(transport.metricUploadCount == sent)
    }

    // MARK: 7. New-type backfill on the shared runner

    @Test func newTypeBackfillKeepsItsRequestsAndSplitsOnOversize() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.newTypeMetrics = [.init(name: "symptom_headache", units: "ordinal",
                                       data: [.qty(date: "2026-01-01 07:00:00 +0000", value: 1, source: "Health")])]
        transport.metricErrorsByUpload = [3: .http(status: 413, retryAfter: nil)]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport,
                                            groups: Set(MetricGroup.allCases), clock: { self.now })
        _ = await engine.syncNow(reason: .manual)
        let windows = HealthKitBackfill.windows(endingAt: now)
        // The third window was halved and retried; every window was read.
        #expect(health.newTypeFetches.count == windows.count + 2)
        #expect(health.newTypeFetches.first?.since == windows.first?.start)
        // Backfill requests carry no session or history headers, as before.
        let backfill = transport.sessions.prefix(health.newTypeFetches.count)
        #expect(backfill.allSatisfy { $0 == nil })
        #expect(try #require(state.value.backfilledTypes).contains("symptom_headache"))
        #expect(state.value.historyJob == nil)
    }

    // MARK: 8. No local notification for history chunks

    @Test func historyChunksPostNoLocalNotification() async throws {
        let defaults = UserDefaults(suiteName: "history-notify-\(UUID().uuidString)")!
        defaults.set(true, forKey: "notifyOnSync")
        let state = InMemoryTestSyncState(); savedJob(state, days: 40)
        let health = makeHealth(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "d", value: 60, source: "w")])]
        let engine = try makeEngine(state, health, transport, defaults: defaults)
        var notified: [Int] = []
        engine.localNotificationHook = { notified.append($0) }
        await engine.resumeHistoryUpload()
        #expect(state.value.historyJob?.status == .completed)
        #expect(transport.metricUploadCount > 0)
        #expect(notified.isEmpty)
        #expect(engine.history.isEmpty)
        // A regular sync still notifies.
        _ = await engine.syncNow(reason: .manual)
        #expect(notified.count == 1)
    }

    // MARK: 10. Full upload: a history chunk is a regular sync payload

    @Test func historyChunkEqualsARegularSyncPayloadForTheSameWindow() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30)
        let health = makeHealth(), transport = SuccessTestTransport()
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        let window = try #require(health.historySleepFetches.first)

        // Sleep: everything the sleep read returns travels unchanged (stages,
        // sleep_analysis, naps, night totals, coverage, periods, episodes).
        // The read itself differs from a regular sync only by no empty periods,
        // no candidates and owned wake dates (HistorySleepBuildTests).
        let sleep = try #require(transport.metricPayloads.first)
        let fetchedSleep = HistoryPayloadOrder.canonical(sleepPayload(window.owned))
        #expect(try wire(sleep) == wire(fetchedSleep))
        #expect(sleep.data.metrics.map(\.name) == ["nap_total", "night_sleep_total", "sleep_analysis", "sleep_deep"])
        #expect(sleep.data.metrics.first { $0.name == "night_sleep_total" }?.data.count == 2)
        #expect(sleep.data.completedSleepEpisodes?.count == 1)
        #expect(health.candidateFetchCount == 0)

        // Metrics: the regular `fetchMetrics` read of the same window and
        // groups, sent byte for byte (in a fixed metric order).
        let fetch = try #require(health.fetches.first)
        #expect(fetch.groups == [.activity])
        #expect(fetch.since == window.since && fetch.until == window.until)
        let metrics = try #require(transport.metricPayloads.dropFirst().first)
        #expect(try wire(metrics) == wire(HistoryPayloadOrder.canonical(stepsPayload(fetch.since))))
        #expect(metrics.data.metrics.map(\.name) == ["active_energy", "step_count"])
    }

    // MARK: 11. Workouts channel

    @Test func workoutsGoOldestFirstPerWindowWithThePlannedHeartRateSetting() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 75, scope: workoutsOnly)
        let health = makeHealth(), transport = SuccessTestTransport()
        health.workoutsProvider = { since, _ in [self.workout("b-\(since)", since.addingTimeInterval(7200)),
                                                 self.workout("a-\(since)", since.addingTimeInterval(3600))] }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(job.workoutChunks == 3 && job.finishedWorkoutChunks == 3)
        #expect(job.uploadedPoints == 6)
        #expect(transport.metricUploadCount == 0)
        #expect(transport.workoutUploadCount == 3)
        let starts = health.workoutFetches.map(\.0)
        #expect(starts == starts.sorted())
        #expect(health.workoutFetches.first?.0 == job.start && health.workoutFetches.last?.1 == job.end)
        // The heart-rate setting is fixed in the descriptor, not read again.
        #expect(health.workoutHRFlags == [true, true, true])
        // Each request lists its workouts oldest first.
        #expect(transport.workoutPayloads.allSatisfy { $0.data.workouts.map(\.id).first?.hasPrefix("a-") == true })
    }

    @Test func workoutsResumeFromTheSavedQueueAfterAFailure() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 75, scope: workoutsOnly)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.workoutErrorProvider = { _ in transport.workoutUploadCount == 2 ? .network : nil }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let paused = try #require(state.value.historyJob)
        #expect(paused.status == .paused)
        #expect(paused.finishedWorkoutChunks == 1)
        transport.workoutErrorProvider = nil
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        // The failed window is resent from its saved bytes, not read again
        // (Codex C4); the accepted one is not resent.
        #expect(health.workoutFetches.count == 3)
        #expect(transport.sentBodies.count == 4)
        #expect(transport.sentBodies[1] == transport.sentBodies[2])
    }

    @Test func oversizedWorkoutsAreHalvedDownToOneDay() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30, scope: workoutsOnly)
        let health = makeHealth(), transport = SuccessTestTransport()
        let end = calendar.startOfDay(for: now)
        let badDay = calendar.date(byAdding: .day, value: -10, to: end)!
        transport.workoutErrorProvider = { _ in
            // Any request that still contains the bad day is too large.
            guard let last = health.workoutFetches.last, let until = last.1 else { return nil }
            return last.0 <= badDay && badDay < until ? .http(status: 413, retryAfter: nil) : nil
        }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .incomplete)
        #expect(job.incompleteDates == ["\(HistoryPlanner.wakeDate(badDay, calendar: calendar)) workouts (too large to send)"])
        #expect(job.oversized.count == 1 && job.oversized.first?.isWorkouts == true)
        #expect(job.oversized.first?.start == badDay)
    }

    // MARK: 12. First-connection prompt

    @Test func historyPromptShowsOnceAfterTheFirstSyncOfANewAccount() async throws {
        var fresh = SyncPersistedState.empty(fingerprint: "a")
        #expect(fresh.historyPrompt == .eligible)
        #expect(!HistoryPromptPolicy.shouldShow(fresh)) // no successful sync yet
        fresh.metrics.scannedThrough = now
        #expect(HistoryPromptPolicy.shouldShow(fresh))
        var started = fresh
        started.historyJob = HistoryPlanner.job(depth: .all, start: now, end: now, scope: sleepOnly, calendar: calendar)
        #expect(!HistoryPromptPolicy.shouldShow(started))
        var dismissed = fresh; dismissed.historyPrompt = .dismissed
        #expect(!HistoryPromptPolicy.shouldShow(dismissed))
        var existing = fresh; existing.historyPrompt = nil // state from before this install
        #expect(!HistoryPromptPolicy.shouldShow(existing))
        #expect(!HistoryPromptPolicy.shouldShow(nil))

        // Through the engine: shown after the first sync, dismissal persists.
        let state = InMemoryTestSyncState()
        let health = makeHealth(), transport = SuccessTestTransport()
        let engine = try makeEngine(state, health, transport)
        #expect(!engine.showsHistoryPrompt)
        _ = await engine.syncNow(reason: .manual)
        #expect(engine.showsHistoryPrompt)
        engine.dismissHistoryPrompt()
        #expect(!engine.showsHistoryPrompt)
        #expect(state.value.historyPrompt == .dismissed)
        #expect(state.value.historyJob == nil) // the prompt never starts an upload
    }

    // MARK: Server receipt (A3)

    /// A sleep-chunk receipt from a history-capable server with `sleep_package`.
    private func sleepReceipt(_ status: SleepPackageReceipt.Status, dates: [String],
                              rejected: [String]? = nil) -> (HealthPayload, SyncUploadSession?) -> TransportReceipt {
        { payload, session in
            guard payload.data.sleepPeriodCoverage != nil else { return .init(id: 1, syncKind: session?.kind) }
            return .init(id: 1, syncKind: session?.kind,
                         sleepPackage: .init(status: status, dates: dates, rejectedDates: rejected, reason: "test"))
        }
    }

    @Test func acceptedSleepPackageCompletesTheJob() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.receiptProvider = sleepReceipt(.accepted, dates: ["2026-11-20"])
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(job.incompleteDates.isEmpty)
    }

    @Test func pendingSleepPackageIsTreatedAsAccepted() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.receiptProvider = sleepReceipt(.pending, dates: ["2026-11-20"], rejected: ["2026-11-20"])
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(job.incompleteDates.isEmpty)
        #expect(transport.metricUploadCount == 2)
    }

    @Test func partialSleepPackageRecordsRejectedDatesAndContinuesWithoutResend() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.receiptProvider = sleepReceipt(.partial, dates: ["2026-11-20", "2026-11-21"], rejected: ["2026-11-21"])
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .incomplete)
        #expect(job.incompleteDates == ["2026-11-21"])
        #expect(job.queue.isEmpty && job.oversized.isEmpty)
        // One sleep and one metrics request: the rejected chunk is not resent.
        #expect(transport.metricUploadCount == 2)
        #expect(transport.metricPayloads.last?.data.metrics.map(\.name) == ["active_energy", "step_count"])
    }

    @Test func rejectedSleepPackageWithoutRejectedDatesRecordsAllItsDates() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 30)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.receiptProvider = sleepReceipt(.rejected, dates: ["2026-11-20", "2026-11-21"])
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .incomplete)
        #expect(job.incompleteDates == ["2026-11-20", "2026-11-21"])
        #expect(transport.metricUploadCount == 2)
        // Finished: a later resume sends nothing.
        await engine.resumeHistoryUpload()
        #expect(transport.metricUploadCount == 2)
    }

    @Test func missingSyncKindStopsTheJobAsServerUnsupported() async throws {
        let state = InMemoryTestSyncState(); savedJob(state, days: 75)
        let health = makeHealth(), transport = SuccessTestTransport()
        transport.receiptProvider = { _, _ in .init(id: 1) } // old server: no sync_kind
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .serverUnsupported)
        #expect(job.isFinished)
        #expect(transport.metricUploadCount == 1) // stopped after the first chunk
        #expect(job.finishedChunks.isEmpty)
        await engine.resumeHistoryUpload()
        #expect(transport.metricUploadCount == 1)
    }

    @Test func uploadDepthUsesResyncUpTo120DaysAndHistoryBeyond() {
        #expect(UploadDepth.allCases.map(\.resyncDays) == [7, 30, 120, nil, nil, nil])
        #expect(UploadDepth.allCases.map(\.historyDepth) == [nil, nil, nil, .oneYear, .threeYears, .all])
        #expect(UploadDepth.allCases.allSatisfy { ($0.resyncDays == nil) != ($0.historyDepth == nil) })
    }
}

// MARK: - Codex round 1

/// Mutable flags shared between the fake transport's hooks and the test.
private final class TurnLog: @unchecked Sendable {
    var regularActive = false
    var violations = 0
    var events: [String] = []
    var regularTask: Task<Void, Never>?
}

extension HistoryJobTests {
    /// C1: a regular sync that starts while chunk 1 is in flight reserves its
    /// turn; the runner must not start chunk 2 while it waits or runs.
    @Test func regularSyncWaitingForAChunkKeepsItsTurn() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 75)
        let engine = try makeEngine(state, health, transport)
        let log = TurnLog()
        transport.onMetricUploadAsync = { [transport] in
            let isHistory = transport.sessions.last??.kind == "history"
            log.events.append(isHistory ? "history" : "regular")
            if isHistory && log.regularActive { log.violations += 1 }
            guard isHistory, log.regularTask == nil else { return }
            let reserved = TestGate()
            await MainActor.run {
                engine.onRegularTurnReserved = { Task { await reserved.open() } }
                log.regularActive = true
                log.regularTask = Task { @MainActor in
                    let outcome = await engine.syncNow()
                    log.events.append("outcome:\(outcome)")
                    log.regularActive = false
                }
            }
            await reserved.wait() // the regular sync holds its turn before chunk 1 returns
        }
        await engine.resumeHistoryUpload()
        await log.regularTask?.value
        #expect(log.violations == 0)
        #expect(log.events.first == "history")
        // The regular run finishes right after chunk 1, before chunk 2 starts.
        #expect(log.events.dropFirst().first?.hasPrefix("outcome:accepted") == true, "\(log.events)")
    }

    /// C2: half-open start ownership. A raw record crossing a chunk border,
    /// and an hourly bucket, belong to exactly one adjacent chunk and to
    /// exactly one 413 piece.
    @Test func borderCrossingRecordsHaveExactlyOneOwner() throws {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -60, to: end)!
        let scope = HistoryScope(sleep: false, metricGroups: [.activity, .vitals], workouts: true, workoutHRTimeline: false)
        let chunks = HistoryPlanner.plan(start: start, end: end, scope: scope, calendar: calendar)
        let workoutChunks = chunks.filter { $0.channel == .workouts }
        let metricChunks = chunks.filter { $0.channel == .metrics }
        #expect(workoutChunks.count == 2)
        let border = workoutChunks[1].start
        let options = HealthReadOptions.history(calendar.timeZone)
        // A workout from 23:30 to 00:30 across the border, and a sample at the border instant.
        for recordStart in [border.addingTimeInterval(-1800), border, border.addingTimeInterval(-1)] {
            #expect(workoutChunks.filter { options.owns(recordStart, since: $0.start, until: $0.end) }.count == 1)
            #expect(metricChunks.filter { options.owns(recordStart, since: $0.start, until: $0.end) }.count == 1)
            #expect(metricChunks.filter { options.ownsBucket(recordStart, since: $0.start, until: $0.end) }.count == 1)
        }
        // A 413 split of the first metrics chunk: every hour of it has one owner.
        let pieces = try #require(HistoryPlanner.split(metricChunks[0], calendar: calendar))
        let mid = pieces[0].end
        #expect(pieces[1].start == mid)
        for hourStart in [mid.addingTimeInterval(-3600), mid, mid.addingTimeInterval(-1)] {
            #expect(pieces.filter { options.ownsBucket(hourStart, since: $0.start, until: $0.end) }.count == 1)
        }
        // Regular sync keeps its overlap reads.
        #expect(HealthReadOptions.regular.owns(border.addingTimeInterval(-1800), since: border, until: nil))
    }

    /// C2: history chunks read through the start-owned history reads with
    /// their exact chunk bounds, never the overlap reads of regular sync.
    @Test func historyChunksUseTheOwnedReads() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        let scope = HistoryScope(sleep: false, metricGroups: [.activity], workouts: true, workoutHRTimeline: false)
        savedJob(state, days: 40, scope: scope)
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        let planned = HistoryPlanner.plan(start: job.start, end: job.end, scope: scope, calendar: calendar)
        #expect(health.historyMetricsFetches.map(\.since) == planned.filter { $0.channel == .metrics }.map(\.start))
        #expect(health.historyMetricsFetches.map(\.until) == planned.filter { $0.channel == .metrics }.map(\.end))
        #expect(health.historyWorkoutFetches.map(\.0) == planned.filter { $0.channel == .workouts }.map(\.start))
        #expect(health.historyWorkoutFetches.map(\.1) == planned.filter { $0.channel == .workouts }.map(\.end))
    }

    /// C3: "All time" discovery covers every sample type the run sends.
    @Test func earliestDiscoveryQueriesEverySentType() {
        let full = HistoryScope(sleep: true, metricGroups: [.activity, .vitals, .other], workouts: true, workoutHRTimeline: false)
        let ids = Set(HealthKitManager.historySampleTypes(full).map(\.identifier))
        #expect(ids.contains(HKCategoryTypeIdentifier.sleepAnalysis.rawValue))
        #expect(ids.contains(HKObjectType.workoutType().identifier))
        #expect(ids.contains(HKSampleType.stateOfMindType().identifier))
        for def in HealthKitManager.categoryEvents where HealthKitManager.readKeys(for: full.metricGroups).contains(def.name) {
            #expect(ids.contains(def.identifierRaw), "\(def.name)")
        }
        #expect(ids.contains(HKQuantityTypeIdentifier.stepCount.rawValue))
        let none = HistoryScope(sleep: false, metricGroups: [], workouts: false, workoutHRTimeline: false)
        #expect(HealthKitManager.historySampleTypes(none).isEmpty)
    }

    /// C3: the engine passes its scope to discovery and surfaces errors.
    @Test func failedEarliestDiscoveryIsSurfacedAndStartsNothing() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        health.earliestError = SyncTransportError.network
        let engine = try makeEngine(state, health, transport)
        await engine.startHistoryUpload(depth: .all)
        #expect(state.value.historyJob == nil)
        #expect(engine.historyFailure != nil)
        #expect(transport.metricUploadCount == 0)
        #expect(health.earliestScopes.first?.workouts == true)
        #expect(health.earliestScopes.first?.sleep == true)
    }

    /// C3: an empty job finishes explicitly instead of staying running.
    @Test func emptyJobFinishesExplicitly() async throws {
        let end = calendar.startOfDay(for: now)
        let empty = HistoryPlanner.job(depth: .all, start: end, end: end, scope: sleepAndActivity, calendar: calendar, id: "e")
        #expect(empty.queue.isEmpty)
        #expect(empty.status == .completed)
        // A running job saved with an empty queue is finished by the runner.
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        var stuck = empty
        stuck.status = .running
        state.value.historyJob = stuck
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        #expect(state.value.historyJob?.status == .completed)
    }

    /// C4: a retry after a lost acknowledgement resends the saved bytes even
    /// though HealthKit data changed meanwhile.
    @Test func lostAckRetryResendsTheExactSavedBytes() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 20, scope: sleepOnly)
        var revision = 0
        health.historySleep = { _, _, owned in
            var payload = self.sleepPayload(owned)
            payload = HealthPayload(metrics: payload.data.metrics + [
                .init(name: "sleep_marker", units: "count", data: [.qty(date: "\(owned.lowerBound) 00:00:00 +0100",
                                                                         value: Double(revision), source: "Watch")])])
            return payload
        }
        transport.metricErrorsByUpload = [1: .network] // stored by the server, ACK lost
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        #expect(state.value.historyJob?.status == .paused)
        let saved = try #require(engine.historyInFlight.load())
        #expect(saved.chunk == state.value.historyJob?.queue.first)
        #expect(!saved.request.headers.keys.contains { $0.lowercased() == "x-api-key" })
        revision = 1 // HealthKit changes before the retry
        await engine.resumeHistoryUpload()
        #expect(transport.sentBodies.count == 2)
        #expect(transport.sentBodies[0] == transport.sentBodies[1])
        #expect(health.historySleepFetches.count == 1) // not re-read
        #expect(engine.historyInFlight.load() == nil) // deleted after the ACK
        #expect(state.value.historyJob?.status == .completed)
    }

    /// C4: a cancelled job or another account drops the saved request.
    @Test func savedRequestIsDroppedOnCancelAndAccountChange() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 20, scope: sleepOnly)
        transport.metricErrorsByUpload = [1: .network]
        let provider = TestSyncConfiguration()
        let engine = try makeEngine(state, health, transport, provider: provider)
        await engine.resumeHistoryUpload()
        #expect(engine.historyInFlight.load() != nil)
        engine.cancelHistoryUpload()
        #expect(engine.historyInFlight.load() == nil)

        let state2 = InMemoryTestSyncState()
        savedJob(state2, days: 20, scope: sleepOnly)
        let transport2 = SuccessTestTransport()
        transport2.metricErrorsByUpload = [1: .network]
        let provider2 = TestSyncConfiguration()
        let engine2 = try makeEngine(state2, makeHealth(), transport2, provider: provider2)
        await engine2.resumeHistoryUpload()
        #expect(engine2.historyInFlight.load() != nil)
        let old = provider2.value
        provider2.value = SyncConfiguration(endpoint: old.endpoint, apiKey: "other-key", fingerprint: "other-account",
                                            metricGroups: old.metricGroups, workoutsEnabled: old.workoutsEnabled,
                                            backgroundEnabled: old.backgroundEnabled, syncOnLaunch: false,
                                            interval: old.interval, workoutHRTimeline: false)
        engine2.refreshConfiguration()
        #expect(engine2.historyInFlight.load() == nil)
    }

    /// C4: the file store keeps the exact body and only contract headers.
    @Test func inFlightFileStoreRoundTripsExactBytesWithoutCredentials() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryInFlightFileStore(directory: directory)
        let chunk = HistoryPlanner.plan(start: calendar.date(byAdding: .day, value: -30, to: calendar.startOfDay(for: now))!,
                                        end: calendar.startOfDay(for: now), scope: sleepOnly, calendar: calendar)[0]
        let body = Data((0..<200).map { UInt8($0) })
        let request = ExportedSyncRequest(method: "POST", path: "/health",
                                          headers: ["X-Sync-Chunk": "1", "X-API-Key": "secret", "X-Sync-Token": "t"],
                                          body: body)
        try store.save(.init(fingerprint: "a", jobID: "j", chunk: chunk, request: request, count: 3))
        let loaded = try #require(store.load())
        #expect(loaded.request.body == body)
        #expect(loaded.request.headers == ["X-Sync-Chunk": "1"])
        #expect(loaded.chunk == chunk && loaded.count == 3)
        // Codex r2 #1: the replay directory is excluded from backup.
        let flags = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(flags.isExcludedFromBackup == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for file in files {
            let text = String(decoding: try Data(contentsOf: directory.appendingPathComponent(file)), as: UTF8.self)
            #expect(!text.contains("secret"))
        }
        store.delete()
        #expect(store.load() == nil)
    }

    /// W5: the planning time zone is kept for the whole job.
    @Test func deviceTimeZoneChangeMidJobKeepsThePlanningZone() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        let engine = try makeEngine(state, health, transport)
        engine.currentTimeZone = { TimeZone(identifier: "Asia/Tokyo")! }
        transport.metricErrorsByUpload = [2: .network]
        await engine.startHistoryUpload(depth: .oneYear)
        #expect(state.value.historyJob?.timeZoneID == "Asia/Tokyo")
        #expect(state.value.historyJob?.status == .paused)
        engine.currentTimeZone = { TimeZone(identifier: "America/New_York")! }
        await engine.resumeHistoryUpload()
        #expect(state.value.historyJob?.status == .completed)
        #expect(!health.historyTimeZones.isEmpty)
        #expect(health.historyTimeZones.allSatisfy { $0 == "Asia/Tokyo" })
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(health.historySleepFetches.allSatisfy { tokyo.startOfDay(for: $0.since) == $0.since })
    }

    /// W7: a rejected package without usable dates marks the chunk's own dates.
    @Test func rejectedPackageWithoutDatesMarksTheChunksWakeDates() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 20, scope: sleepOnly)
        let head = try #require(state.value.historyJob?.queue.first)
        transport.receiptProvider = { _, session in
            TransportReceipt(id: 1, syncKind: session?.kind,
                             sleepPackage: SleepPackageReceipt(status: .rejected, dates: [], rejectedDates: [], reason: "x"))
        }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .incomplete)
        let expected = HistoryPlanner.incompleteEntries(head, calendar: calendar)
        #expect(!expected.isEmpty)
        #expect(job.incompleteDates == expected)
    }

    @Test func rejectedPackageFallsBackToDates() {
        #expect(SleepPackageReceipt(status: .rejected, dates: ["d1"], rejectedDates: [], reason: nil).notStoredDates == ["d1"])
        #expect(SleepPackageReceipt(status: .rejected, dates: ["d1"], rejectedDates: nil, reason: nil).notStoredDates == ["d1"])
        #expect(SleepPackageReceipt(status: .rejected, dates: [], rejectedDates: nil, reason: nil).notStoredDates == nil)
        #expect(SleepPackageReceipt(status: .partial, dates: [], rejectedDates: [], reason: nil).notStoredDates == nil)
        #expect(SleepPackageReceipt(status: .rejected, dates: ["d1"], rejectedDates: ["d2"], reason: nil).notStoredDates == ["d2"])
        #expect(SleepPackageReceipt(status: .accepted, dates: ["d1"], rejectedDates: nil, reason: nil).notStoredDates == [])
        // Blank entries are not dates.
        #expect(SleepPackageReceipt(status: .rejected, dates: ["2026-11-20"], rejectedDates: [""], reason: nil).notStoredDates == ["2026-11-20"])
        #expect(SleepPackageReceipt(status: .rejected, dates: [" "], rejectedDates: [" "], reason: nil).notStoredDates == nil)
    }

    /// W9: each chunk is on disk before the next one is read.
    @Test func exportWritesEachChunkBeforeReadingTheNext() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The archive grows before every next read: one body in memory at a time.
        var bytesSeenAtRead: [Int64] = []
        let engine = try makeEngine(state, health, transport)
        health.historySleep = { _, _, owned in
            bytesSeenAtRead.append(engine.exportProgress?.bytes ?? -1)
            return self.sleepPayload(owned)
        }
        let files = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        #expect(files.count == 1) // one zip
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
        let archive = try #require(files.first)
        let entries = try ZipArchiveReader.entries(Data(contentsOf: archive))
        #expect(entries.count == 2 * 39 + 1) // 13 windows × (sleep, metrics, workouts) pairs + manifest
        #expect(bytesSeenAtRead.first == 0)
        #expect(bytesSeenAtRead == bytesSeenAtRead.sorted())
        #expect(Set(bytesSeenAtRead).count == bytesSeenAtRead.count)
        #expect(transport.metricUploadCount == 0 && transport.workoutUploadCount == 0)
    }

    /// S10: the export allowlist is the contract headers by name.
    @Test func exportAllowlistIsExactContractHeaderNames() {
        let headers = ["Content-Type": "application/json", "X-Sync-Session": "j", "X-Sync-Session-Total": "3",
                       "X-Sync-Chunk": "1", "X-Sync-Kind": "history", "X-Health-Metrics-Contract": "2",
                       "X-Sync-Token": "secret", "X-Health-Key": "secret", "X-API-Key": "secret", "Authorization": "x"]
        let exported = ExportedSyncRequest.exportable(headers)
        #expect(Set(exported.keys) == ["Content-Type", "X-Sync-Session", "X-Sync-Session-Total", "X-Sync-Chunk",
                                       "X-Sync-Kind", "X-Health-Metrics-Contract"])
        #expect(!exported.values.contains("secret"))
    }
}

extension HistoryJobTests {
    /// W6: a same-source fragment chain longer than the 36 h margin across a
    /// chunk border is read whole, so the session is built from all of it.
    @Test func historySleepReadExtendsUntilTheBorderSessionCloses() async throws {
        let since = calendar.date(from: DateComponents(year: 2026, month: 6, day: 10))!
        let until = calendar.date(byAdding: .day, value: 30, to: since)!
        let chainStart = since.addingTimeInterval(-60 * 3600) // 60 h before the border
        let chainEnd = since.addingTimeInterval(4 * 3600)
        var chain: [SleepSampleRecord] = []
        var t = chainStart
        while t < chainEnd {
            chain.append(SleepSampleRecord(uuid: "\(t.timeIntervalSince1970)", source: "Watch",
                                           value: HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                           start: t, end: t.addingTimeInterval(20 * 60)))
            t = t.addingTimeInterval(40 * 60) // 20 min gaps: one session
        }
        var reads = 0
        let read = try await HealthKitManager.readHistorySleepWindow(since: since, until: until, now: until.addingTimeInterval(86400 * 60)) { start, end in
            reads += 1
            return chain.filter { $0.end > start && $0.start < end }
        }
        #expect(read.start <= chainStart.addingTimeInterval(-HealthKitManager.sleepSessionGap))
        #expect(read.records.count == chain.count)
        #expect(reads > 1)
        // An endless chain stops at the 7-day cap.
        let endless = try await HealthKitManager.readHistorySleepWindow(since: since, until: until, now: until.addingTimeInterval(86400 * 60)) { start, end in
            stride(from: start.timeIntervalSince1970, to: end.timeIntervalSince1970, by: 600).map {
                SleepSampleRecord(uuid: "\($0)", source: "Watch", value: HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                  start: Date(timeIntervalSince1970: $0), end: Date(timeIntervalSince1970: $0 + 300))
            }
        }
        #expect(endless.start == since.addingTimeInterval(-HealthKitManager.historySleepReadCap))
        #expect(endless.end == until.addingTimeInterval(HealthKitManager.historySleepReadCap))
    }
}

/// Holds callers until opened.
private actor TestGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters.removeAll() }
}

extension HistoryJobTests {
    /// Codex r2 #2: the replay file outlives a failed checkpoint after an
    /// ACK, so the resume resends the exact bytes although HealthKit changed.
    @Test func failedCheckpointAfterAckResendsTheSavedBytes() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 40, scope: sleepOnly)
        var revision = 0
        health.historySleep = { _, _, owned in
            HealthPayload(metrics: self.sleepPayload(owned).data.metrics + [
                .init(name: "sleep_marker", units: "count", data: [.qty(date: "\(owned.lowerBound) 00:00:00 +0100",
                                                                         value: Double(revision), source: "Watch")])])
        }
        var armed = true
        transport.onMetricUpload = { if armed { armed = false; state.failNextSave = true } }
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let saved = try #require(engine.historyInFlight.load()) // kept: the checkpoint failed
        #expect(state.value.historyJob?.queue.first == saved.chunk)
        state.failNextSave = false
        revision = 1
        engine.refreshConfiguration()
        await engine.resumeHistoryUpload()
        #expect(transport.sentBodies.count == 3)
        #expect(transport.sentBodies[0] == transport.sentBodies[1])
        #expect(health.historySleepFetches.count == 2) // chunk 1 once, chunk 2 once
        #expect(engine.historyInFlight.load() == nil)
        #expect(state.value.historyJob?.status == .completed)
    }

    /// Codex r2 #2: a replay file whose chunk is already checkpointed is
    /// dropped, never resent.
    @Test func replayFileOfACheckpointedChunkIsNotResent() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 40, scope: sleepOnly)
        transport.metricErrorsByUpload = [2: .network]
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        let second = try #require(engine.historyInFlight.load())
        let job = try #require(state.value.historyJob)
        // Simulate a crash between the chunk-1 checkpoint and its file delete.
        let firstChunk = HistoryPlanner.plan(start: job.start, end: job.end, scope: sleepOnly, calendar: calendar)[0]
        var stale = second
        stale.chunk = firstChunk
        stale.request = ExportedSyncRequest(method: second.request.method, path: second.request.path,
                                            headers: second.request.headers, body: Data("stale".utf8))
        try engine.historyInFlight.save(stale)
        await engine.resumeHistoryUpload()
        #expect(!transport.sentBodies.contains(Data("stale".utf8)))
        #expect(state.value.historyJob?.status == .completed)
    }

    /// Codex r2 #3: a second Start during discovery is rejected; one job,
    /// and the first job's replay file is untouched.
    @Test func concurrentStartsProduceExactlyOneJob() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        health.earliestSample = calendar.date(byAdding: .day, value: -40, to: now)!
        transport.metricErrorsByUpload = [1: .network] // the first job keeps a replay file
        let gate = TestGate()
        health.onEarliest = { await gate.wait() }
        let engine = try makeEngine(state, health, transport)
        let first = Task { await engine.startHistoryUpload(depth: .all) }
        while health.earliestScopes.isEmpty { await Task.yield() }
        #expect(engine.isStartingHistory)
        let second = Task { await engine.startHistoryUpload(depth: .all) }
        for _ in 0..<20 { await Task.yield() } // the second Start runs while discovery is held
        await gate.open()
        await first.value
        await second.value
        #expect(health.earliestScopes.count == 1)
        let job = try #require(state.value.historyJob)
        let replay = try #require(engine.historyInFlight.load())
        #expect(replay.jobID == job.id)
        #expect((engine.historyInFlight as? InMemoryHistoryInFlightStore)?.saveCount == 1)
        #expect(!engine.isStartingHistory)
        // A Start after the first one finished starting is allowed again.
        #expect(job.status == .paused)
    }
}

// MARK: - PR #64 review

extension HistoryJobTests {
    /// Read access is requested before "All time" discovery.
    @Test func startRequestsHealthAccessBeforeDiscovery() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        health.requiresAuthorization = true
        health.earliestSample = calendar.date(byAdding: .day, value: -40, to: now)!
        let engine = try makeEngine(state, health, transport)
        await engine.startHistoryUpload(depth: .all)
        let job = try #require(state.value.historyJob)
        #expect(health.authorizationRequests >= 1)
        #expect(job.totalChunks > 0)
        #expect(job.status == .completed)
        #expect(transport.metricUploadCount > 0)
    }

    /// An "All time" discovery that reads nothing is reported, never saved
    /// as an uploaded (completed) job.
    @Test func emptyAllTimeDiscoveryIsNotReportedAsUploaded() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        health.earliestSample = nil
        let engine = try makeEngine(state, health, transport)
        await engine.startHistoryUpload(depth: .all)
        #expect(state.value.historyJob == nil)
        #expect(engine.historyFailure == SyncEngine.historyNoDataFailure)
        #expect(transport.metricUploadCount == 0)
        #expect(!engine.isStartingHistory)
    }

    /// A resume reads chunks only after asking for read access.
    @Test func resumeRequestsHealthAccess() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 20, scope: sleepOnly)
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        #expect(health.authorizationRequests == 1)
        #expect(state.value.historyJob?.status == .completed)
    }

    /// Backgrounding during discovery drops the pending Start.
    @Test func backgroundingDuringDiscoveryDropsTheStart() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        health.earliestSample = calendar.date(byAdding: .day, value: -40, to: now)!
        let gate = TestGate()
        health.onEarliest = { await gate.wait() }
        let engine = try makeEngine(state, health, transport)
        let start = Task { await engine.startHistoryUpload(depth: .all) }
        while health.earliestScopes.isEmpty { await Task.yield() }
        engine.pauseHistoryUpload() // the app moved to the background
        await gate.open()
        await start.value
        #expect(state.value.historyJob == nil)
        #expect(transport.metricUploadCount == 0 && transport.workoutUploadCount == 0)
        #expect(!engine.isStartingHistory && !engine.isUploadingHistory)
        // A Start that stays in the foreground still runs.
        health.onEarliest = nil
        await engine.startHistoryUpload(depth: .all)
        #expect(state.value.historyJob?.status == .completed)
    }

    /// A regular sync cancelled while it waits for the chunk starts nothing.
    @Test func regularSyncCancelledWhileWaitingForAChunkStartsNoRun() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 40, scope: sleepOnly)
        let engine = try makeEngine(state, health, transport)
        final class Box: @unchecked Sendable { var task: Task<SyncOutcome, Never>?; var regularUploads = 0 }
        let box = Box()
        transport.onMetricUploadAsync = { [transport] in
            guard transport.sessions.last??.kind == "history" else { box.regularUploads += 1; return }
            guard box.task == nil else { return }
            let reserved = TestGate()
            await MainActor.run {
                engine.onRegularTurnReserved = { Task { await reserved.open() } }
                box.task = Task { @MainActor in await engine.syncNow() }
            }
            await reserved.wait()
            box.task?.cancel() // e.g. the background task expired
        }
        await engine.resumeHistoryUpload()
        let outcome = await box.task?.value
        #expect(outcome == .cancelled)
        #expect(box.regularUploads == 0)
        #expect(transport.workoutUploadCount == 0)
        #expect(state.value.historyJob?.status == .completed)
    }

    /// Stop saves the cancellation before dropping the replay file.
    @Test func stopKeepsTheReplayFileWhenCancellationCannotBeSaved() async throws {
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        savedJob(state, days: 20, scope: sleepOnly)
        transport.metricErrorsByUpload = [1: .network] // ACK lost: the replay file is the only copy
        let engine = try makeEngine(state, health, transport)
        await engine.resumeHistoryUpload()
        #expect(engine.historyInFlight.load() != nil)
        state.failNextSave = true
        engine.cancelHistoryUpload()
        #expect(engine.historyInFlight.load() != nil)
        #expect(engine.historyFailure?.code == .statePersistence)
        #expect(state.value.historyJob?.status == .paused)
        state.failNextSave = false
        engine.refreshConfiguration()
        engine.cancelHistoryUpload()
        #expect(engine.historyInFlight.load() == nil)
        #expect(state.value.historyJob?.status == .cancelled)
    }

    /// A key-split backfill piece sends only its own keys, although one
    /// HealthKit definition emits menstrual flow and cycle start together.
    @Test func backfillSingletonRetriesSendOnlyTheirKey() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        let day = calendar.date(byAdding: .day, value: -20, to: calendar.startOfDay(for: now))!
        let stamp = formatForServer(day.addingTimeInterval(8 * 3600))
        health.newTypePayload = { _, since, until in
            guard since <= day, day < (until ?? .distantFuture) else { return HealthPayload(metrics: []) }
            return HealthPayload(metrics: [
                .init(name: "menstrual_flow", units: "ordinal", data: [.qty(date: stamp, value: 2, source: "Health")]),
                .init(name: "menstrual_cycle_start", units: "count", data: [.qty(date: stamp, value: 1, source: "Health")]),
            ])
        }
        // Too large whenever both series travel together.
        transport.metricErrorProvider = { payload, _ in
            let names = Set(payload.data.metrics.map(\.name))
            return names.isSuperset(of: ["menstrual_flow", "menstrual_cycle_start"]) ? .http(status: 413, retryAfter: nil) : nil
        }
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport,
                                            groups: Set(MetricGroup.allCases), clock: { self.now })
        _ = await engine.syncNow(reason: .manual)
        let done = try #require(state.value.backfilledTypes)
        #expect(done.isSuperset(of: ["menstrual_flow", "menstrual_cycle_start"]))
        let sent = transport.metricPayloads.map { Set($0.data.metrics.map(\.name)) }
        #expect(sent.contains(["menstrual_flow"]) && sent.contains(["menstrual_cycle_start"]))
    }

    /// A workouts-only first sync offers the history prompt.
    @Test func workoutsOnlyFirstSyncOffersTheHistoryPrompt() {
        var state = SyncPersistedState.empty(fingerprint: "a")
        #expect(!HistoryPromptPolicy.shouldShow(state))
        state.workouts.acceptedAt = Date(timeIntervalSince1970: 1_000)
        #expect(HistoryPromptPolicy.shouldShow(state))
        state.historyPrompt = .dismissed
        #expect(!HistoryPromptPolicy.shouldShow(state))
    }

    /// Exports: one directory per attempt, removed when the export fails.
    @Test func exportAttemptsGetTheirOwnDirectoryAndFailuresLeaveNothing() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let now = Date()
        #expect(HistoryExportWriter.attemptDirectory(base: base, now: now)
                != HistoryExportWriter.attemptDirectory(base: base, now: now))
        let state = InMemoryTestSyncState(), health = makeHealth(), transport = SuccessTestTransport()
        state.value.initialSleepHistoryState = .notRequired
        var reads = 0
        health.historySleep = { _, _, owned in reads += 1; return self.sleepPayload(owned) }
        health.onFetch = { if reads >= 2 { health.fetchError = SyncTransportError.network } }
        let engine = try makeEngine(state, health, transport)
        let directory = HistoryExportWriter.attemptDirectory(base: base)
        await #expect(throws: (any Error).self) {
            _ = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
