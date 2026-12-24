import Foundation

/// The independently selectable data families. The default configuration sends
/// every family; disabling a family never discards its persisted catch-up
/// boundary.
enum MetricGroup: String, CaseIterable, Codable, Sendable, Hashable {
    case vitals
    case activity
    case sleep
    case other
}

enum SyncStatus: String, Codable, Sendable, Equatable {
    case notConfigured
    case noData
    case sending
    case accepted
    case partial
    case retryPending
    case error
    case disabled
}

enum SyncPrimaryAction: Sendable, Equatable {
    case configure
    case sync
    case retry
}

struct SyncFailure: Codable, Sendable, Equatable {
    enum Code: String, Codable, Sendable {
        case configuration
        case authorization
        case transport
        case rejectedAck
        case partialAck
        case statePersistence
        case healthData
        case locked
        case credentialsUnavailable
        case cancelled
    }

    let code: Code
    /// This is deliberately suitable for UI/history only. It must never
    /// contain a request body, API key, or endpoint query string.
    let message: String
}

struct SyncChannelSnapshot: Codable, Sendable, Equatable {
    let status: SyncStatus
    let lastAcceptedAt: Date?
    let pendingSince: Date?
    let retryAt: Date?
    let acceptedCount: Int
    let failure: SyncFailure?

    static let idle = SyncChannelSnapshot(
        status: .noData, lastAcceptedAt: nil, pendingSince: nil,
        retryAt: nil, acceptedCount: 0, failure: nil
    )
}

struct SyncUIState: Sendable, Equatable {
    let status: SyncStatus
    let metrics: SyncChannelSnapshot
    let workouts: SyncChannelSnapshot
    let primaryAction: SyncPrimaryAction
    let canSync: Bool
}

enum SyncReason: Sendable, Equatable {
    case manual
    case foregroundTimer
    case appActivation
    case backgroundTask
    case observer
    /// A new oxygen reading: the server tells about a drop as soon as it has the reading,
    /// so this wake is not skipped after a recent sync.
    case oxygenObserver
    case dailyResync

    var mayRequestAuthorization: Bool {
        self == .manual || self == .appActivation
    }

    var bypassesRetryDelay: Bool { self == .manual }
}

enum SyncOutcome: Sendable, Equatable {
    case accepted(points: Int, workouts: Int)
    case acceptedNoData
    case partial(accepted: Int, failed: SyncFailure)
    case deferred(SyncFailure)
    case disabled
    case locked
    case cancelled
    case alreadyRunning

    var wasAccepted: Bool {
        switch self {
        case .accepted, .acceptedNoData: return true
        default: return false
        }
    }

    /// Whether something new may be on the server. A sync that failed or stopped may
    /// have sent a part before that, so only a sync that sent nothing for sure is false.
    var mayHaveReachedServer: Bool {
        switch self {
        case .disabled, .locked: return false
        case .deferred(let failure): return failure.code != .locked && failure.code != .credentialsUnavailable
        default: return true
        }
    }

    var needsUnlockRetry: Bool {
        switch self {
        case .locked: return true
        case .deferred(let failure), .partial(_, let failure):
            return failure.code == .locked || failure.code == .credentialsUnavailable
        default: return false
        }
    }
}

enum ConnectionTestResult: Sendable, Equatable {
    case accepted
    case failed(SyncFailure)
}

struct SyncConfiguration: Sendable, Equatable {
    let endpoint: URL
    let apiKey: String
    /// Which server and key requests use. Changes with every new key and
    /// guards requests in flight. Saved state belongs to `accountScope`.
    let fingerprint: String
    let metricGroups: Set<MetricGroup>
    let workoutsEnabled: Bool
    let backgroundEnabled: Bool
    let syncOnLaunch: Bool
    let interval: TimeInterval
    let workoutHRTimeline: Bool
    /// View only: nothing is read from HealthKit and nothing is uploaded.
    var viewerOnly = false
    /// Set only when the key continues the state of an earlier key.
    var continuedScope: String? = nil
    /// The server's id of this device, when the key is a device key.
    var deviceID: String? = nil

    /// Whose saved state this is: cursors, the unsent queue, the sleep journal
    /// and the history upload. Survives a new key of the same profile.
    var accountScope: String { continuedScope ?? fingerprint }
}

@MainActor
protocol SyncConfigurationProviding: AnyObject {
    func snapshot() throws -> SyncConfiguration
    /// Known even while the account is incomplete or the key is unreadable.
    var viewerOnly: Bool { get }
}

protocol HealthDataFetching: Sendable {
    func requestAuthorization() async throws
    /// Returns the exact ingestion payload so source-owned annotations, such
    /// as night-sleep coverage, travel with the samples that justify them.
    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?) async throws -> HealthPayload
    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?,
                      candidateBundles: Set<String>) async throws -> HealthPayload
    func fetchWorkouts(since: Date, until: Date?, includeHRTimeline: Bool) async throws -> [WorkoutItem]
    /// Fetches only the named metrics, for the one-time history backfill.
    func fetchNewTypes(keys: Set<String>, since: Date, until: Date?) async throws -> HealthPayload
    func cancelActiveQueries() async
    /// One deep-history sleep chunk: candidates off, no empty periods, only
    /// the owned wake dates, read over the chunk widened until the sessions
    /// at its edges close, classified in the job's time zone.
    func fetchHistorySleep(since: Date, until: Date, publishWakeDates: ClosedRange<String>,
                           timeZone: TimeZone) async throws -> HealthPayload
    /// One history metrics chunk: records owned by start instant in
    /// `[since, until)`, hourly buckets by hour start, in the job's time zone.
    func fetchHistoryMetrics(groups: Set<MetricGroup>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload
    /// A history metrics piece split by metric: reads only the types behind
    /// `keys` (the caller still restricts the result to `keys`).
    func fetchHistoryMetrics(groups: Set<MetricGroup>, keys: Set<String>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload
    /// Debug census for the export manifest: sleep samples in `[since, until)`
    /// per source bundle, year (`yyyy` in `timeZone`) and sleep value name.
    func sleepSourceCensus(since: Date, until: Date, timeZone: TimeZone) async throws -> [String: [String: [String: Int]]]
    /// One history workouts chunk: workouts owned by start instant.
    func fetchHistoryWorkouts(since: Date, until: Date, includeHRTimeline: Bool) async throws -> [WorkoutItem]
    /// The earliest stored sample of every type a history run of this scope
    /// reads. Throws instead of returning a later date on failure.
    func earliestSampleDate(scope: HistoryScope) async throws -> Date?
    /// True while HealthKit would still show its read-access prompt.
    func authorizationRequestNeeded() async -> Bool
}

extension HealthDataFetching {
    func fetchHistorySleep(since: Date, until: Date, publishWakeDates: ClosedRange<String>,
                           timeZone: TimeZone) async throws -> HealthPayload {
        HealthPayload(metrics: [])
    }

    func fetchHistoryMetrics(groups: Set<MetricGroup>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups, since: since, until: until)
    }

    func fetchHistoryMetrics(groups: Set<MetricGroup>, keys: Set<String>, since: Date, until: Date,
                             timeZone: TimeZone) async throws -> HealthPayload {
        try await fetchHistoryMetrics(groups: groups, since: since, until: until, timeZone: timeZone)
    }

    func sleepSourceCensus(since: Date, until: Date, timeZone: TimeZone) async throws -> [String: [String: [String: Int]]] {
        [:]
    }

    func fetchHistoryWorkouts(since: Date, until: Date, includeHRTimeline: Bool) async throws -> [WorkoutItem] {
        try await fetchWorkouts(since: since, until: until, includeHRTimeline: includeHRTimeline)
    }

    func earliestSampleDate(scope: HistoryScope) async throws -> Date? { nil }

    func authorizationRequestNeeded() async -> Bool { false }

    func fetchNewTypes(keys: Set<String>, since: Date, until: Date?) async throws -> HealthPayload {
        HealthPayload(metrics: [])
    }

    func fetchMetrics(groups: Set<MetricGroup>, since: Date, until: Date?,
                      candidateBundles: Set<String>) async throws -> HealthPayload {
        try await fetchMetrics(groups: groups, since: since, until: until)
    }
}

protocol SleepCandidateUploading: Sendable {
    func uploadSleepCandidates(_ packet: SleepCandidatePacket,
                               configuration: SyncConfiguration) async throws -> TransportReceipt
}

enum SleepCandidateAcknowledgementError: Error, Equatable {
    case missing
    case mismatched
}

protocol SyncTransport: Sendable {
    func uploadMetrics(_ payload: HealthPayload, configuration: SyncConfiguration,
                       session: SyncUploadSession?) async throws -> TransportReceipt
    func uploadWorkouts(_ payload: WorkoutsPayload, configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt
    func validate(configuration: SyncConfiguration) async throws
}

struct SyncUploadSession: Sendable, Equatable {
    let id: String
    let total: Int
    /// `X-Sync-Chunk`: the history chunk number. A repeated chunk (lost
    /// acknowledgement, resume) keeps its number.
    var chunk: Int? = nil
    /// `X-Sync-Kind`; `"history"` marks deep-history uploads, which the
    /// server records in `health_records.processing_kind`.
    var kind: String? = nil
}

struct TransportReceipt: Sendable, Equatable {
    let id: Int64
    /// `sync_kind`: `"history"` when the server stored the history marker.
    /// Absent on servers that do not support deep history.
    var syncKind: String? = nil
    /// `sleep_package`: the server's verdict on the sleep periods/episodes.
    var sleepPackage: SleepPackageReceipt? = nil
}

/// The optional `sleep_package` field of a `/health` acknowledgement. Decoded
/// leniently: unknown status values and malformed fields are ignored.
/// Rejections are deterministic, so a rejected package is never resent.
struct SleepPackageReceipt: Sendable, Equatable {
    /// `pending`: a transient server failure the server retries itself;
    /// treated like `accepted`.
    enum Status: String, Sendable { case accepted, partial, rejected, pending }
    let status: Status?
    let dates: [String]
    let rejectedDates: [String]?
    let reason: String?

    /// Wake dates the server did not store: none when accepted or pending;
    /// for a rejection `rejected_dates`, else `dates`. Nil when the package
    /// was not (fully) stored but the response names no usable date, so the
    /// caller marks the chunk's own wake dates instead.
    var notStoredDates: [String]? {
        func usable(_ values: [String]) -> [String] {
            values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        switch status {
        case .partial, .rejected:
            let rejected = usable(rejectedDates ?? [])
            if !rejected.isEmpty { return rejected }
            let all = usable(dates)
            return all.isEmpty ? nil : all
        case .accepted, .pending, nil: return []
        }
    }
}

struct WorkoutTransportReceipt: Sendable, Equatable {
    let id: Int64
    let ingested: Int
    let failed: Int
}

enum SyncTransportError: Error, Sendable, Equatable {
    case configuration
    case unauthorized
    case redirected
    case http(status: Int, retryAfter: Date?)
    case invalidAcknowledgement
    case partialAcknowledgement
    case cancelled
    case network
}
