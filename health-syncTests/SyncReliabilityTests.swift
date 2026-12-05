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

    @Test func oversizedMetricsUploadIsSplitByDayAndAStuckDayIsSkipped() async throws {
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
        #expect(outcome == .accepted(points: 3, workouts: 0))
        // One rejected window plus four per-day chunks (7, 8, 9, partial 10).
        #expect(transport.metricUploadCount == 5)
        #expect(state.value.metrics.failure == nil)
        #expect(state.value.metrics.retryAt == nil)
        #expect(state.value.metrics.pendingSince == nil)
        #expect(state.value.fullResyncStart == nil)
        // Newer metrics are no longer blocked behind the oversized window.
        clock.now.addTimeInterval(60 * 60)
        #expect(await engine.syncNow(reason: .backgroundTask) == .accepted(points: 1, workouts: 0))
        #expect(transport.metricUploadCount == 6)
        let last = try #require(health.fetches.last)
        #expect(last.since >= clock.now.addingTimeInterval(-2 * day))
    }
}
