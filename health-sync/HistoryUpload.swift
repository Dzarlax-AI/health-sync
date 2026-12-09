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
    /// A history request whose encoded body is larger than this is split
    /// before it is sent, by the same planner as a 413 (`HistoryPlanner.split`).
    static let targetRequestBytes = 8 << 20
    /// The server rejects bodies above 16 MiB (`maxIngestBodyBytes`). A piece
    /// that cannot shrink is still sent up to this size (a safety margin
    /// below the server limit) and recorded as too large above it, without
    /// a 413 round trip.
    static let maxRequestBytes = 15 << 20

    /// What a history run of this configuration sends.
    static func scope(for config: SyncConfiguration) -> HistoryScope {
        let groups = config.metricGroups.intersection(metricGroups)
        return HistoryScope(sleep: groups.contains(.sleep), metricGroups: groups.subtracting([.sleep]),
                            workouts: includesWorkouts && config.workoutsEnabled,
                            workoutHRTimeline: config.workoutHRTimeline)
    }
}

/// "All time" discovery found no readable sample.
enum HistoryDiscoveryError: Error, Equatable { case noReadableSamples }

/// How a HealthKit read assigns records. Regular sync keeps its overlap
/// reads; a history chunk owns exactly the records that start inside it
/// (`[since, until)`), and the hourly buckets whose hour starts inside it,
/// so adjacent chunks and 413 pieces emit every record exactly once.
nonisolated struct HealthReadOptions: Sendable, Equatable {
    var ownsByStart = false
    /// Formatting and hour anchoring; nil is the device time zone.
    var timeZone: TimeZone?

    static let regular = HealthReadOptions()
    static func history(_ timeZone: TimeZone) -> HealthReadOptions {
        HealthReadOptions(ownsByStart: true, timeZone: timeZone)
    }

    var zone: TimeZone { timeZone ?? .current }

    /// Whether a raw record starting at `start` belongs to this read.
    func owns(_ start: Date, since: Date, until: Date?) -> Bool {
        guard ownsByStart else { return true }
        return start >= since && until.map { start < $0 } ?? true
    }

    /// Whether an hourly bucket starting at `hour` belongs to this read.
    func ownsBucket(_ hour: Date, since: Date, until: Date?) -> Bool { owns(hour, since: since, until: until) }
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
        // A finished metrics scan, with or without data, or an accepted
        // workouts upload (a workouts-only account) is a successful sync.
        return state.metrics.acceptedAt != nil || state.metrics.scannedThrough != nil
            || state.workouts.acceptedAt != nil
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
    /// Unsendable requests (413 or over `maxRequestBytes` at the smallest
    /// piece), descriptor kept.
    var oversized: [HistoryChunk] = []
    /// Numbers of the sleep and metrics chunks that posted at least one
    /// request to `/health`. Optional so jobs saved before it decode.
    var postedChunks: [Int]? = nil
    /// Wake dates (sleep) or "date metric" entries (metrics) not sent.
    var incompleteDates: [String] = []
    var uploadedPoints: Int = 0
    var status: Status
    /// The planning calendar's time zone. Reads, wake-date formatting and
    /// 413 splits use it, so a device time-zone change mid-job cannot move
    /// a record or a wake date across a saved boundary. Optional so jobs
    /// saved before it decode (they use the device zone).
    var timeZoneID: String? = nil

    /// The calendar every step of this job uses.
    func calendar(fallback: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? fallback
        return calendar
    }

    /// `X-Sync-Session-Total` for the next request: the distinct `/health`
    /// chunk numbers already posted plus those still queued. Workouts go to
    /// `/health/workouts`, which ignores the session, so they never count;
    /// pieces share their chunk number, so splits never change it; an empty
    /// chunk leaves the count once it is read. The server counts distinct
    /// chunk numbers, so the last request of a run announces the exact
    /// number posted unless trailing chunks turn out empty (then the
    /// session ends by its timeout, as before). Jobs saved before posted
    /// chunks were recorded count their finished chunks instead (an upper
    /// bound).
    var sessionTotal: Int {
        let posted = Set(postedChunks ?? finishedChunks)
        return posted.union(queue.filter { !$0.isWorkouts }.map(\.number)).count
    }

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
        // A run with nothing to send is finished, never left running.
        return HistoryJobState(id: id, depth: depth, start: start, end: end, totalChunks: chunks.count,
                               sleepChunks: chunks.filter { $0.channel == .sleep }.count,
                               metricChunks: chunks.filter { $0.channel == .metrics }.count,
                               workoutChunks: chunks.filter { $0.channel == .workouts }.count,
                               queue: chunks, postedChunks: [], status: chunks.isEmpty ? .completed : .running,
                               timeZoneID: calendar.timeZone.identifier)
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

    /// Pieces of a chunk that is too large: after HTTP 413, or before it is
    /// sent when its encoded body is over `targetRequestBytes`. Halve the
    /// interval down to one day (every channel), then split a history
    /// metrics chunk by group, then by metric (halving the sorted key list),
    /// then halve a single metric's day by hour ranges down to one hour.
    /// Records are owned by start instant and hourly buckets by hour start,
    /// so hour pieces partition the day. A backfill chunk splits by metric.
    /// Nil when it cannot shrink.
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
        switch chunk.mode {
        case .newTypeBackfill:
            guard chunk.keys.count > 1 else { return nil }
            return chunk.keys.map { piece(chunk, start: chunk.start, end: chunk.end, keys: [$0], calendar: calendar) }
        case .history:
            let keys = chunk.keys.isEmpty ? HealthKitManager.readKeys(for: chunk.groups).sorted() : chunk.keys
            if keys.count > 1 {
                let half = keys.count / 2
                return [piece(chunk, start: chunk.start, end: chunk.end, keys: Array(keys[..<half]), calendar: calendar),
                        piece(chunk, start: chunk.start, end: chunk.end, keys: Array(keys[half...]), calendar: calendar)]
            }
            let hours = calendar.dateComponents([.hour], from: chunk.start, to: chunk.end).hour ?? 0
            guard hours > 1, let mid = calendar.date(byAdding: .hour, value: hours / 2, to: chunk.start),
                  mid > chunk.start, mid < chunk.end else { return nil }
            return [piece(chunk, start: chunk.start, end: mid, keys: keys, calendar: calendar),
                    piece(chunk, start: mid, end: chunk.end, keys: keys, calendar: calendar)]
        }
    }

    /// Whether an encoded request of `bytes` must not be sent as is: over
    /// the target while the planner can still split it, or over the hard
    /// limit at the smallest piece (recorded as too large, never sent).
    static func isTooLarge(bytes: Int, _ chunk: HistoryChunk, calendar: Calendar) -> Bool {
        guard bytes > HistoryUploadPolicy.targetRequestBytes else { return false }
        return bytes > HistoryUploadPolicy.maxRequestBytes || split(chunk, calendar: calendar) != nil
    }

    enum StepResult: Equatable {
        /// `notStored`: wake dates the server's `sleep_package` rejected.
        /// `posted`: a request went to `/health` (false for an empty chunk
        /// and for workouts), for `X-Sync-Session-Total`.
        case accepted(points: Int, notStored: [String] = [], posted: Bool = true)
        case tooLarge
    }

    /// Applies the result of sending the head of the queue. An accepted head
    /// is done; a 413 head is replaced by its pieces, or, when it cannot
    /// shrink, recorded with its descriptor and its dates marked incomplete.
    static func advance(_ job: inout HistoryJobState, _ result: StepResult, calendar: Calendar) {
        guard !job.queue.isEmpty else { return }
        let head = job.queue.removeFirst()
        switch result {
        case .accepted(let points, let notStored, let posted):
            job.uploadedPoints += points
            if posted, !head.isWorkouts {
                // A job saved before posted chunks were recorded starts
                // from its finished chunks (an upper bound).
                var numbers = job.postedChunks ?? job.finishedChunks
                if !numbers.contains(head.number) { numbers.append(head.number) }
                job.postedChunks = numbers
            }
            // A rejected package is final: record it, never resend it.
            job.incompleteDates += notStored.filter { !job.incompleteDates.contains($0) }
        case .tooLarge:
            if let pieces = split(head, calendar: calendar) {
                job.queue.insert(contentsOf: pieces, at: 0)
            } else {
                job.oversized.append(head)
                job.incompleteDates += oversizedEntries(head, calendar: calendar)
            }
        }
        if !job.queue.contains(where: { $0.number == head.number }), !job.finishedChunks.contains(head.number) {
            job.finishedChunks.append(head.number)
        }
        finishIfDone(&job)
    }

    /// Marks a running job with no work left as finished.
    static func finishIfDone(_ job: inout HistoryJobState) {
        guard job.queue.isEmpty, !job.isFinished else { return }
        job.status = job.oversized.isEmpty && job.incompleteDates.isEmpty ? .completed : .incomplete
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
        var day = wakeDate(chunk.start, calendar: calendar)
        if let hours = hourRange(chunk, calendar: calendar) { day += " \(hours)" }
        if chunk.isWorkouts { return ["\(day) workouts"] }
        let names = chunk.keys.isEmpty ? chunk.groups.map(\.rawValue).sorted() : chunk.keys
        return names.map { "\(day) \($0)" }
    }

    /// The entries of a piece that cannot be sent at its smallest size,
    /// with the reason (sleep keeps its plain wake dates).
    static func oversizedEntries(_ chunk: HistoryChunk, calendar: Calendar) -> [String] {
        let entries = incompleteEntries(chunk, calendar: calendar)
        return chunk.isSleep ? entries : entries.map { "\($0) (too large to send)" }
    }

    /// `HH:mm–HH:mm` for a piece shorter than one day, else nil.
    private static func hourRange(_ chunk: HistoryChunk, calendar: Calendar) -> String? {
        guard (calendar.dateComponents([.day], from: chunk.start, to: chunk.end).day ?? 0) < 1 else { return nil }
        func time(_ date: Date) -> String {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        return "\(time(chunk.start))–\(time(chunk.end))"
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
    /// Only the series of these keys; annotations are kept.
    static func restrict(_ payload: HealthPayload, to keys: Set<String>) -> HealthPayload {
        HealthPayload(metrics: payload.data.metrics.filter { keys.contains($0.name) },
                      nightSleepCoverage: payload.data.nightSleepCoverage ?? [],
                      sleepPeriodCoverage: payload.data.sleepPeriodCoverage ?? [],
                      completedSleepEpisodes: payload.data.completedSleepEpisodes ?? [])
    }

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
    /// Sends a prepared metrics request byte for byte (adding only the API
    /// key), so a retry after a lost acknowledgement repeats it exactly.
    func sendPreparedMetrics(_ request: ExportedSyncRequest, configuration: SyncConfiguration) async throws -> TransportReceipt
    /// Sends a prepared workouts request byte for byte; `expected` workouts
    /// must be acknowledged.
    func sendPreparedWorkouts(_ request: ExportedSyncRequest, expected: Int,
                              configuration: SyncConfiguration) async throws -> WorkoutTransportReceipt
}

extension ExportedSyncRequest {
    /// Only contract headers are ever exported: never the API key, a cookie
    /// or any other credential, whatever the transport adds later.
    static let exportableHeaders: Set<String> = [
        "content-type", "x-sync-session", "x-sync-session-total", "x-sync-chunk", "x-sync-kind",
        "x-health-metrics-contract",
    ]

    static func exportable(_ headers: [String: String]) -> [String: String] {
        headers.filter { exportableHeaders.contains($0.key.lowercased()) }
    }
}

enum HistoryExportWriter {
    /// Writes `NNNN.body.json` (exact bytes) and `NNNN.request.json`
    /// (method, path, non-secret headers) per request.
    @discardableResult
    static func write(_ requests: [(name: String, request: ExportedSyncRequest)], to directory: URL) throws -> [URL] {
        try requests.flatMap { try write($0.name, $0.request, to: directory) }
    }

    /// A new temporary directory for one export attempt.
    static func attemptDirectory(base: URL = FileManager.default.temporaryDirectory, now: Date = Date()) -> URL {
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        return base.appendingPathComponent("history-export-\(stamp)-\(UUID().uuidString)", isDirectory: true)
    }

    /// The single archive of one export attempt.
    static func archiveURL(in directory: URL, date: Date) -> URL {
        let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent("health-history-export-\(stamp).zip")
    }

    /// The `NNNN-label.request.json` / `.body.json` pair of one request.
    static func entries(_ name: String, _ request: ExportedSyncRequest) throws -> [(name: String, data: Data)] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let fields = ["method": request.method, "path": request.path]
            .merging(ExportedSyncRequest.exportable(request.headers).mapKeys { "header:\($0)" }) { $1 }
        return [("\(name).request.json", try encoder.encode(fields)), ("\(name).body.json", request.body)]
    }

    /// Writes one request as soon as it is built, so an export holds at
    /// most one body in memory. Returns the request and body file URLs.
    static func write(_ name: String, _ request: ExportedSyncRequest, to directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let body = directory.appendingPathComponent("\(name).body.json")
        let meta = directory.appendingPathComponent("\(name).request.json")
        try request.body.write(to: body, options: .atomic)
        let fields = ["method": request.method, "path": request.path]
            .merging(ExportedSyncRequest.exportable(request.headers).mapKeys { "header:\($0)" }) { $1 }
        try encoder.encode(fields).write(to: meta, options: .atomic)
        return [meta, body]
    }
}

/// The encoded request of the history chunk in flight, saved before it is
/// sent. A retry of an unacknowledged chunk resends these exact bytes, even
/// if HealthKit data or the server contract changed meanwhile. Never holds
/// the API key.
struct HistoryInFlightRequest: Equatable, Sendable {
    var fingerprint: String
    var jobID: String
    var chunk: HistoryChunk
    var request: ExportedSyncRequest
    /// Points (metrics) or workouts (workouts chunk) the request carries.
    var count: Int
}

protocol HistoryInFlightStoring: AnyObject {
    func load() -> HistoryInFlightRequest?
    func save(_ request: HistoryInFlightRequest) throws
    func delete()
}

/// Keeps the in-flight request in memory (injected engines and tests).
final class InMemoryHistoryInFlightStore: HistoryInFlightStoring {
    private(set) var value: HistoryInFlightRequest?
    private(set) var saveCount = 0
    func load() -> HistoryInFlightRequest? { value }
    func save(_ request: HistoryInFlightRequest) throws { value = request; saveCount += 1 }
    func delete() { value = nil }
}

/// Application Support/health-sync/history-in-flight: `request.json`
/// (descriptor, method, path, contract headers) and `request.body`.
final class HistoryInFlightFileStore: HistoryInFlightStoring {
    private struct Meta: Codable {
        var fingerprint: String; var jobID: String; var chunk: HistoryChunk
        var method: String; var path: String; var headers: [String: String]; var count: Int
    }
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("health-sync/history-in-flight", isDirectory: true)
    }

    private var metaURL: URL { directory.appendingPathComponent("request.json") }
    private var bodyURL: URL { directory.appendingPathComponent("request.body") }

    func load() -> HistoryInFlightRequest? {
        guard let data = try? Data(contentsOf: metaURL), let meta = try? JSONDecoder().decode(Meta.self, from: data),
              let body = try? Data(contentsOf: bodyURL) else { return nil }
        return HistoryInFlightRequest(fingerprint: meta.fingerprint, jobID: meta.jobID, chunk: meta.chunk,
                                      request: ExportedSyncRequest(method: meta.method, path: meta.path,
                                                                   headers: meta.headers, body: body),
                                      count: meta.count)
    }

    /// Creates the directory and excludes it from backup before any body is
    /// written (like SleepCandidateJournal): the bytes are device-local.
    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    func save(_ value: HistoryInFlightRequest) throws {
        delete()
        try prepareDirectory()
        try value.request.body.write(to: bodyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let meta = Meta(fingerprint: value.fingerprint, jobID: value.jobID, chunk: value.chunk,
                        method: value.request.method, path: value.request.path,
                        headers: ExportedSyncRequest.exportable(value.request.headers), count: value.count)
        try JSONEncoder().encode(meta).write(to: metaURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete() {
        try? FileManager.default.removeItem(at: metaURL)
        try? FileManager.default.removeItem(at: bodyURL)
    }
}

private extension Dictionary where Key == String {
    func mapKeys(_ transform: (String) -> String) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}
