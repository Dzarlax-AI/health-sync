import Foundation
import HealthKit
import Testing
@testable import health_sync

/// Duplicate or overlapping samples of one source count each moment once.
@MainActor
struct SleepOverlapTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Belgrade")!
        return calendar
    }()
    /// 2025-09-09 23:00; the night wakes on 2025-09-10.
    private var bed: Date { calendar.date(from: DateComponents(year: 2025, month: 9, day: 9, hour: 23))! }

    private typealias Row = (stage: HKCategoryValueSleepAnalysis, from: Double, to: Double)

    /// Rows are hours after `bed`; samples go in HealthKit start order.
    private func build(_ rows: [Row]) -> SleepBuild {
        let records = rows.enumerated().map { n, row in
            SleepSampleRecord(uuid: String(format: "s-%03d", n), source: "RingConn", value: row.stage.rawValue,
                              start: bed.addingTimeInterval(row.from * 3600), end: bed.addingTimeInterval(row.to * 3600))
        }.sorted { $0.start < $1.start }
        return HealthKitManager.buildSleep(records: records, windowStart: bed.addingTimeInterval(-3 * 86400),
                                           queryEnd: bed.addingTimeInterval(3 * 86400), calendar: calendar,
                                           emitEmptyPeriods: false)
    }

    private struct Night: Equatable {
        var deep = 0.0, rem = 0.0, core = 0.0, awake = 0.0, total = 0.0, main = 0.0, nap = 0.0
    }

    /// The aggregates by wake date, rounded to a millionth of an hour.
    private func nights(_ build: SleepBuild) -> [String: Night] {
        func round(_ x: Double) -> Double { (x * 1e6).rounded() / 1e6 }
        var out: [String: Night] = [:]
        for metric in build.metrics {
            for sample in metric.data {
                switch (metric.name, sample) {
                case ("sleep_analysis", .sleep(let date, let deep, let rem, let core, let awake, let total, _)):
                    let day = String(date.prefix(10))
                    out[day, default: Night()].deep = round(deep)
                    out[day, default: Night()].rem = round(rem)
                    out[day, default: Night()].core = round(core)
                    out[day, default: Night()].awake = round(awake)
                    out[day, default: Night()].total = round(total)
                case ("night_sleep_total", .qty(let date, let value, _)):
                    out[String(date.prefix(10)), default: Night()].main = round(value)
                case ("nap_total", .qty(let date, let value, _)):
                    out[String(date.prefix(10)), default: Night()].nap = round(value)
                default: break
                }
            }
        }
        return out
    }

    private func segments(_ build: SleepBuild, _ name: String) -> Int {
        build.metrics.first { $0.name == name }?.data.count ?? 0
    }

    private let staged: [Row] = [(.asleepCore, 0, 2), (.asleepDeep, 2, 3), (.awake, 3, 3.25),
                                 (.asleepREM, 3.25, 4.25), (.asleepCore, 4.25, 6.25)]
    private let stagedNight = Night(deep: 1, rem: 1, core: 4, awake: 0.25, total: 6, main: 6)

    @Test func ordinaryNightIsUnchanged() {
        #expect(nights(build(staged)) == ["2025-09-10": stagedNight])
    }

    /// The durations are added exactly as before, to the last bit.
    @Test func samplesWithoutOverlapKeepTheirExactDuration() {
        let rows: [Row] = [(.asleepCore, 0, 0.7), (.asleepDeep, 0.7, 1.9), (.awake, 1.9, 2.03), (.asleepREM, 2.1, 3.3)]
        let samples = rows.map {
            SleepSampleRecord(uuid: "", source: "RingConn", value: $0.stage.rawValue,
                              start: bed.addingTimeInterval($0.from * 3600), end: bed.addingTimeInterval($0.to * 3600))
        }
        #expect(HealthKitManager.countedSleepHours([samples]) == [samples.map { $0.end.timeIntervalSince($0.start) / 3600.0 }])
    }

    @Test func exactDuplicatesCountOnce() {
        let doubled = build(staged + staged)
        #expect(nights(doubled) == ["2025-09-10": stagedNight])
        // Segments are sent as before; the server collapses equal keys.
        #expect(segments(doubled, "sleep_core") == 4)
        #expect(segments(doubled, "sleep_awake") == 2)
    }

    @Test func partialOverlapOfOneStageCountsTheUnion() {
        #expect(nights(build([(.asleepCore, 0, 3), (.asleepCore, 2, 5), (.awake, 5, 5.5), (.awake, 5.25, 5.75)]))
                == ["2025-09-10": Night(core: 5, awake: 0.75, total: 5, main: 5)])
    }

    @Test func conflictingStagesFollowTheOrderAndKeepTheSum() {
        // Deep beats REM, REM beats core, a stage beats awake.
        let night = nights(build([(.asleepCore, 0, 4), (.asleepREM, 1, 3), (.asleepDeep, 2, 2.5), (.awake, 3.5, 4.5)]))
        #expect(night == ["2025-09-10": Night(deep: 0.5, rem: 1.5, core: 2, awake: 0.5, total: 4, main: 4)])
    }

    @Test func aNestedSampleDoesNotSplitTheNight() {
        // The nested sample ends before midnight; the night still wakes on 09-10.
        #expect(nights(build([(.asleepCore, 0, 7), (.asleepCore, 0, 0.25), (.asleepDeep, 4, 5)]))
                == ["2025-09-10": Night(deep: 1, core: 6, total: 7, main: 7)])
    }

    @Test func twoSessionsInADayAreEachCountedOnce() {
        let nap: [Row] = [(.asleepCore, 15, 16), (.asleepCore, 15.5, 16.5)]
        #expect(nights(build(staged + staged + nap + nap))
                == ["2025-09-10": Night(deep: 1, rem: 1, core: 5.5, awake: 0.25, total: 7.5, main: 6, nap: 1.5)])
    }

    @Test func coarseOnlySourceCountsOnce() {
        let rows: [Row] = [(.inBed, 0, 8), (.asleepUnspecified, 0, 4), (.awake, 4, 4.25), (.asleepUnspecified, 4.25, 7)]
        let expected = ["2025-09-10": Night(awake: 0.25, total: 6.75, main: 6.75)]
        #expect(nights(build(rows)) == expected)
        #expect(nights(build(rows + rows)) == expected)
        #expect(nights(build([(.asleepUnspecified, 0, 5), (.asleepUnspecified, 3, 7)]))
                == ["2025-09-10": Night(total: 7, main: 7)])
        // Awake inside a coarse block is the more specific label.
        #expect(nights(build([(.asleepUnspecified, 0, 7), (.awake, 2, 2.5)]))
                == ["2025-09-10": Night(awake: 0.5, total: 6.5, main: 6.5)])
    }

    @Test func coarseLayerOverStagesIsStillIgnored() {
        #expect(nights(build([(.asleepUnspecified, 0, 6.25)] + staged)) == ["2025-09-10": stagedNight])
    }

    /// The coarse block and the stages fall into two sessions here.
    @Test func overlapAcrossSessionsCountsOnce() {
        let night = nights(build([(.asleepUnspecified, 0, 7), (.awake, 0, 0.25), (.asleepCore, 1, 7)]))
        #expect(night["2025-09-10"]?.total == 6.75)
        #expect(night["2025-09-10"].map { $0.main + $0.nap } == 6.75)
    }

    @Test func sourcesDoNotAffectEachOther() {
        // The same hours from a second device are a separate night total.
        let records = ["RingConn", "Apple Watch"].flatMap { source in
            staged.map {
                SleepSampleRecord(uuid: source, source: source, value: $0.stage.rawValue,
                                  start: bed.addingTimeInterval($0.from * 3600), end: bed.addingTimeInterval($0.to * 3600))
            }
        }.sorted { $0.start < $1.start }
        let build = HealthKitManager.buildSleep(records: records, windowStart: bed.addingTimeInterval(-3 * 86400),
                                                queryEnd: bed.addingTimeInterval(3 * 86400), calendar: calendar)
        let totals = build.metrics.first { $0.name == "night_sleep_total" }?.data.compactMap { sample -> Double? in
            if case .qty(_, let value, _) = sample { value } else { nil }
        }
        #expect(totals == [6, 6])
    }
}
