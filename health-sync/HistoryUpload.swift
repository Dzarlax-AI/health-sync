import Foundation

/// Deep HealthKit history upload (the "Upload data again" screen beyond 120 days), plan
/// `2026-12-09-readiness-v5-night-reconstruction.md` §3.
///
/// History mode sends only the minimal sleep package and the metrics in
/// `metricAllowlist`. Workouts are never part of deep history in this release:
/// their HealthKit UUIDs would duplicate or overwrite XML-imported workouts.
enum HistoryUploadPolicy {
    /// D6: the only non-sleep metrics deep history may send. This is the one
    /// compiled constant the release gate records; narrow it here if a metric
    /// fails the server matrix (§3.5). Sleep is governed separately: only the
    /// minimal package in `HistorySleepPackage` is ever sent.
    static let metricAllowlist: Set<String> = ["step_count"]
    /// Days per chunk, oldest first.
    static let chunkDays = 30
    /// The server ignores anything dated before this day
    /// (`EarliestPlausibleHealthDate`).
    static let earliestPlausibleDay = "2000-01-01"
    /// `X-Sync-Kind` value; the server stores it in `processing_kind`.
    static let syncKind = "history"

    /// The allowlisted metrics the user's enabled groups include.
    static func metricKeys(for groups: Set<MetricGroup>) -> [String] {
        metricAllowlist.intersection(HealthKitManager.readKeys(for: groups)).sorted()
    }
}

enum HistoryDepth: String, Codable, CaseIterable, Sendable {
    case oneYear
    case threeYears
    case all
}

/// The single depth picker of "Upload data again". Up to the manual resync
/// limit it re-reads everything through the regular resync path; beyond it
/// it starts the deep history job (sleep and allowlisted metrics only).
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
    /// `[.sleep]` for the sleep package, otherwise empty (metrics by `keys`).
    var groups: Set<MetricGroup>
    /// Metric names (sorted) for a metrics chunk; empty for sleep.
    var keys: [String]
    var start: Date
    var end: Date
    /// Sleep only: the wake dates (`yyyy-MM-dd`) this chunk owns.
    var publishWakeDates: ClosedRange<String>?
    /// Always false in history mode (D2).
    var emitEmptyPeriods: Bool
    /// Always false: history never feeds the sleep candidate journal.
    var candidates: Bool

    var isSleep: Bool { groups.contains(.sleep) }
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

    var finishedSleepChunks: Int { finished(sleep: true) }
    var finishedMetricChunks: Int { finished(sleep: false) }
    var isFinished: Bool { status != .running && status != .paused }

    private func finished(sleep: Bool) -> Int {
        let open = Set(queue.filter { $0.isSleep == sleep }.map(\.number))
        let all = sleep ? sleepChunks : metricChunks
        return all - open.count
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
    /// oldest first, sleep before metrics within a window.
    static func plan(start: Date, end: Date, sleep: Bool, keys: [String],
                     calendar: Calendar, chunkDays: Int = HistoryUploadPolicy.chunkDays) -> [HistoryChunk] {
        var chunks: [HistoryChunk] = []
        var cursor = calendar.startOfDay(for: start)
        while cursor < end {
            let next = min(calendar.date(byAdding: .day, value: chunkDays, to: cursor) ?? end, end)
            if sleep, let owned = ownedWakeDates(start: cursor, end: next, calendar: calendar) {
                chunks.append(.init(number: chunks.count + 1, mode: .history, groups: [.sleep], keys: [],
                                    start: cursor, end: next, publishWakeDates: owned,
                                    emitEmptyPeriods: false, candidates: false))
            }
            if !keys.isEmpty {
                chunks.append(.init(number: chunks.count + 1, mode: .history, groups: [], keys: keys,
                                    start: cursor, end: next, publishWakeDates: nil,
                                    emitEmptyPeriods: false, candidates: false))
            }
            cursor = next
        }
        return chunks
    }

    static func job(depth: HistoryDepth?, start: Date, end: Date, sleep: Bool, keys: [String],
                    calendar: Calendar, id: String = UUID().uuidString) -> HistoryJobState {
        let chunks = plan(start: start, end: end, sleep: sleep, keys: keys, calendar: calendar)
        return HistoryJobState(id: id, depth: depth, start: start, end: end, totalChunks: chunks.count,
                               sleepChunks: chunks.filter(\.isSleep).count,
                               metricChunks: chunks.filter { !$0.isSleep }.count,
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

    /// Pieces for a retry after HTTP 413: halve the interval down to one day,
    /// then split a metrics chunk by metric. Nil when it cannot shrink.
    static func split(_ chunk: HistoryChunk, calendar: Calendar) -> [HistoryChunk]? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: chunk.start),
                                           to: calendar.startOfDay(for: chunk.end)).day ?? 0
        if days > 1, let mid = calendar.date(byAdding: .day, value: days / 2,
                                             to: calendar.startOfDay(for: chunk.start)),
           mid > chunk.start, mid < chunk.end {
            return [piece(chunk, start: chunk.start, end: mid, keys: chunk.keys, calendar: calendar),
                    piece(chunk, start: mid, end: chunk.end, keys: chunk.keys, calendar: calendar)]
        }
        if !chunk.isSleep, chunk.keys.count > 1 {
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
        return chunk.keys.map { "\(day) \($0)" }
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

/// The only sleep objects history mode sends (R2-2): `night_sleep_total`
/// points with their night coverage, plus the period coverage and episodes
/// of the same wake dates. Stage points, daily summaries (`nap_total`) and
/// the `sleep_analysis` summary are dropped: the server would expand the
/// summary into midnight `sleep_*` rows over the XML stage fragments.
enum HistorySleepPackage {
    static func minimal(_ payload: HealthPayload) -> HealthPayload {
        let coverage = payload.data.nightSleepCoverage ?? []
        let covered = Set(coverage.map { "\($0.metricDate)\u{1f}\($0.source)" })
        var nights: [MetricData] = []
        var kept = Set<String>()
        for metric in payload.data.metrics where metric.name == "night_sleep_total" {
            let samples = metric.data.filter { sample in
                guard case .qty(let date, _, let source) = sample else { return false }
                let key = "\(date)\u{1f}\(source)"
                guard covered.contains(key) else { return false }
                kept.insert(key)
                return true
            }
            if !samples.isEmpty { nights.append(MetricData(name: metric.name, units: metric.units, data: samples)) }
        }
        let nightCoverage = coverage.filter { kept.contains("\($0.metricDate)\u{1f}\($0.source)") }
        let dates = Set(nightCoverage.map(\.wakeDate))
        return HealthPayload(
            metrics: nights,
            nightSleepCoverage: nightCoverage,
            sleepPeriodCoverage: (payload.data.sleepPeriodCoverage ?? []).filter { dates.contains($0.wakeDate) },
            completedSleepEpisodes: (payload.data.completedSleepEpisodes ?? []).filter { dates.contains($0.wakeDate) }
        )
    }

    /// Metric chunks: a fixed metric order keeps repeated requests
    /// byte-identical (HealthKit fetches finish in any order).
    static func canonical(_ payload: HealthPayload) -> HealthPayload {
        HealthPayload(metrics: payload.data.metrics.sorted { $0.name < $1.name })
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
}

enum HistoryExportWriter {
    /// Writes `NNNN.body.json` (exact bytes) and `NNNN.request.json`
    /// (method, path, non-secret headers) per request.
    static func write(_ requests: [(name: String, request: ExportedSyncRequest)], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for (name, request) in requests {
            try request.body.write(to: directory.appendingPathComponent("\(name).body.json"), options: .atomic)
            let meta = ["method": request.method, "path": request.path]
                .merging(request.headers.mapKeys { "header:\($0)" }) { $1 }
            try encoder.encode(meta).write(to: directory.appendingPathComponent("\(name).request.json"),
                                           options: .atomic)
        }
    }
}

private extension Dictionary where Key == String {
    func mapKeys(_ transform: (String) -> String) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}
