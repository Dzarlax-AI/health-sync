import Foundation
import Testing
@testable import health_sync

@MainActor
private final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
struct SyncReliabilityTests {
    private let day: TimeInterval = 86_400

    @Test func dailyResyncReachesBackToAnOlderGapInsteadOfClearingIt() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 30 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 10 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        let window = DateInterval(start: clock.now.addingTimeInterval(-6 * day), end: clock.now.addingTimeInterval(day))
        _ = await engine.syncFullDays(in: window, reason: .dailyResync)
        let earliest = try #require(health.fetches.map(\.since).min())
        #expect(earliest <= lastAccepted)
        #expect(state.value.fullResyncStart == nil)
        #expect(state.value.metrics.pendingSince == nil)
    }

    @Test func rejectedOrUnconfirmedUploadRetriesInBackgroundAfterAnHour() async throws {
        for error in [SyncTransportError.http(status: 404, retryAfter: nil), .invalidAcknowledgement] {
            let clock = TestClock(Date(timeIntervalSince1970: 10 * day))
            let state = InMemoryTestSyncState()
            let health = EmptyTestHealthData(), transport = SuccessTestTransport()
            health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
            let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
            transport.metricError = error
            _ = await engine.syncNow(reason: .backgroundTask)
            #expect(state.value.metrics.failure?.code == .rejectedAck)
            let retryAt = try #require(state.value.metrics.retryAt)
            #expect(retryAt >= clock.now.addingTimeInterval(SyncEngine.rejectedRetryFloor))
            transport.metricError = nil
            clock.now.addTimeInterval(30 * 60)
            _ = await engine.syncNow(reason: .backgroundTask)
            #expect(transport.metricUploadCount == 1)
            clock.now = retryAt.addingTimeInterval(1)
            #expect(await engine.syncNow(reason: .backgroundTask) == .accepted(points: 1, workouts: 0))
            #expect(transport.metricUploadCount == 2)
            #expect(state.value.metrics.failure == nil)
        }
    }

    @Test func observerBurstAfterACleanSyncIsSkippedForTenMinutes() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 10 * day))
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        #expect(await engine.syncNow(reason: .manual) == .accepted(points: 1, workouts: 0))
        let fetches = health.fetches.count
        clock.now.addTimeInterval(5 * 60)
        #expect(await engine.syncNow(reason: .observer) == .acceptedNoData)
        #expect(await engine.syncNow(reason: .observer) == .acceptedNoData)
        #expect(health.fetches.count == fetches)
        #expect(transport.metricUploadCount == 1)
        clock.now.addTimeInterval(6 * 60)
        #expect(await engine.syncNow(reason: .observer) == .accepted(points: 1, workouts: 0))
        #expect(transport.metricUploadCount == 2)
    }

    @Test func oxygenReadingIsSentRightAfterACleanSync() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 10 * day))
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: InMemoryTestSyncState(), health: health, transport: transport, clock: { clock.now })
        #expect(await engine.syncNow(reason: .manual) == .accepted(points: 1, workouts: 0))
        clock.now.addTimeInterval(60)
        #expect(await engine.syncNow(reason: .observer) == .acceptedNoData)
        #expect(await engine.syncNow(reason: .oxygenObserver) == .accepted(points: 1, workouts: 0))
        #expect(transport.metricUploadCount == 2)
    }

    @Test func oxygenWakeCountsEachReadingOnce() async throws {
        let name = "oxygen-wake-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 10 * day)
        // The store keeps readings in the order they were saved, whatever their dates.
        var stored = 1
        func wake(at now: Date) async -> Bool {
            await OxygenWakeMark(defaults: defaults, now: now).hasNewReading { since, anchor in
                #expect(since == start.addingTimeInterval(-day))
                let seen = anchor.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
                return (stored > seen, Data(String(stored).utf8))
            }
        }
        let mark = OxygenWakeMark(defaults: defaults)
        #expect(await wake(at: start))
        mark.syncEnded(.acceptedNoData, reason: .oxygenObserver)
        #expect(await !wake(at: start.addingTimeInterval(60)))
        stored = 2 // a late reading, older than the known one
        #expect(await wake(at: start.addingTimeInterval(120)))
        mark.syncEnded(.accepted(points: 1, workouts: 0), reason: .oxygenObserver)
        #expect(await !wake(at: start.addingTimeInterval(180)))
    }

    @Test func oxygenWakeStaysPendingUntilASyncTakesTheReading() async throws {
        let name = "oxygen-wake-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mark = OxygenWakeMark(defaults: defaults)
        func wake(added: Bool) async -> Bool { await mark.hasNewReading { _, _ in (added, Data("1".utf8)) } }
        #expect(await wake(added: true))
        mark.syncEnded(.cancelled, reason: .oxygenObserver) // iOS ended the run early
        #expect(await wake(added: false))
        mark.syncEnded(.acceptedNoData, reason: .observer) // may be a run skipped after a recent sync
        #expect(await wake(added: false))
        mark.syncEnded(.accepted(points: 1, workouts: 0), reason: .backgroundTask)
        #expect(await !wake(added: false))
    }

    @Test func oxygenWakeOfALockedPhoneIsNotLost() async throws {
        let name = "oxygen-wake-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mark = OxygenWakeMark(defaults: defaults)
        #expect(await mark.hasNewReading { _, _ in throw CocoaError(.fileReadNoPermission) })
        // The mark did not move: the reading is still new after the unlock.
        #expect(await mark.hasNewReading { _, anchor in (anchor == nil, Data("1".utf8)) })
        mark.syncEnded(.accepted(points: 1, workouts: 0), reason: .oxygenObserver)
        #expect(await !mark.hasNewReading { _, anchor in (anchor == nil, Data("1".utf8)) })
    }

    @Test func observerIsNotSkippedWhilePreviousSyncFailed() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 10 * day))
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        #expect(await engine.syncNow(reason: .manual) == .accepted(points: 1, workouts: 0))
        transport.metricError = .network
        clock.now.addTimeInterval(60)
        _ = await engine.syncNow(reason: .manual)
        transport.metricError = nil
        clock.now = try #require(state.value.metrics.retryAt).addingTimeInterval(1)
        #expect(await engine.syncNow(reason: .observer) == .accepted(points: 1, workouts: 0))
    }

    @Test func observerBurstDuringAPassQueuesExactlyOneFollowUp() async throws {
        let state = InMemoryTestSyncState()
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport)
        var observers: [Task<SyncOutcome, Never>] = []
        var first = true
        health.onFetch = {
            guard first else { return }
            first = false
            for _ in 0..<3 { observers.append(Task { await engine.syncNow(reason: .observer) }) }
            for _ in 0..<20 { await Task.yield() }
        }
        _ = await engine.syncNow(reason: .manual)
        for observer in observers { _ = await observer.value }
        #expect(observers.count == 3)
        #expect(health.fetches.count == 2)
        #expect(transport.metricUploadCount == 2)
    }

    @Test func expiredGapRecoveryResumesAfterTheLastUploadedDay() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 30 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 10 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        // iOS expires the background task while the third day is uploading.
        transport.onMetricUploadAsync = {
            if transport.metricUploadCount == 3 { await engine.cancelCurrentSync() }
        }
        let window = DateInterval(start: clock.now.addingTimeInterval(-6 * day), end: clock.now.addingTimeInterval(day))
        #expect(await engine.syncFullDays(in: window, reason: .dailyResync) == .cancelled)
        #expect(transport.metricUploadCount == 3)
        #expect(state.value.fullResyncProgress?.nextDay == Date(timeIntervalSince1970: 13 * day))
        transport.onMetricUploadAsync = nil
        let firstRunFetches = health.fetches.count
        _ = await engine.syncNow(reason: .backgroundTask)
        let resumed = health.fetches.dropFirst(firstRunFetches)
        #expect(resumed.first?.since == Date(timeIntervalSince1970: 13 * day))
        // 10…30 plus the partial current day: 21 chunks, each uploaded once.
        #expect(transport.metricUploadCount == 21)
        #expect(transport.sessions.last??.total == 18)
        #expect(state.value.fullResyncStart == nil)
        #expect(state.value.fullResyncProgress == nil)
    }

    @Test func delayedReplayOfAnOldIntervalDoesNotSkipTheDaysAfterIt() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 20 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 10 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        let historical = DateInterval(start: Date(timeIntervalSince1970: 12 * day), end: Date(timeIntervalSince1970: 13 * day))
        _ = await engine.syncFullDays(in: historical, reason: .dailyResync)
        #expect(state.value.fullResyncStart == nil)
        let replayFetches = health.fetches.count
        clock.now.addTimeInterval(60)
        _ = await engine.syncNow(reason: .backgroundTask)
        let next = try #require(health.fetches.dropFirst(replayFetches).first)
        #expect(next.since <= historical.end)
    }

    @Test func oversizedMetricsUploadIsSplitByDayAndAStuckDayIsRetriedLater() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 10 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 7 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        let tooLarge = SyncTransportError.http(status: 413, retryAfter: nil)
        // The whole window is too large, and so is one single day (8→9).
        transport.metricErrorsByUpload = [1: tooLarge, 3: tooLarge]
        let outcome = await engine.syncNow(reason: .backgroundTask)
        // The rejected day is not counted as uploaded.
        #expect(outcome == .accepted(points: 3, workouts: 0))
        // One rejected window plus four per-day chunks (7, 8, 9, partial 10).
        #expect(transport.metricUploadCount == 5)
        let skipped = try #require(state.value.oversizedMetrics)
        #expect(skipped.days == [DateInterval(start: Date(timeIntervalSince1970: 8 * day), end: Date(timeIntervalSince1970: 9 * day))])
        // The skip stays visible without blocking newer metrics.
        #expect(state.value.metrics.failure?.code == .rejectedAck)
        #expect(state.value.metrics.retryAt == nil)
        #expect(state.value.metrics.pendingSince == nil)
        #expect(state.value.fullResyncStart == nil)
        clock.now.addTimeInterval(30 * 60)
        #expect(await engine.syncNow(reason: .backgroundTask) == .accepted(points: 1, workouts: 0))
        #expect(transport.metricUploadCount == 6)
        #expect(state.value.metrics.failure?.code == .rejectedAck)
        // After the backoff the skipped day is retried on its own.
        clock.now = skipped.retryAt.addingTimeInterval(1)
        let before = health.fetches.count
        _ = await engine.syncNow(reason: .backgroundTask)
        #expect(health.fetches.dropFirst(before).first?.since == Date(timeIntervalSince1970: 8 * day))
        #expect(transport.metricUploadCount == 8)
        #expect(state.value.oversizedMetrics == nil)
        #expect(state.value.metrics.failure == nil)
    }

    @Test func oversizedSleepChunkKeepsInitialSleepHistoryPending() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 200 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 105 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .pending
        state.value.enabledMetricGroups = [.sleep]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, groups: [.sleep], clock: { clock.now })
        transport.metricErrorsByUpload = [1: .http(status: 413, retryAfter: nil)]
        let window = DateInterval(start: clock.now.addingTimeInterval(-2 * day), end: clock.now.addingTimeInterval(day))
        _ = await engine.syncFullDays(in: window, reason: .dailyResync)
        #expect(transport.metricUploadCount == 1)
        #expect(state.value.initialSleepHistoryState == .pending)
        #expect(state.value.oversizedMetrics?.sleep.count == 1)
        #expect(state.value.metrics.failure?.code == .rejectedAck)
    }

    @Test func resumedResyncUploadsSleepAfterTheTimeItWasActuallyRead() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 30 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 29 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.sleep, .vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, groups: [.sleep, .vitals], clock: { clock.now })
        transport.onMetricUploadAsync = {
            if transport.metricUploadCount == 1 { await engine.cancelCurrentSync() }
        }
        let firstRead = clock.now
        // A daily resync ends at tomorrow's midnight, after "now".
        let window = DateInterval(start: Date(timeIntervalSince1970: 29 * day), end: Date(timeIntervalSince1970: 31 * day))
        #expect(await engine.syncFullDays(in: window, reason: .dailyResync) == .cancelled)
        #expect(state.value.fullResyncProgress?.sleepUploadedThrough == firstRead)
        transport.onMetricUploadAsync = nil
        clock.now.addTimeInterval(3 * day)
        let before = health.fetches.count
        _ = await engine.syncNow(reason: .backgroundTask)
        let sleep = try #require(health.fetches.dropFirst(before).first { $0.groups == [.sleep] })
        #expect(sleep.since <= firstRead)
        #expect(sleep.until == window.end)
    }

    @Test func groupEnabledDuringAnInterruptedResyncGetsItsBackfill() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 30 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 10 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, provider: provider, clock: { clock.now })
        transport.onMetricUploadAsync = {
            if transport.metricUploadCount == 19 { await engine.cancelCurrentSync() }
        }
        let window = DateInterval(start: clock.now.addingTimeInterval(-6 * day), end: clock.now.addingTimeInterval(day))
        _ = await engine.syncFullDays(in: window, reason: .dailyResync)
        #expect(state.value.fullResyncProgress?.nextDay == Date(timeIntervalSince1970: 29 * day))
        transport.onMetricUploadAsync = nil
        provider.value = SyncConfiguration(endpoint: provider.value.endpoint, apiKey: provider.value.apiKey,
                                           fingerprint: provider.value.fingerprint, metricGroups: [.vitals, .activity],
                                           workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false,
                                           interval: 60, workoutHRTimeline: false)
        let before = health.fetches.count
        _ = await engine.syncNow(reason: .backgroundTask)
        let resumed = try #require(health.fetches.dropFirst(before).first)
        #expect(resumed.groups == [.vitals, .activity])
        #expect(resumed.since <= clock.now.addingTimeInterval(-3 * day))
        #expect(state.value.fullResyncStart == nil)
    }

    @Test func repeatedUnlockRecoveryOfTheSameIntervalDoesNotRewindProgress() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 30 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastAccepted = Date(timeIntervalSince1970: 10 * day)
        state.value.metrics.acceptedAt = lastAccepted
        state.value.metrics.scannedThrough = lastAccepted
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        var cancelAt = 5
        transport.onMetricUploadAsync = {
            if transport.metricUploadCount == cancelAt { await engine.cancelCurrentSync() }
        }
        let window = DateInterval(start: Date(timeIntervalSince1970: 12 * day), end: Date(timeIntervalSince1970: 31 * day))
        _ = await engine.syncFullDays(in: window, reason: .dailyResync)
        #expect(state.value.fullResyncProgress?.nextDay == Date(timeIntervalSince1970: 15 * day))
        cancelAt = 6
        let before = health.fetches.count
        _ = await engine.syncFullDays(in: window, reason: .dailyResync)
        #expect(health.fetches.dropFirst(before).first?.since == Date(timeIntervalSince1970: 15 * day))
        #expect(state.value.fullResyncProgress?.nextDay == Date(timeIntervalSince1970: 16 * day))
    }

    @Test func replayOlderThanTheCursorDoesNotMoveItBack() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 20 * day + 3600))
        let state = InMemoryTestSyncState()
        let lastScanned = Date(timeIntervalSince1970: 20 * day)
        state.value.metrics.acceptedAt = lastScanned
        state.value.metrics.scannedThrough = lastScanned
        state.value.initialSleepHistoryState = .notRequired
        state.value.enabledMetricGroups = [.vitals]
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, clock: { clock.now })
        let historical = DateInterval(start: Date(timeIntervalSince1970: 12 * day), end: Date(timeIntervalSince1970: 13 * day))
        _ = await engine.syncFullDays(in: historical, reason: .dailyResync)
        #expect(state.value.fullResyncStart == nil)
        #expect(state.value.metrics.scannedThrough == lastScanned)
    }
}
