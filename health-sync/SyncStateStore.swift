import Foundation

struct ChannelSyncState: Codable, Equatable {
    var lastAttemptStatus: SyncStatus?
    var acceptedAt: Date?
    var scannedThrough: Date?
    var pendingSince: Date?
    var retryAttempt: Int
    var retryAt: Date?
    var acceptedCount: Int
    var failure: SyncFailure?

    static let empty = ChannelSyncState(lastAttemptStatus: nil, acceptedAt: nil, scannedThrough: nil,
                                        pendingSince: nil, retryAttempt: 0,
                                        retryAt: nil, acceptedCount: 0, failure: nil)
}

/// Account-scoped lifecycle for the one-time sleep-only onboarding backfill.
/// It is intentionally separate from the regular delivery cursors: the user
/// can receive current data while history is still being collected.
enum InitialSleepHistoryState: String, Codable, Equatable {
    case pending
    case completed
    case notRequired = "not_required"
}

struct SyncPersistedState: Codable, Equatable {
    static let schemaVersion = 1
    var version: Int = SyncPersistedState.schemaVersion
    /// The owner: `SyncConfiguration.accountScope`. Keeps its old name on disk.
    var fingerprint: String
    /// The key (`SyncConfiguration.fingerprint`) this state was last used with.
    /// Optional so older state decodes.
    var credential: String? = nil
    var metrics: ChannelSyncState
    var workouts: ChannelSyncState
    var requestedGeneration: Int
    var completedGeneration: Int
    var followUpMetricsSince: Date?
    var followUpWorkoutsSince: Date?
    var fullResyncStart: Date?
    var fullResyncEnd: Date?
    var fullResyncRevision: Int? = nil
    /// Durable resume point of a chunked full resync, so a run that iOS
    /// expires continues where the previous one stopped instead of
    /// re-uploading the same prefix. Valid only for the `fullResyncStart`
    /// it was recorded under.
    var fullResyncProgress: FullResyncProgress? = nil
    var oversizedMetrics: OversizedMetricChunks? = nil
    var enabledMetricGroups: Set<MetricGroup>?
    var workoutsEnabled: Bool?
    var workoutHRTimeline: Bool?
    /// Start bounds held for data groups that were disabled while they still
    /// had pending/full-resync work. Keeping them outside the aggregate metric
    /// checkpoint prevents another enabled group from erasing this intent.
    var deferredMetricGroupSince: [String: Date]? = nil
    /// Optional so existing account-scoped state decodes without a migration.
    /// `SyncEngine.loadState` decides whether legacy state is pending or has
    /// already established a checkpoint and should be left alone.
    var initialSleepHistoryState: InitialSleepHistoryState? = nil
    /// Metric names whose 365-day history was uploaded (or was already
    /// covered by an earlier release). Optional so older state decodes; the
    /// engine seeds it with the pre-existing keys on first load.
    var backfilledTypes: Set<String>? = nil
    /// The user-started deep history upload. Account-scoped like the rest of
    /// this state, so a different account starts without it.
    var historyJob: HistoryJobState? = nil
    /// The one-time "upload history" prompt. Set to `eligible` only when this
    /// install creates the account's state, so existing accounts and older
    /// state (nil) never see it.
    var historyPrompt: HistoryPromptState? = nil

    static func empty(fingerprint: String) -> SyncPersistedState {
        SyncPersistedState(fingerprint: fingerprint, metrics: .empty, workouts: .empty,
                           requestedGeneration: 0, completedGeneration: 0,
                           followUpMetricsSince: nil, followUpWorkoutsSince: nil,
                           fullResyncStart: nil, fullResyncEnd: nil,
                           initialSleepHistoryState: .pending, historyPrompt: .eligible)
    }
}

protocol SyncStateStoring: AnyObject {
    func load(fingerprint: String) throws -> SyncPersistedState
    func save(_ state: SyncPersistedState) throws
}

/// A single account-scoped metadata file. Replacing it on fingerprint change
/// intentionally prevents pending work for an old server/account from being
/// resumed if a user changes credentials and later changes them back.
final class SyncStateStore: SyncStateStoring {
    private let lock = NSLock()
    private let fileURL: URL

    init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                           in: .userDomainMask).first!
            .appendingPathComponent("health-sync", isDirectory: true)
        self.fileURL = root.appendingPathComponent("sync-state-v1.json")
    }

    func load(fingerprint: String) throws -> SyncPersistedState {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .empty(fingerprint: fingerprint)
        }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder().decode(SyncPersistedState.self, from: data)
        guard decoded.version == SyncPersistedState.schemaVersion,
              decoded.fingerprint == fingerprint else {
            return .empty(fingerprint: fingerprint)
        }
        return decoded
    }

    func save(_ state: SyncPersistedState) throws {
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: fileURL, options: [.atomic])
    }
}

struct FullResyncProgress: Codable, Equatable {
    /// The `fullResyncStart` this progress belongs to.
    var start: Date
    /// Every non-sleep day before this boundary was uploaded or recorded in
    /// `SyncPersistedState.oversizedMetrics`.
    var nextDay: Date
    /// Sleep was uploaded (or recorded as oversized) up to this time.
    var sleepUploadedThrough: Date?
    /// The union of the resync requests already applied to this progress. A
    /// repeated request it covers must not rewind the resume point.
    var request: DateInterval?
    /// The data cursor before the resync, when nothing else was pending.
    /// Replaying an older interval must not move the cursor back past it.
    var scannedBefore: Date?
}

/// Resync chunks the server rejected with HTTP 413. They are retried with
/// backoff outside the regular cursor so they never block newer data.
struct OversizedMetricChunks: Codable, Equatable {
    var days: [DateInterval]
    var sleep: [DateInterval]
    var attempt: Int
    var retryAt: Date
    var isEmpty: Bool { days.isEmpty && sleep.isEmpty }
}
