import Foundation

/// Deep HealthKit history upload (the "Upload data again" screen beyond 120 days), plan
/// `2026-12-09-readiness-v5-night-reconstruction.md` §3.
///
/// History mode is a full upload: every chunk carries what a regular sync
/// carries for the same window (all enabled metric groups, full sleep and
/// workouts), minus empty sleep periods and the sleep candidate journal. The
/// server drops XML-imported data for profiles that switch to the app, so
/// nothing may be left out.
enum HistoryUploadPolicy {
    /// The one place that defines the history scope. Everything the user has
    /// enabled is sent; narrow these to exclude a group or workouts again.
    static let metricGroups: Set<MetricGroup> = Set(MetricGroup.allCases)
    static let includesWorkouts = true
    /// Days per chunk, oldest first.
    static let chunkDays = 30
    /// The server ignores anything dated before this day
    /// (`EarliestPlausibleHealthDate`).
    static let earliestPlausibleDay = "2000-01-01"
    /// `X-Sync-Kind` value; the server stores it in `processing_kind`.
    static let syncKind = "history"

    /// What a history run of this configuration sends.
    static func scope(for config: SyncConfiguration) -> HistoryScope {
        let groups = config.metricGroups.intersection(metricGroups)
        return HistoryScope(sleep: groups.contains(.sleep), metricGroups: groups.subtracting([.sleep]),
                            workouts: includesWorkouts && config.workoutsEnabled,
                            workoutHRTimeline: config.workoutHRTimeline)
    }
}

/// The channels of one history run, fixed into every chunk descriptor when
/// the run is planned so a resend never depends on later settings (C9).
struct HistoryScope: Equatable, Sendable {
    var sleep: Bool
    /// Non-sleep metric groups.
    var metricGroups: Set<MetricGroup>
    var workouts: Bool
    var workoutHRTimeline: Bool
}

enum HistoryPromptState: String, Codable, Sendable {
    case eligible
    case dismissed
}

/// The first-connection prompt: shown once the first sync of an account this
/// install created succeeds, until the user dismisses it or starts a history
/// run. It never starts an upload by itself.
enum HistoryPromptPolicy {
    static func shouldShow(_ state: SyncPersistedState?) -> Bool {
        guard let state, state.historyPrompt == .eligible, state.historyJob == nil else { return false }
        // A finished metrics scan, with or without data, is a successful sync.
        return state.metrics.acceptedAt != nil || state.metrics.scannedThrough != nil
    }
}

enum HistoryDepth: String, Codable, CaseIterable, Sendable {
    case oneYear
    case threeYears
    case all
}

/// The single depth picker of "Upload data again". Up to the manual resync
/// limit it re-reads everything through the regular resync path; beyond it
/// it starts the deep history job (a full upload in 30-day chunks).
enum UploadDepth: String, CaseIterable, Sendable {
    case days7, days30, days120, oneYear, threeYears, all

    /// The longest window the regular manual resync covers.
    static let resyncLimitDays = 120

    /// Days for `SyncEngine.syncFullDays`, or nil for a history job.
    var resyncDays: Int? {
        switch self {
        case .days7: 7
        case .days30: 30
        case .days120: Self.resyncLimitDays
        case .oneYear, .threeYears, .all: nil
        }
    }

    /// The history job depth, or nil for a regular resync.
    var historyDepth: HistoryDepth? {
        switch self {
        case .oneYear: .oneYear
        case .threeYears: .threeYears
        case .all: .all
        case .days7, .days30, .days120: nil
        }
    }
}

/// The saved descriptor of one history request. A retry, including a retry
/// after HTTP 413, rebuilds the request only from this value, never from the
/// current settings (C9).
struct HistoryChunk: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable {
        /// User-started deep history: session, chunk and history headers.
        case history
        /// The automatic 365-day backfill of newly added types. It sends the
        /// same requests as before the shared runner existed (no headers).
        case newTypeBackfill
    }

    /// `X-Sync-Chunk`. Pieces split from one chunk keep its number.
    var number: Int
    var mode: Mode
    /// `[.sleep]` for sleep; the non-sleep groups of a history metrics chunk;
    /// empty for workouts and for the new-type backfill (which uses `keys`).
    var groups: Set<MetricGroup>
    /// New-type backfill only: metric names (sorted).
    var keys: [String]
    var start: Date
    var end: Date
    /// Sleep only: the wake dates (`yyyy-MM-dd`) this chunk owns.
    var publishWakeDates: ClosedRange<String>?
    /// Always false in history mode (D2).
    var emitEmptyPeriods: Bool
    /// Always false: history never feeds the sleep candidate journal.
    var candidates: Bool
    /// A workouts chunk. Optional so descriptors saved before it decode.
    var workouts: Bool? = nil
    /// Workouts only: include the heart-rate timeline (the user's setting
    /// when the run was planned).
    var workoutHRTimeline: Bool? = nil

    enum Channel: Sendable { case sleep, metrics, workouts }
    var channel: Channel { workouts == true ? .workouts : (groups.contains(.sleep) ? .sleep : .metrics) }
    var isSleep: Bool { channel == .sleep }
    var isWorkouts: Bool { channel == .workouts }
}

struct HistoryJobState: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case running
        case paused
        case completed
        /// Finished, but some days were not stored; see `incompleteDates`.
        case incomplete
        /// Stopped: the server acknowledged a history chunk without
        /// `sync_kind: "history"`, so it does not support history upload yet.
        case serverUnsupported
        case cancelled
    }

    /// Also the `X-Sync-Session` value of every request of this job.
    var id: String
    var depth: HistoryDepth?
    var start: Date
    var end: Date
    /// `X-Sync-Session-Total`.
    var totalChunks: Int
    var sleepChunks: Int
    var metricChunks: Int
    /// Optional so jobs saved before workouts were part of history decode.
    var workoutChunks: Int? = nil
    /// Work left, oldest first. 413 splits replace the head with its pieces.
    var queue: [HistoryChunk]
    /// Chunk numbers with no work left.
    var finishedChunks: [Int] = []
    /// Unsendable requests (413 at the smallest piece), descriptor kept.
    var oversized: [HistoryChunk] = []
    /// Wake dates (sleep) or "date metric" entries (metrics) not sent.
    var incompleteDates: [String] = []
    var uploadedPoints: Int = 0
    var status: Status

    var finishedSleepChunks: Int { sleepChunks - open(.sleep) }
    var finishedMetricChunks: Int { metricChunks - open(.metrics) }
    var finishedWorkoutChunks: Int { (workoutChunks ?? 0) - open(.workouts) }
    var isFinished: Bool { status != .running && status != .paused }

    private func open(_ channel: HistoryChunk.Channel) -> Int {
        Set(queue.filter { $0.channel == channel }.map(\.number)).count
    }
}

enum HistoryPlanner {
    static func wakeDate(_ day: Date, calendar: Calendar) -> String {
        String(formatForServer(day, in: calendar.timeZone).prefix(10))
    }

    /// The wake dates a chunk `[start, end)` owns: `start ≤ wake < end`.
    static func ownedWakeDates(start: Date, end: Date, calendar: Calendar) -> ClosedRange<String>? {
        let first = calendar.startOfDay(for: start)
        guard let lastDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: end)),
              lastDay >= first else { return nil }
        return wakeDate(first, calendar: calendar)...wakeDate(lastDay, calendar: calendar)
    }

    /// The first day of a history run of the given depth, at local midnight.
    static func start(depth: HistoryDepth, end: Date, earliestSample: Date?, calendar: Calendar) -> Date {
        let floor = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1)) ?? .distantPast
        let raw: Date
        switch depth {
        case .oneYear: raw = calendar.date(byAdding: .year, value: -1, to: end) ?? end
        case .threeYears: raw = calendar.date(byAdding: .year, value: -3, to: end) ?? end
        case .all: raw = earliestSample ?? end
        }
        return calendar.startOfDay(for: max(raw, floor))
    }

    /// Consecutive chunks of `chunkDays` local days covering `[start, end)`,
    /// oldest first; within a window sleep, then metrics, then workouts.
    static func plan(start: Date, end: Date, scope: HistoryScope,
                     calendar: Calendar, chunkDays: Int = HistoryUploadPolicy.chunkDays) -> [HistoryChunk] {
        var chunks: [HistoryChunk] = []
        var cursor = calendar.startOfDay(for: start)
        while cursor < end {
            let next = min(calendar.date(byAdding: .day, value: chunkDays, to: cursor) ?? end, end)
            if scope.sleep, let owned = ownedWakeDates(start: cursor, end: next, calendar: calendar) {
                chunks.append(.init(number: chunks.count + 1, mode: .history, groups: [.sleep], keys: [],
                                    start: cursor, end: next, publishWakeDates: owned,
                                    emitEmptyPeriods: false, candidates: false))
            }
            if !scope.metricGroups.isEmpty {
                chunks.append(.init(number: chunks.count + 1, mode: .history, groups: scope.metricGroups, keys: [],
                                    start: cursor, end: next, publishWakeDates: nil,
                                    emitEmptyPeriods: false, candidates: false))
            }
            if scope.workouts {
                chunks.append(.init(number: chunks.count + 1, mode: .history, groups: [], keys: [],
                                    start: cursor, end: next, publishWakeDates: nil,
                                    emitEmptyPeriods: false, candidates: false,
                                    workouts: true, workoutHRTimeline: scope.workoutHRTimeline))
            }
            cursor = next
        }
        return chunks
    }

    static func job(depth: HistoryDepth?, start: Date, end: Date, scope: HistoryScope,
                    calendar: Calendar, id: String = UUID().uuidString) -> HistoryJobState {
        let chunks = plan(start: start, end: end, scope: scope, calendar: calendar)
        return HistoryJobState(id: id, depth: depth, start: start, end: end, totalChunks: chunks.count,
                               sleepChunks: chunks.filter { $0.channel == .sleep }.count,
                               metricChunks: chunks.filter { $0.channel == .metrics }.count,
                               workoutChunks: chunks.filter { $0.channel == .workouts }.count,
                               queue: chunks, status: .running)
    }

    /// The new-type backfill as runner chunks: the same windows and keys as
    /// before the shared runner (`HealthKitBackfill.windows`).
    static func newTypeBackfill(keys: Set<String>, endingAt end: Date, calendar: Calendar) -> HistoryJobState {
        let windows = HealthKitBackfill.windows(endingAt: end, calendar: calendar)
        let chunks = windows.enumerated().map { index, window in
            HistoryChunk(number: index + 1, mode: .newTypeBackfill, groups: [], keys: keys.sorted(),
                         start: window.start, end: window.end, publishWakeDates: nil,
                         emitEmptyPeriods: true, candidates: false)
        }
        return HistoryJobState(id: UUID().uuidString, depth: nil, start: windows.first?.start ?? end, end: end,
                               totalChunks: chunks.count, sleepChunks: 0, metricChunks: chunks.count,
                               queue: chunks, status: .running)
    }

    /// Pieces for a retry after HTTP 413: halve the interval down to one day
    /// (every channel), then split a metrics chunk by group, or a backfill
    /// chunk by metric. Nil when it cannot shrink.
    static func split(_ chunk: HistoryChunk, calendar: Calendar) -> [HistoryChunk]? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: chunk.start),
                                           to: calendar.startOfDay(for: chunk.end)).day ?? 0
        if days > 1, let mid = calendar.date(byAdding: .day, value: days / 2,
                                             to: calendar.startOfDay(for: chunk.start)),
           mid > chunk.start, mid < chunk.end {
            return [piece(chunk, start: chunk.start, end: mid, keys: chunk.keys, calendar: calendar),
                    piece(chunk, start: mid, end: chunk.end, keys: chunk.keys, calendar: calendar)]
        }
        guard chunk.channel == .metrics else { return nil }
        if chunk.groups.count > 1 {
            return chunk.groups.sorted { $0.rawValue < $1.rawValue }.map {
                var piece = chunk
                piece.groups = [$0]
                return piece
            }
        }
        if chunk.keys.count > 1 {
            return chunk.keys.map { piece(chunk, start: chunk.start, end: chunk.end, keys: [$0], calendar: calendar) }
        }
        return nil
    }

    enum StepResult: Equatable {
        /// `notStored`: wake dates the server's `sleep_package` rejected.
        case accepted(points: Int, notStored: [String] = [])
        case tooLarge
    }

    /// Applies the result of sending the head of the queue. An accepted head
    /// is done; a 413 head is replaced by its pieces, or, when it cannot
    /// shrink, recorded with its descriptor and its dates marked incomplete.
    static func advance(_ job: inout HistoryJobState, _ result: StepResult, calendar: Calendar) {
        guard !job.queue.isEmpty else { return }
        let head = job.queue.removeFirst()
        switch result {
        case .accepted(let points, let notStored):
            job.uploadedPoints += points
            // A rejected package is final: record it, never resend it.
            job.incompleteDates += notStored.filter { !job.incompleteDates.contains($0) }
        case .tooLarge:
            if let pieces = split(head, calendar: calendar) {
                job.queue.insert(contentsOf: pieces, at: 0)
            } else {
                job.oversized.append(head)
                job.incompleteDates += incompleteEntries(head, calendar: calendar)
            }
        }
        if !job.queue.contains(where: { $0.number == head.number }), !job.finishedChunks.contains(head.number) {
            job.finishedChunks.append(head.number)
        }
        if job.queue.isEmpty {
            job.status = job.oversized.isEmpty && job.incompleteDates.isEmpty ? .completed : .incomplete
        }
    }

    /// What an unsendable piece leaves out of the result.
    static func incompleteEntries(_ chunk: HistoryChunk, calendar: Calendar) -> [String] {
        if chunk.isSleep {
            guard let owned = chunk.publishWakeDates else { return [] }
            var dates: [String] = []
            var day = calendar.startOfDay(for: chunk.start)
            while day < chunk.end {
                let date = wakeDate(day, calendar: calendar)
                if owned.contains(date) { dates.append(date) }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            return dates
        }
        let day = wakeDate(chunk.start, calendar: calendar)
        if chunk.isWorkouts { return ["\(day) workouts"] }
        let names = chunk.keys.isEmpty ? chunk.groups.map(\.rawValue).sorted() : chunk.keys
        return names.map { "\(day) \($0)" }
    }

    private static func piece(_ chunk: HistoryChunk, start: Date, end: Date, keys: [String],
                              calendar: Calendar) -> HistoryChunk {
        var piece = chunk
        piece.start = start
        piece.end = end
        piece.keys = keys
        if chunk.isSleep { piece.publishWakeDates = ownedWakeDates(start: start, end: end, calendar: calendar) }
        return piece
    }
}

enum HistoryPayloadOrder {
    /// A fixed metric order keeps repeated requests byte-identical (HealthKit
    /// fetches finish in any order). Annotations travel unchanged.
    static func canonical(_ payload: HealthPayload) -> HealthPayload {
        HealthPayload(metrics: payload.data.metrics.sorted { $0.name < $1.name },
                      nightSleepCoverage: payload.data.nightSleepCoverage ?? [],
                      sleepPeriodCoverage: payload.data.sleepPeriodCoverage ?? [],
                      completedSleepEpisodes: payload.data.completedSleepEpisodes ?? [])
    }

    /// Workouts oldest first, so a resend of the same window is identical.
    static func canonical(_ workouts: [WorkoutItem]) -> [WorkoutItem] {
        workouts.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}

/// One exported upload request for the stand (§3.7). The API key is never
/// part of it.
struct ExportedSyncRequest: Equatable, Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

protocol SyncRequestExporting: Sendable {
    /// Builds exactly the request `uploadMetrics` would send, without sending it.
    func exportMetricsRequest(_ payload: HealthPayload, configuration: SyncConfiguration,
                              session: SyncUploadSession?) async throws -> ExportedSyncRequest
    /// Builds exactly the request `uploadWorkouts` would send, without sending it.
    func exportWorkoutsRequest(_ payload: WorkoutsPayload, configuration: SyncConfiguration) throws -> ExportedSyncRequest
}

extension ExportedSyncRequest {
    /// Only contract headers are ever exported: never the API key, a cookie
    /// or any other credential, whatever the transport adds later.
    static func exportable(_ headers: [String: String]) -> [String: String] {
        headers.filter { key, _ in
            let lower = key.lowercased()
            return lower == "content-type" || lower.hasPrefix("x-sync-") || lower.hasPrefix("x-health-")
        }
    }
}

enum HistoryExportWriter {
    /// Writes `NNNN.body.json` (exact bytes) and `NNNN.request.json`
    /// (method, path, non-secret headers) per request.
    @discardableResult
    static func write(_ requests: [(name: String, request: ExportedSyncRequest)], to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var files: [URL] = []
        for (name, request) in requests {
            let body = directory.appendingPathComponent("\(name).body.json")
            let meta = directory.appendingPathComponent("\(name).request.json")
            try request.body.write(to: body, options: .atomic)
            let fields = ["method": request.method, "path": request.path]
                .merging(ExportedSyncRequest.exportable(request.headers).mapKeys { "header:\($0)" }) { $1 }
            try encoder.encode(fields).write(to: meta, options: .atomic)
            files += [meta, body]
        }
        return files
    }
}

private extension Dictionary where Key == String {
    func mapKeys(_ transform: (String) -> String) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}
