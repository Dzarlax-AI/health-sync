import Foundation
import HealthKit
import Testing
@testable import health_sync

/// Build 1.1 (4): history requests are capped by encoded size before they
/// are sent, the session total matches the requests actually posted, and the
/// export manifest reports sleep sources.
@MainActor
struct HistoryByteCapTests {
    private let calendar = Calendar.current
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))! }
    private let vitalsOnly = HistoryScope(sleep: false, metricGroups: [.vitals], workouts: false, workoutHRTimeline: false)

    /// Dense heart rate: one sample every `step` seconds in `[start, end)`.
    private func dense(from start: Date, to end: Date, every step: TimeInterval) -> [(Date, String)] {
        var out: [(Date, String)] = []
        var t = start
        while t < end {
            out.append((t, formatForServer(t)))
            t = t.addingTimeInterval(step)
        }
        return out
    }

    /// The samples a start-owned read of `[since, until)` returns.
    private func payload(_ samples: [(Date, String)], _ since: Date, _ until: Date?) -> HealthPayload {
        let lower = samples.partitionIndex { $0.0 >= since }
        let upper = until.map { u in samples.partitionIndex { $0.0 >= u } } ?? samples.count
        guard lower < upper else { return HealthPayload(metrics: []) }
        return HealthPayload(metrics: [.init(name: "heart_rate", units: "bpm",
                                             data: samples[lower..<upper].map { .avg(date: $0.1, value: 61, source: "Watch") })])
    }

    private func dates(_ payloads: [HealthPayload]) -> [String] {
        payloads.flatMap { $0.data.metrics.flatMap { metric in
            metric.data.map { sample -> String in
                switch sample {
                case .qty(let date, _, _), .avg(let date, _, _), .sleep(let date, _, _, _, _, _, _): date
                }
            }
        } }
    }

    private func savedJob(_ state: InMemoryTestSyncState, start: Date, end: Date, scope: HistoryScope) {
        state.value.initialSleepHistoryState = .notRequired
        state.value.historyJob = HistoryPlanner.job(depth: .oneYear, start: start, end: end, scope: scope,
                                                    calendar: calendar, id: "job-cap")
    }

    /// A transport that answers 413 above the server limit, to prove no
    /// request ever needs the round trip.
    private func capped(_ transport: SuccessTestTransport, _ rejected: Box) {
        transport.metricErrorProvider = { payload, _ in
            // ~70 bytes per heart-rate sample on the wire.
            guard payload.pointCount * 70 > 16 << 20 else { return nil }
            rejected.value += 1
            return .http(status: 413, retryAfter: nil)
        }
    }

    final class Box { var value = 0 }

    // MARK: Size cap before sending

    @Test func oversizedMonthIsSplitUnderTheCapWithoutA413() async throws {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -30, to: end)!
        let samples = dense(from: start, to: end, every: 10) // ~18 MB as one request
        let state = InMemoryTestSyncState(); savedJob(state, start: start, end: end, scope: vitalsOnly)
        let health = EmptyTestHealthData(), transport = SuccessTestTransport(), rejected = Box()
        health.metricsPayload = { groups, since, until in
            groups.contains(.vitals) ? self.payload(samples, since, until) : HealthPayload(metrics: [])
        }
        capped(transport, rejected)
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, groups: [.vitals],
                                            clock: { self.now })
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(rejected.value == 0)
        #expect(transport.sentBodies.count > 1)
        #expect(transport.sentBodies.allSatisfy { $0.count <= HistoryUploadPolicy.targetRequestBytes })
        // The union of the pieces is exactly the original chunk.
        let sent = dates(transport.metricPayloads)
        #expect(sent.count == samples.count)
        #expect(Set(sent) == Set(samples.map(\.1)))
        // Pieces keep the chunk number; the session counts one chunk.
        #expect(transport.sessions.allSatisfy { $0?.chunk == 1 && $0?.total == 1 })
        #expect(job.oversized.isEmpty && job.incompleteDates.isEmpty)
    }

    @Test func denseSingleMetricDayIsSplitByKeyThenByHours() async throws {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -1, to: end)!
        let samples = dense(from: start, to: end, every: 0.5) // ~12 MB of heart rate in one day
        let state = InMemoryTestSyncState(); savedJob(state, start: start, end: end, scope: vitalsOnly)
        let health = EmptyTestHealthData(), transport = SuccessTestTransport(), rejected = Box()
        health.metricsPayload = { groups, since, until in
            groups.contains(.vitals) ? self.payload(samples, since, until) : HealthPayload(metrics: [])
        }
        capped(transport, rejected)
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, groups: [.vitals],
                                            clock: { self.now })
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(rejected.value == 0)
        #expect(transport.sentBodies.count >= 2)
        #expect(transport.sentBodies.allSatisfy { $0.count <= HistoryUploadPolicy.targetRequestBytes })
        let sent = dates(transport.metricPayloads)
        #expect(sent.count == samples.count)
        #expect(Set(sent) == Set(samples.map(\.1)))
        // Only heart rate is sent, from hour pieces shorter than the day.
        #expect(transport.metricPayloads.allSatisfy { $0.data.metrics.map(\.name) == ["heart_rate"] })
        #expect(health.historyMetricsFetches.contains { $0.until.timeIntervalSince($0.since) <= 12 * 3600 })
        #expect(job.queue.isEmpty)
    }

    @Test func plannerSplitsBySortedKeysThenHoursAndPartitionsTheDay() throws {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let day = HistoryChunk(number: 9, mode: .history, groups: [.vitals], keys: [], start: start, end: end,
                               publishWakeDates: nil, emitEmptyPeriods: false, candidates: false)
        let keys = HealthKitManager.readKeys(for: [.vitals]).sorted()
        let halves = try #require(HistoryPlanner.split(day, calendar: calendar))
        #expect(halves.count == 2)
        #expect(halves.flatMap(\.keys) == keys)
        #expect(halves.allSatisfy { $0.number == 9 && $0.start == start && $0.end == end && $0.groups == [.vitals] })
        // Down to one key, then hour ranges down to one hour.
        var single = day
        single.keys = ["heart_rate"]
        var leaves: [HistoryChunk] = []
        var queue = [single]
        while let head = queue.first {
            queue.removeFirst()
            if let pieces = HistoryPlanner.split(head, calendar: calendar) {
                queue.insert(contentsOf: pieces, at: 0)
            } else {
                leaves.append(head)
            }
        }
        #expect(leaves.allSatisfy { $0.keys == ["heart_rate"] && $0.number == 9 })
        #expect(leaves.allSatisfy { $0.end.timeIntervalSince($0.start) == 3600 })
        #expect(leaves.first?.start == start && leaves.last?.end == end)
        for pair in zip(leaves, leaves.dropFirst()) { #expect(pair.0.end == pair.1.start) }
        // Every hour bucket and record has exactly one owner among the pieces.
        let options = HealthReadOptions.history(calendar.timeZone)
        for minute in stride(from: 0, to: 24 * 60, by: 7) {
            let instant = start.addingTimeInterval(Double(minute) * 60)
            #expect(leaves.filter { options.owns(instant, since: $0.start, until: $0.end) }.count == 1)
        }
        // Sleep and workouts never split below a day.
        var sleep = day; sleep.groups = [.sleep]; sleep.publishWakeDates = "2026-12-09"..."2026-12-09"
        #expect(HistoryPlanner.split(sleep, calendar: calendar) == nil)
    }

    @Test func sizeDecisionSplitsSendsOrRecordsTooLarge() throws {
        let start = calendar.startOfDay(for: now)
        let hour = HistoryChunk(number: 3, mode: .history, groups: [.vitals], keys: ["heart_rate"],
                                start: start, end: start.addingTimeInterval(3600),
                                publishWakeDates: nil, emitEmptyPeriods: false, candidates: false)
        var day = hour; day.end = calendar.date(byAdding: .day, value: 1, to: start)!
        let target = HistoryUploadPolicy.targetRequestBytes
        #expect(!HistoryPlanner.isTooLarge(bytes: target, day, calendar: calendar))
        #expect(HistoryPlanner.isTooLarge(bytes: target + 1, day, calendar: calendar))
        // The smallest piece is still sent below the hard limit…
        #expect(!HistoryPlanner.isTooLarge(bytes: 12 << 20, hour, calendar: calendar))
        // …and recorded as too large above it, with the reason, never sent.
        #expect(HistoryPlanner.isTooLarge(bytes: HistoryUploadPolicy.maxRequestBytes + 1, hour, calendar: calendar))
        #expect(HistoryUploadPolicy.maxRequestBytes < 16 << 20)
        var job = HistoryJobState(id: "j", start: start, end: day.end, totalChunks: 1, sleepChunks: 0, metricChunks: 1,
                                  queue: [hour], status: .running)
        HistoryPlanner.advance(&job, .tooLarge, calendar: calendar)
        #expect(job.status == .incomplete)
        #expect(job.oversized == [hour])
        let date = HistoryPlanner.wakeDate(start, calendar: calendar)
        #expect(job.incompleteDates == ["\(date) 00:00–01:00 heart_rate (too large to send)"])
    }

    // MARK: Session total

    @Test func sessionTotalCountsOnlyPostedHealthChunks() async throws {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -75, to: end)! // 3 windows
        let scope = HistoryScope(sleep: true, metricGroups: [.activity], workouts: true, workoutHRTimeline: false)
        let state = InMemoryTestSyncState(); savedJob(state, start: start, end: end, scope: scope)
        let firstWindowEnd = calendar.date(byAdding: .day, value: 30, to: start)!
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        // No sleep in the first window: that chunk sends nothing.
        health.historySleep = { since, _, owned in
            since < firstWindowEnd ? HealthPayload(metrics: []) : HealthPayload(metrics: [
                .init(name: "sleep_analysis", units: "hr",
                      data: [.sleep(date: "\(owned.lowerBound) 00:00:00 +0100", deep: 1, rem: 1, core: 4, awake: 0,
                                    total: 6, source: "Watch")])])
        }
        health.metricsPayload = { _, since, _ in
            HealthPayload(metrics: [.init(name: "step_count", units: "count",
                                          data: [.qty(date: formatForServer(since), value: 10, source: "iPhone")])])
        }
        health.workouts = [WorkoutItem(id: "w", name: "Walking", start: "s", end: "e", duration: 60, isIndoor: false,
                                       location: "Outdoor", avgHeartRate: nil, maxHeartRate: nil, activeEnergyBurned: nil,
                                       intensity: nil, distance: nil, avgSpeed: nil, maxSpeed: nil, elevationUp: nil,
                                       temperature: nil, humidity: nil, heartRateData: [], stepCount: [])]
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, workoutsEnabled: true,
                                            groups: [.sleep, .activity], clock: { self.now })
        await engine.resumeHistoryUpload()
        let job = try #require(state.value.historyJob)
        #expect(job.status == .completed)
        #expect(job.totalChunks == 9)
        let sessions = transport.sessions.compactMap { $0 }
        // 2 sleep + 3 metrics requests; workouts and the empty chunk never count.
        #expect(sessions.count == 5)
        #expect(Set(sessions.compactMap(\.chunk)).count == 5)
        #expect(sessions.allSatisfy { $0.total == 5 })
        #expect(job.sessionTotal == 5)
        #expect(Set(job.postedChunks ?? []) == Set(sessions.compactMap(\.chunk)))
    }

    @Test func sessionTotalShrinksAsEmptyChunksAreFound() {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 60, to: start)!
        let scope = HistoryScope(sleep: true, metricGroups: [.activity], workouts: true, workoutHRTimeline: false)
        var job = HistoryPlanner.job(depth: .oneYear, start: start, end: end, scope: scope, calendar: calendar, id: "t")
        #expect(job.totalChunks == 6)
        #expect(job.sessionTotal == 4) // workouts never count
        HistoryPlanner.advance(&job, .accepted(points: 0, posted: false), calendar: calendar) // empty sleep
        #expect(job.sessionTotal == 3)
        HistoryPlanner.advance(&job, .accepted(points: 5), calendar: calendar) // metrics
        HistoryPlanner.advance(&job, .accepted(points: 1), calendar: calendar) // workouts
        #expect(job.sessionTotal == 3)
        // A job saved before posted chunks were recorded counts finished ones.
        job.postedChunks = nil
        #expect(job.sessionTotal == Set(job.finishedChunks + job.queue.filter { !$0.isWorkouts }.map(\.number)).count)
    }

    // MARK: Export

    @Test func exportSplitsLikeTheRunnerAndReportsSleepSources() async throws {
        let health = EmptyTestHealthData()
        let first = calendar.date(byAdding: .day, value: -20, to: calendar.startOfDay(for: now))!
        health.earliestSample = first
        let samples = dense(from: first, to: calendar.startOfDay(for: now), every: 10) // ~12 MB
        health.metricsPayload = { groups, since, until in
            groups.contains(.vitals) ? self.payload(samples, since, until) : HealthPayload(metrics: [])
        }
        health.sleepCensus = ["com.huami.midong": ["2020": ["asleepUnspecified": 3, "awake": 1]]]
        let state = InMemoryTestSyncState()
        state.value.initialSleepHistoryState = .notRequired
        let engine = try makeTestSyncEngine(state: state, health: health, transport: SuccessTestTransport(),
                                            groups: [.sleep, .vitals], clock: { self.now })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cap-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = try #require(try await engine.exportHistoryRequests(depth: .all, to: directory).first)
        let entries = try ZipArchiveReader.entries(Data(contentsOf: archive))
        let bodies = entries.filter { $0.name.hasSuffix(".body.json") }
        #expect(bodies.map(\.name) == ["0002-001-metrics.body.json", "0002-002-metrics.body.json"])
        #expect(bodies.allSatisfy { $0.data.count <= HistoryUploadPolicy.targetRequestBytes })
        for meta in entries where meta.name.hasSuffix(".request.json") {
            let fields = try #require(JSONSerialization.jsonObject(with: meta.data) as? [String: String])
            #expect(fields["header:X-Sync-Session-Total"] == "1")
            #expect(fields["header:X-Sync-Chunk"] == "2")
        }
        let manifestEntry = try #require(entries.first { $0.name == "manifest.json" })
        let manifest = try JSONDecoder().decode(HistoryExportManifest.self, from: manifestEntry.data)
        #expect(manifest.plannedChunks == 2)
        #expect(manifest.requests == .init(sleep: 0, metrics: 2, workouts: 0))
        #expect(manifest.splits == 1 && manifest.sessionTotal == 1 && manifest.tooLarge == nil)
        #expect(manifest.sleepSources == health.sleepCensus)
        #expect(engine.exportProgress?.done == engine.exportProgress?.planned)
    }

    // MARK: Sleep sources

    @Test func sleepCensusCountsSamplesPerBundleYearAndValue() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let d2020 = utc.date(from: DateComponents(year: 2020, month: 8, day: 1, hour: 23))!
        let d2022 = utc.date(from: DateComponents(year: 2022, month: 3, day: 1, hour: 23))!
        let rows: [HealthKitManager.SleepCensusRow] = [
            .init(bundle: "com.huami.midong", start: d2020, value: HKCategoryValueSleepAnalysis.inBed.rawValue),
            .init(bundle: "com.huami.midong", start: d2020, value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue),
            .init(bundle: "com.huami.midong", start: d2020, value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue),
            .init(bundle: "com.huami.midong", start: d2022, value: HKCategoryValueSleepAnalysis.awake.rawValue),
            .init(bundle: "com.apple.health", start: d2022, value: HKCategoryValueSleepAnalysis.asleepREM.rawValue),
            .init(bundle: "com.apple.health", start: d2022, value: 99),
        ]
        let census = HealthKitManager.sleepCensus(rows, timeZone: TimeZone(identifier: "UTC")!)
        #expect(census["com.huami.midong"]?["2020"] == ["inBed": 1, "asleepUnspecified": 2])
        #expect(census["com.huami.midong"]?["2022"] == ["awake": 1])
        #expect(census["com.apple.health"]?["2022"] == ["asleepREM": 1, "value99": 1])
    }

    /// A third-party band that writes coarse `asleepUnspecified` with
    /// `inBed` and `awake` (as Zepp Life did in 2020–2022) yields a night,
    /// segments and completed episodes in history mode: nothing filters it.
    @Test func thirdPartyCoarseSleepIsSentInHistory() {
        var belgrade = Calendar(identifier: .gregorian); belgrade.timeZone = TimeZone(identifier: "Europe/Belgrade")!
        let bed = belgrade.date(from: DateComponents(year: 2020, month: 8, day: 1, hour: 23, minute: 30))!
        func record(_ n: Int, _ value: HKCategoryValueSleepAnalysis, _ offsetMin: Double, _ minutes: Double) -> SleepSampleRecord {
            SleepSampleRecord(uuid: "zepp-\(n)", source: "Zepp Life", value: value.rawValue,
                              start: bed.addingTimeInterval(offsetMin * 60),
                              end: bed.addingTimeInterval((offsetMin + minutes) * 60))
        }
        let records = [record(1, .inBed, 0, 480), record(2, .asleepUnspecified, 10, 200),
                       record(3, .awake, 210, 10), record(4, .asleepUnspecified, 220, 240)]
        let windowStart = belgrade.date(byAdding: .day, value: -3, to: bed)!
        let windowEnd = belgrade.date(byAdding: .day, value: 3, to: bed)!
        let build = HealthKitManager.buildSleep(records: records, windowStart: windowStart, queryEnd: windowEnd,
                                                calendar: belgrade, emitEmptyPeriods: false,
                                                publishWakeDates: "2020-08-02"..."2020-08-02")
        let byName = Dictionary(uniqueKeysWithValues: build.metrics.map { ($0.name, $0.data.count) })
        #expect(byName["night_sleep_total"] == 1)
        #expect(byName["sleep_unspecified"] == 2)
        #expect(byName["sleep_awake"] == 1)
        #expect(build.completedSleepEpisodes.count == 2)
        #expect(build.completedSleepEpisodes.allSatisfy { $0.source == "Zepp Life" && $0.wakeDate == "2020-08-02" })
    }
}

private extension Array {
    /// The first index whose element satisfies `predicate` (which must be
    /// false then true along the array).
    func partitionIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
