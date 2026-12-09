import Foundation
import HealthKit
import Testing
@testable import health_sync

/// Plan §3.4 tests 1–3: wake-date ownership, chunk union equals one large
/// read, and no empty periods in history mode.
@MainActor
struct HistorySleepBuildTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Belgrade")!
        return calendar
    }()
    private let far = Date(timeIntervalSince1970: 4_000_000_000)

    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func value(_ stage: HKCategoryValueSleepAnalysis) -> Int { stage.rawValue }

    /// Every night has a staged Apple Watch session (with the coarse overlay
    /// it emits), a RingConn coarse session and, every fifth day, a nap. Some
    /// days have no samples, and one has only inBed/awake.
    private func fixture(from first: Date, days: Int, holes: Set<Int> = [], awakeOnly: Set<Int> = []) -> [SleepSampleRecord] {
        var out: [SleepSampleRecord] = []
        var n = 0
        func add(_ source: String, _ v: HKCategoryValueSleepAnalysis, _ start: Date, _ minutes: Int) {
            n += 1
            out.append(.init(uuid: String(format: "00000000-0000-0000-0000-%012d", n), source: source,
                             value: value(v), start: start, end: start.addingTimeInterval(Double(minutes) * 60)))
        }
        for i in 0..<days {
            let wake = calendar.date(byAdding: .day, value: i, to: first)!
            guard !holes.contains(i) else { continue }
            let bed = calendar.date(byAdding: .minute, value: -60 - (i % 3) * 20, to: wake)! // 23:00 … 22:20
            if awakeOnly.contains(i) {
                add("Alexey's Apple Watch", .inBed, bed, 400)
                add("Alexey's Apple Watch", .awake, bed.addingTimeInterval(3600), 30)
                continue
            }
            add("Alexey's Apple Watch", .inBed, bed.addingTimeInterval(-600), 10)
            add("Alexey's Apple Watch", .asleepUnspecified, bed, 450)
            let stages: [HKCategoryValueSleepAnalysis] = [.asleepCore, .asleepDeep, .asleepCore, .asleepREM, .awake]
            var cursor = bed
            for k in 0..<15 {
                add("Alexey's Apple Watch", stages[(k + i) % stages.count], cursor, 30)
                cursor = cursor.addingTimeInterval(30 * 60)
            }
            add("RingConn", .asleepUnspecified, bed.addingTimeInterval(1800), 380 + (i % 4) * 10)
            if i % 5 == 0 {
                add("Alexey's Apple Watch", .asleepCore, calendar.date(byAdding: .hour, value: 14, to: wake)!, 40)
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The HealthKit predicate: every sample that intersects the window.
    private func read(_ samples: [SleepSampleRecord], _ start: Date, _ end: Date) -> [SleepSampleRecord] {
        samples.filter { $0.end > start && $0.start < end }
    }

    private func build(_ samples: [SleepSampleRecord], start: Date, end: Date,
                       empty: Bool = false, own: Bool = true) -> SleepBuild {
        let window = HealthKitManager.sleepReadWindow(since: start, until: end, now: far, history: true)
        return HealthKitManager.buildSleep(
            records: read(samples, window.start, window.end), windowStart: window.start, queryEnd: window.end,
            calendar: calendar, emitEmptyPeriods: empty,
            publishWakeDates: own ? HistoryPlanner.ownedWakeDates(start: start, end: end, calendar: calendar) : nil
        )
    }

    private func encoded<T: Encodable>(_ values: [T]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return values.map { String(decoding: try! encoder.encode($0), as: UTF8.self) }.sorted()
    }

    /// Every result type as sorted, encoded rows (hashes included).
    private func rows(_ builds: [SleepBuild]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for build in builds {
            for metric in build.metrics { out[metric.name, default: []] += encoded(metric.data) }
            out["night_sleep_coverage", default: []] += encoded(build.nightSleepCoverage)
            out["sleep_period_coverage", default: []] += encoded(build.sleepPeriodCoverage)
            out["completed_sleep_episodes", default: []] += encoded(build.completedSleepEpisodes)
        }
        return out.mapValues { $0.sorted() }
    }

    // MARK: 1. Coverage and ownership

    @Test func chunksCoverTheRangeWithoutHolesAndOwnEachWakeDateOnce() {
        let start = day(2025, 3, 3), end = day(2025, 11, 7) // spans both DST changes
        let chunks = HistoryPlanner.plan(start: start, end: end, scope: .init(sleep: true, metricGroups: [.activity], workouts: true, workoutHRTimeline: false), calendar: calendar)
        let sleep = chunks.filter(\.isSleep)
        #expect(sleep.first?.start == start)
        #expect(sleep.last?.end == end)
        for pair in zip(sleep, sleep.dropFirst()) { #expect(pair.0.end == pair.1.start) }
        #expect(chunks.map(\.number) == Array(1...chunks.count))
        #expect(chunks.allSatisfy { !$0.emitEmptyPeriods && !$0.candidates })

        var owners: [String: Int] = [:]
        var cursor = start
        var expected: [String] = []
        while cursor < end {
            expected.append(HistoryPlanner.wakeDate(cursor, calendar: calendar))
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        for chunk in sleep {
            for date in expected where chunk.publishWakeDates!.contains(date) { owners[date, default: 0] += 1 }
        }
        #expect(owners.count == expected.count)
        #expect(owners.values.allSatisfy { $0 == 1 })
    }

    // MARK: 2. Union of chunks equals one large read

    @Test func unionOfChunksEqualsOneLargeReadForEveryResultType() throws {
        let start = day(2025, 2, 20), end = day(2025, 5, 18)
        let samples = fixture(from: calendar.date(byAdding: .day, value: -3, to: start)!, days: 95,
                              holes: [10, 11, 40], awakeOnly: [25])
        let big = build(samples, start: start, end: end)
        let chunks = HistoryPlanner.plan(start: start, end: end, scope: .init(sleep: true, metricGroups: [], workouts: false, workoutHRTimeline: false), calendar: calendar)
        #expect(chunks.count == 3)
        let parts = chunks.map { build(samples, start: $0.start, end: $0.end) }

        let whole = rows([big]), union = rows(parts)
        #expect(Set(whole.keys) == Set(union.keys))
        for (name, expected) in whole {
            #expect(union[name] == expected, "\(name) differs between chunks and one read")
        }
        // Every type is actually exercised, including both DST-adjacent nights.
        for name in ["sleep_analysis", "night_sleep_total", "nap_total", "sleep_deep", "sleep_rem",
                     "sleep_core", "sleep_awake", "night_sleep_coverage", "sleep_period_coverage",
                     "completed_sleep_episodes"] {
            #expect(!(whole[name] ?? []).isEmpty, "\(name) is empty in the fixture")
        }
        #expect(big.sleepPeriodCoverage.contains { $0.wakeDate == "2025-03-30" })
    }

    @Test func aChunkThatSeesOnlyANapDoesNotPublishTheNeighbouringNight() {
        // A night waking on the first day after the chunk: only the following
        // chunk owns it, even though this chunk's extended window reads it.
        let start = day(2025, 6, 1), end = day(2025, 6, 2)
        let samples = fixture(from: day(2025, 5, 31), days: 3)
        let build = build(samples, start: start, end: end)
        #expect(Set(build.sleepPeriodCoverage.map(\.wakeDate)) == ["2025-06-01"])
        #expect(Set(build.nightSleepCoverage.map(\.wakeDate)) == ["2025-06-01"])
        let nights = build.metrics.first { $0.name == "night_sleep_total" }?.data ?? []
        #expect(nights.count == 2) // Watch + RingConn, both waking on 06-01
    }

    // MARK: 3. No empty periods in history mode

    @Test func emptyMonthSendsNoPeriodsInHistoryButStillDoesInRegularSync() {
        let start = day(2025, 4, 1), end = day(2025, 5, 1)
        let history = build([], start: start, end: end)
        #expect(history.sleepPeriodCoverage.isEmpty)
        #expect(history.metrics.isEmpty)
        let regular = build([], start: start, end: end, empty: true, own: false)
        #expect(regular.sleepPeriodCoverage.count >= 30)
    }

    @Test func monthWithAHoleSkipsOnlyTheEmptyDays() {
        let start = day(2025, 4, 1), end = day(2025, 5, 1)
        let samples = fixture(from: day(2025, 3, 29), days: 36, holes: [10, 11, 12]) // 04-08 … 04-10
        let history = build(samples, start: start, end: end)
        let dates = Set(history.sleepPeriodCoverage.map(\.wakeDate))
        #expect(!dates.contains("2025-04-08") && !dates.contains("2025-04-09") && !dates.contains("2025-04-10"))
        #expect(dates.contains("2025-04-07") && dates.contains("2025-04-11"))
        #expect(dates.count == 27)
        let regular = build(samples, start: start, end: end, empty: true)
        #expect(Set(regular.sleepPeriodCoverage.map(\.wakeDate)).contains("2025-04-09"))
    }

    @Test func dayWithOnlyInBedOrAwakeIsNotAnEmptyAttestationInHistory() {
        let start = day(2025, 4, 1), end = day(2025, 4, 8)
        let samples = fixture(from: day(2025, 3, 30), days: 10, awakeOnly: [5]) // 04-04
        let history = build(samples, start: start, end: end)
        #expect(!history.sleepPeriodCoverage.contains { $0.wakeDate == "2025-04-04" })
        #expect(!history.completedSleepEpisodes.contains { $0.wakeDate == "2025-04-04" })
        let regular = build(samples, start: start, end: end, empty: true)
        #expect(regular.sleepPeriodCoverage.contains { $0.wakeDate == "2025-04-04" })
    }

    @Test func previouslyFilledPeriodIsNotReplacedByAnEmptyReupload() {
        // First upload had the night of 04-06; the samples were later removed
        // from HealthKit. A history re-upload must not attest it as empty.
        let start = day(2025, 4, 1), end = day(2025, 4, 10)
        let before = fixture(from: day(2025, 3, 30), days: 12)
        #expect(build(before, start: start, end: end).sleepPeriodCoverage.contains { $0.wakeDate == "2025-04-06" })
        let after = fixture(from: day(2025, 3, 30), days: 12, holes: [7])
        let reupload = build(after, start: start, end: end)
        #expect(!reupload.sleepPeriodCoverage.contains { $0.wakeDate == "2025-04-06" })
        #expect(reupload.sleepPeriodCoverage.count == 8)
    }

    @Test func regularReadWindowIsUnchanged() {
        let now = day(2025, 4, 10, 9)
        let since = day(2025, 4, 9, 8)
        let window = HealthKitManager.sleepReadWindow(since: since, until: nil, now: now, history: false)
        #expect(window.start == now.addingTimeInterval(-7 * 86400))
        #expect(window.end == now)
        let history = HealthKitManager.sleepReadWindow(since: since, until: day(2025, 4, 10), now: now, history: true)
        #expect(history.start == since.addingTimeInterval(-36 * 3600))
        #expect(history.end == now) // never past the actual query time
    }
}
