import Foundation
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
        #expect(sessions.allSatisfy { $0.total == job.totalChunks && $0.kind == "history" })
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

        let chunksA = transportA.sessions.map { $0!.chunk! }
        let chunksB = transportB.sessions.map { $0!.chunk! }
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
        #expect(HistoryPlanner.split(pieces[0], calendar: calendar) == nil)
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
        // The failed window is fetched again; the accepted one is not.
        #expect(health.workoutFetches.count == 4)
        #expect(health.workoutFetches[1].0 == health.workoutFetches[2].0)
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
        #expect(job.incompleteDates == ["\(HistoryPlanner.wakeDate(badDay, calendar: calendar)) workouts"])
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
