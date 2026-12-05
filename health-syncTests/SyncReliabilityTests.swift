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
}
