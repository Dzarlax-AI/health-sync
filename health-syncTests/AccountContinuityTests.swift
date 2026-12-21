import Foundation
import SwiftData
import Testing
@testable import health_sync

/// A new key of the same profile must not lose or repeat anything; another
/// profile or server must not see any of it. Uses the real stores on disk.
@MainActor
struct AccountContinuityTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)
    private let endpoint = URL(string: "https://health.example.test")!

    @MainActor
    private final class Markers {
        var values: [String: UUID] = [:]
        func check(_ partition: String, _ enrollment: UUID, _ create: Bool) -> Bool {
            guard create else { return values[partition] == enrollment }
            guard values[partition] == nil else { return false }
            values[partition] = enrollment
            return true
        }
    }

    private func config(key: String, endpoint: URL? = nil, scope: String? = nil) -> SyncConfiguration {
        let endpoint = endpoint ?? self.endpoint
        return SyncConfiguration(
            endpoint: endpoint, apiKey: key,
            fingerprint: UserDefaultsSyncConfiguration.fingerprint(endpoint: endpoint, apiKey: key),
            metricGroups: [.vitals, .sleep], workoutsEnabled: true, backgroundEnabled: true, syncOnLaunch: false,
            interval: 60, workoutHRTimeline: false, continuedScope: scope, deviceID: scope == nil ? nil : "device")
    }

    @Test(arguments: ["same profile", "other profile", "other server"])
    func pendingWorkFollowsTheProfileAndNotTheKey(change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "continuity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = config(key: "shared")
        let new = switch change {
        case "same profile": config(key: "hdk_new", scope: old.accountScope)
        case "other profile": config(key: "hdk_other")
        default: config(key: "shared", endpoint: URL(string: "https://other.example.test")!)
        }
        let continues = change == "same profile"

        // A queue, cursors, a held group and a half-finished history upload.
        let stateStore = SyncStateStore(directory: directory)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let scope = HistoryScope(sleep: true, metricGroups: [], workouts: false, workoutHRTimeline: false)
        let chunks = HistoryPlanner.plan(start: calendar.date(byAdding: .day, value: -30, to: day)!, end: day,
                                         scope: scope, calendar: calendar)
        let chunk = try #require(chunks.first)
        var job = HistoryPlanner.job(depth: .oneYear, start: chunk.start, end: day,
                                     scope: scope, calendar: calendar)
        job.status = .paused
        var state = SyncPersistedState.empty(fingerprint: old.accountScope)
        state.credential = old.fingerprint
        state.initialSleepHistoryState = .completed
        state.historyPrompt = nil
        state.enabledMetricGroups = old.metricGroups
        state.workoutsEnabled = true
        state.workoutHRTimeline = false
        state.backfilledTypes = HealthKitBackfill.preexistingKeys
        state.metrics.scannedThrough = now.addingTimeInterval(-9 * 86_400)
        state.metrics.pendingSince = now.addingTimeInterval(-8 * 86_400)
        // The old key was refused, which holds automatic syncs back.
        state.metrics.failure = SyncFailure(.authorization, .authenticationRejected)
        state.metrics.lastAttemptStatus = .error
        state.workouts.pendingSince = now.addingTimeInterval(-5 * 86_400)
        state.workouts.failure = SyncFailure(.transport, .network)
        state.workouts.retryAttempt = 2
        state.workouts.retryAt = now.addingTimeInterval(600)
        state.deferredMetricGroupSince = [MetricGroup.activity.rawValue: now.addingTimeInterval(-20 * 86_400)]
        state.historyJob = job
        try stateStore.save(state)
        let inFlight = HistoryInFlightFileStore(directory: directory.appending(path: "in-flight"))
        let sent = HistoryInFlightRequest(fingerprint: old.accountScope, jobID: job.id, chunk: chunk,
                                          request: .init(method: "POST", path: "/health", headers: [:], body: Data("exact".utf8)),
                                          count: 1)
        try inFlight.save(sent)

        // The sleep journal holds a packet the server has not confirmed.
        let markers = Markers()
        let journal = SleepCandidateJournal(directory: directory.appending(path: "journal"), enroll: markers.check)
        let oldWriter = SleepCandidateAuthorization.automatic(for: old, now: now)
        var ledger = try journal.load(endpoint: old.endpoint, authorization: oldWriter)
        let start = now.addingTimeInterval(-30 * 3600)
        try ledger.collect(.init(queryStart: now.addingTimeInterval(-10 * 86_400), queryEnd: now.addingTimeInterval(86_400), samples: [
            .init(sourceID: "watch", sourceName: "Synthetic",
                  stage: .init(id: "stage", kind: .core, start: start, end: start.addingTimeInterval(7 * 3600)), zone: "UTC")
        ]))
        ledger.deletionEvidence = SleepDeletionEvidence(fingerprint: old.accountScope, now: now)
        #expect(ledger.pending.count == 1)
        ledger.pending[0].hold = .awaitingMode(confirmation: oldWriter.confirmation)
        try journal.save(ledger, endpoint: old.endpoint, authorization: oldWriter)

        let provider = TestSyncConfiguration()
        provider.value = old
        let defaults = UserDefaults(suiteName: "continuity-\(UUID().uuidString)")!
        let container = try ModelContainer(for: SyncHistoryRecord.self, configurations: .init(isStoredInMemoryOnly: true))
        let engine = SyncEngine(configuration: provider, health: EmptyTestHealthData(), transport: SuccessTestTransport(),
                                stateStore: stateStore, defaults: defaults,
                                historyStore: SyncHistoryStore(defaults: defaults, container: container), clock: { self.now })
        engine.historyInFlight = inFlight
        engine.refreshConfiguration()
        let before = try stateStore.load(fingerprint: old.accountScope)
        #expect(before.metrics == state.metrics && before.historyJob == job && inFlight.load() == sent)

        provider.value = new
        engine.refreshConfiguration()

        let after = try stateStore.load(fingerprint: new.accountScope)
        let newWriter = SleepCandidateAuthorization.automatic(for: new, now: now)
        let newLedger = try journal.load(endpoint: new.endpoint, authorization: newWriter)
        if continues {
            var expected = before
            expected.credential = new.fingerprint
            // Only the refusal of the old key is gone; the queue stays.
            expected.metrics.failure = nil
            expected.metrics.lastAttemptStatus = nil
            #expect(after == expected)
            #expect(inFlight.load() == sent)
            #expect(engine.historyJob == job)
            #expect(newWriter.profileID == oldWriter.profileID && newWriter.enrollment == oldWriter.enrollment)
            #expect(newLedger.pending.map(\.packet) == ledger.pending.map(\.packet))
            #expect(newLedger.historyFloor == ledger.historyFloor)
            #expect(newLedger.deletionEvidence?.belongs(to: new.accountScope) == true)
            // The held packet may go out with the new key at once.
            #expect(newLedger.pending[0].canSend(confirmation: newWriter.confirmation, now: now))
        } else {
            #expect(after.metrics.pendingSince != state.metrics.pendingSince && after.metrics.scannedThrough == nil)
            #expect(after.deferredMetricGroupSince == nil && after.historyJob == nil)
            #expect(inFlight.load() == nil && engine.historyJob == nil)
            #expect(newLedger.pending.isEmpty && newLedger.nights.isEmpty)
        }
    }

    @Test func automaticSyncResumesWithTheNewKeyFromTheOldCursor() async throws {
        let state = InMemoryTestSyncState(), health = EmptyTestHealthData(), transport = SuccessTestTransport()
        let provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, provider: provider)
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "d", value: 60, source: "Watch")])]
        transport.metricError = .unauthorized
        _ = await engine.syncNow()
        let pending = try #require(state.value.metrics.pendingSince)
        #expect(state.value.metrics.failure?.code == .authorization)
        _ = await engine.syncNow(reason: .foregroundTimer)
        #expect(transport.metricUploadCount == 1) // Held back until sign-in.

        let old = provider.value
        provider.value = SyncConfiguration(
            endpoint: old.endpoint, apiKey: "hdk_new", fingerprint: "new-key", metricGroups: old.metricGroups,
            workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false, interval: 60,
            workoutHRTimeline: false, continuedScope: old.accountScope)
        transport.metricError = nil
        health.fetches = []
        #expect(engine.lastError != nil)
        engine.refreshConfiguration()
        #expect(engine.lastError == nil) // Before any sync with the new key.
        _ = await engine.syncNow(reason: .foregroundTimer)
        #expect(transport.metricUploadCount == 2)
        #expect(try #require(health.fetches.first).since <= pending)
        #expect(state.value.metrics.pendingSince == nil && state.value.metrics.failure == nil)
        #expect(engine.lastError == nil)
    }
}
