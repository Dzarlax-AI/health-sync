import Foundation
import SwiftData
@testable import health_sync

@MainActor
final class TestSyncConfiguration: SyncConfigurationProviding {
    var value = SyncConfiguration(endpoint: URL(string: "https://example.test")!, apiKey: "test-key", fingerprint: "test-account", metricGroups: [.vitals], workoutsEnabled: false, backgroundEnabled: true, syncOnLaunch: false, interval: 60, workoutHRTimeline: false)
    var readError: APIKeyError?
    var viewerOnly: Bool { value.viewerOnly }
    func snapshot() throws -> SyncConfiguration { if let readError { throw readError }; return value }
}

final class EmptyTestHealthData: HealthDataFetching, @unchecked Sendable {
    struct Fetch { let groups: Set<MetricGroup>; let since: Date; let until: Date? }
    var fetches: [Fetch] = []
    var cancelCount = 0
    var onFetch: (() async -> Void)?
    var fetchError: Error?
    var metrics: [MetricData] = []
    var nightSleepCoverage: [NightSleepCoverage] = []
    var sleepPeriodCoverage: [SleepPeriodCoverage] = []
    var completedSleepEpisodes: [CompletedSleepEpisode] = []
    var workouts: [WorkoutItem] = []
    var candidateCapture: SleepCandidateCapture?
    var candidateFetchCount = 0
    var workoutFetches: [(Date, Date?)] = []
    var workoutHRFlags: [Bool] = []
    /// Workouts per fetch window; `workouts` by default.
    var workoutsProvider: ((Date, Date?) -> [WorkoutItem])?
    var onWorkoutFetch: ((Int) async -> Void)?
    struct NewTypeFetch { let keys: Set<String>; let since: Date; let until: Date? }
    var newTypeFetches: [NewTypeFetch] = []
    var newTypeMetrics: [MetricData] = []
    var newTypeError: Error?
    func fetchNewTypes(keys: Set<String>, since: Date, until: Date?) async throws -> HealthPayload {
        newTypeFetches.append(.init(keys: keys, since: since, until: until))
        if let newTypeError { throw newTypeError }
        if let newTypePayload { return newTypePayload(keys, since, until) }
        return HealthPayload(metrics: newTypeMetrics)
    }
    struct HistorySleepFetch: Equatable { let since: Date; let until: Date; let owned: ClosedRange<String> }
    var historySleepFetches: [HistorySleepFetch] = []
    /// Builds the sleep payload of one history chunk; empty by default.
    var historySleep: ((Date, Date, ClosedRange<String>) -> HealthPayload)?
    /// Builds the metrics payload of `fetchNewTypes`; `newTypeMetrics` by default.
    var newTypePayload: ((Set<String>, Date, Date?) -> HealthPayload)?
    var earliestSample: Date?
    var earliestError: Error?
    var earliestScopes: [HistoryScope] = []
    var onEarliest: (() async -> Void)?
    /// The time zone of every history read, in call order.
    var historyTimeZones: [String] = []
    struct HistoryMetricsFetch { let groups: Set<MetricGroup>; let since: Date; let until: Date }
    var historyMetricsFetches: [HistoryMetricsFetch] = []
    var historyWorkoutFetches: [(Date, Date)] = []
    func fetchHistorySleep(since: Date, until: Date, publishWakeDates: ClosedRange<String>,
                           timeZone: TimeZone) async throws -> HealthPayload {
        historySleepFetches.append(.init(since: since, until: until, owned: publishWakeDates))
        historyTimeZones.append(timeZone.identifier)
        if let fetchError { throw fetchError }
        return historySleep?(since, until, publishWakeDates) ?? HealthPayload(metrics: [])
    }
    func fetchHistoryMetrics(groups: Set<MetricGroup>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload {
        historyMetricsFetches.append(.init(groups: groups, since: since, until: until))
        historyTimeZones.append(timeZone.identifier)
        return try await fetchMetrics(groups: groups, since: since, until: until)
    }
    func fetchHistoryWorkouts(since: Date, until: Date, includeHRTimeline: Bool) async throws -> [WorkoutItem] {
        historyWorkoutFetches.append((since, until))
        return try await fetchWorkouts(since: since, until: until, includeHRTimeline: includeHRTimeline)
    }
    func earliestSampleDate(scope: HistoryScope) async throws -> Date? {
        earliestScopes.append(scope)
        if let onEarliest { await onEarliest() }
        if let earliestError { throw earliestError }
        if requiresAuthorization && authorizationRequests == 0 { return nil }
        return earliestSample
    }
    /// Simulates HealthKit before read access: no samples, no error.
    var requiresAuthorization = false
    var authorizationRequests = 0
    var onAuthorization: (() async -> Void)?
    func requestAuthorization() async throws { authorizationRequests += 1; await onAuthorization?() }
    /// The sleep census of the export manifest.
    var sleepCensus: [String: [String: [String: Int]]] = [:]
    func sleepSourceCensus(since: Date, until: Date, timeZone: TimeZone) async throws -> [String: [String: [String: Int]]] {
        sleepCensus
    }
    /// Whether HealthKit would still show its prompt (`authorizationRequestNeeded`).
    var authorizationNeeded = false
    var onAuthorizationStatus: (() async -> Void)?
    func authorizationRequestNeeded() async -> Bool { await onAuthorizationStatus?(); return authorizationNeeded }
    /// Builds the `fetchMetrics` payload per call; the fixed fields by default.
    var metricsPayload: ((Set<MetricGroup>, Date, Date?) -> HealthPayload)?
    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?) async throws -> HealthPayload {
        fetches.append(.init(groups: groups, since: since, until: until))
        if let onFetch { await onFetch() }
        if let fetchError { throw fetchError }
        if let metricsPayload { return metricsPayload(groups, since, until) }
        return HealthPayload(
            metrics: metrics,
            nightSleepCoverage: nightSleepCoverage,
            sleepPeriodCoverage: sleepPeriodCoverage,
            completedSleepEpisodes: completedSleepEpisodes
        )
    }
    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?,
                      candidateBundles: Set<String>) async throws -> HealthPayload {
        candidateFetchCount += 1
        let legacy = try await fetchMetrics(groups: groups, since: since, until: until)
        return HealthPayload(metrics: legacy.data.metrics, nightSleepCoverage: legacy.data.nightSleepCoverage ?? [],
                             sleepPeriodCoverage: legacy.data.sleepPeriodCoverage ?? [],
                             completedSleepEpisodes: legacy.data.completedSleepEpisodes ?? [],
                             sleepCandidateCapture: candidateCapture)
    }

    func fetchWorkouts(since: Date, until: Date?, includeHRTimeline: Bool) async throws -> [WorkoutItem] {
        workoutFetches.append((since, until))
        workoutHRFlags.append(includeHRTimeline)
        if let onWorkoutFetch { await onWorkoutFetch(workoutFetches.count) }
        return workoutsProvider?(since, until) ?? workouts
    }
    func cancelActiveQueries() async { cancelCount += 1 }
}

final class SuccessTestTransport: SyncTransport, SyncRequestExporting, @unchecked Sendable {
    /// Every prepared request body sent, in order (lost-ACK replay checks).
    var sentBodies: [Data] = []
    private var preparedMetrics: [String: (HealthPayload, SyncUploadSession?)] = [:]
    private var preparedWorkouts: [String: WorkoutsPayload] = [:]
    private static func key(_ request: ExportedSyncRequest) -> String {
        request.headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
            + "|" + request.body.base64EncodedString()
    }
    func exportMetricsRequest(_ payload: HealthPayload, configuration: SyncConfiguration,
                              session: SyncUploadSession?) async throws -> ExportedSyncRequest {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.userInfo[healthMetricsContractCodingKey] = true
        var headers = ["Content-Type": "application/json", "X-Health-Metrics-Contract": "2"]
        if let session {
            headers["X-Sync-Session"] = session.id
            headers["X-Sync-Session-Total"] = String(session.total)
            headers["X-Sync-Chunk"] = session.chunk.map(String.init)
            headers["X-Sync-Kind"] = session.kind
        }
        let request = ExportedSyncRequest(method: "POST", path: "/health", headers: headers,
                                          body: try encoder.encode(payload))
        preparedMetrics[Self.key(request)] = (payload, session)
        return request
    }
    func exportWorkoutsRequest(_ payload: WorkoutsPayload, configuration: SyncConfiguration) throws -> ExportedSyncRequest {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let request = ExportedSyncRequest(method: "POST", path: "/health/workouts",
                                          headers: ["Content-Type": "application/json"], body: try encoder.encode(payload))
        preparedWorkouts[Self.key(request)] = payload
        return request
    }
    func sendPreparedMetrics(_ request: ExportedSyncRequest, configuration: SyncConfiguration) async throws -> TransportReceipt {
        sentBodies.append(request.body)
        guard let (payload, session) = preparedMetrics[Self.key(request)] else { throw SyncTransportError.configuration }
        return try await uploadMetrics(payload, configuration: configuration, session: session)
    }
    func sendPreparedWorkouts(_ request: ExportedSyncRequest, expected: Int,
                              configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt {
        sentBodies.append(request.body)
        guard let payload = preparedWorkouts[Self.key(request)] else { throw SyncTransportError.configuration }
        let receipt = try await uploadWorkouts(payload, configuration: configuration)
        // As the production sender: the acknowledged count must match.
        guard receipt.failed == 0, receipt.ingested == expected else { throw SyncTransportError.partialAcknowledgement }
        return receipt
    }
    var metricError: SyncTransportError?
    var workoutError: SyncTransportError?
    var validationError: SyncTransportError?
    var metricUploadCount = 0
    var metricPayloads: [HealthPayload] = []
    var onMetricUpload: (() -> Void)?
    var onMetricUploadAsync: (() async -> Void)?
    var sessions: [SyncUploadSession?] = []
    /// Errors for specific uploads, keyed by the 1-based upload number.
    var metricErrorsByUpload: [Int: SyncTransportError] = [:]
    /// Per-request error, e.g. HTTP 413 for payloads above a size.
    var metricErrorProvider: ((HealthPayload, SyncUploadSession?) -> SyncTransportError?)?
    var workoutUploadCount = 0
    /// The acknowledgement; by default a history-capable server that echoes
    /// the request's `X-Sync-Kind` as `sync_kind`.
    var receiptProvider: ((HealthPayload, SyncUploadSession?) -> TransportReceipt)?
    func uploadMetrics(_ payload: HealthPayload, configuration: SyncConfiguration, session: SyncUploadSession?) async throws -> TransportReceipt { metricUploadCount += 1; metricPayloads.append(payload); sessions.append(session); onMetricUpload?(); if let onMetricUploadAsync { await onMetricUploadAsync() }; if let metricError { throw metricError }; if let error = metricErrorsByUpload[metricUploadCount] { throw error }; if let error = metricErrorProvider?(payload, session) { throw error }; return receiptProvider?(payload, session) ?? .init(id: 1, syncKind: session?.kind) }
    var workoutPayloads: [WorkoutsPayload] = []
    var workoutErrorProvider: ((WorkoutsPayload) -> SyncTransportError?)?
    func uploadWorkouts(_ payload: WorkoutsPayload, configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt { workoutUploadCount += 1; workoutPayloads.append(payload); if let workoutError { throw workoutError }; if let error = workoutErrorProvider?(payload) { throw error }; return .init(id: 1, ingested: payload.data.workouts.count, failed: 0) }
    func validate(configuration: SyncConfiguration) async throws {
        if let validationError { throw validationError }
    }
}

final class InMemoryTestSyncState: SyncStateStoring {
    var value = SyncPersistedState.empty(fingerprint: "test-account")
    var failSaveNumber: Int?
    var failNextSave = false
    private var saveCount = 0
    func load(fingerprint: String) throws -> SyncPersistedState { value.fingerprint == fingerprint ? value : .empty(fingerprint: fingerprint) }
    func save(_ state: SyncPersistedState) throws {
        saveCount += 1
        if failNextSave || saveCount == failSaveNumber { throw TestStateError.write }
        value = state
    }
}

enum TestStateError: Error { case write }

@MainActor
func makeTestSyncEngine(state: InMemoryTestSyncState? = nil, health: EmptyTestHealthData = .init(), transport: SuccessTestTransport = .init(), workoutsEnabled: Bool = false, groups: Set<MetricGroup> = [.vitals], provider: TestSyncConfiguration? = nil, backgroundEnabled: Bool = true, candidateDelivery: SleepCandidateDelivery? = nil, clock: (() -> Date)? = nil, defaults injectedDefaults: UserDefaults? = nil) throws -> SyncEngine {
    let defaults = injectedDefaults ?? UserDefaults(suiteName: "health-sync-engine-tests-\(UUID().uuidString)")!
    let container = try ModelContainer(for: SyncHistoryRecord.self, configurations: .init(isStoredInMemoryOnly: true))
    let config = provider ?? TestSyncConfiguration()
    config.value = SyncConfiguration(endpoint: URL(string: "https://example.test")!, apiKey: "test-key", fingerprint: "test-account", metricGroups: groups, workoutsEnabled: workoutsEnabled, backgroundEnabled: backgroundEnabled, syncOnLaunch: false, interval: 60, workoutHRTimeline: false)
    return SyncEngine(configuration: config, health: health, transport: transport, stateStore: state ?? InMemoryTestSyncState(), defaults: defaults, historyStore: SyncHistoryStore(defaults: defaults, container: container), clock: clock ?? { Date(timeIntervalSince1970: 1_000) }, candidateDelivery: candidateDelivery)
}
