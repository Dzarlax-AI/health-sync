import Foundation
import Testing
@testable import health_sync

/// Summed metrics keep one sample per source and start (the longest) and
/// keep the per-hour source rule (Watch first, then iPhone).
struct SummedSampleDedupTests {
    private typealias S = SummedSampleDedup.Sample
    private typealias B = SummedSampleDedup.Bucket

    private let t0 = Date(timeIntervalSince1970: 1_564_524_000) // an hour boundary
    private func h(_ hours: Double) -> Date { t0.addingTimeInterval(hours * 3600) }

    private let withings = "com.withings.wiScaleNG"
    private let watch = "com.apple.health.WATCH"
    private let phone = "com.apple.health.PHONE"

    /// Hour buckets [h(i), h(i+1)) whose chosen-source value is the plain
    /// HealthKit sum of `samples` from `bundle` (what HealthKit reports).
    private func buckets(_ hours: Int, samples: [S], chosen: (Int) -> (name: String, bundle: String)) -> [B] {
        let empty = (0..<hours).map { B(start: h(Double($0)), end: h(Double($0 + 1)), sourceName: nil,
                                        sourceBundle: nil, value: nil, isMergedSum: true) }
        let raw = SummedSampleDedup.contributions(of: samples, buckets: empty)
        return (0..<hours).map { i in
            let c = chosen(i)
            let v = raw[c.bundle]?[i]
            return B(start: h(Double(i)), end: h(Double(i + 1)), sourceName: c.name, sourceBundle: c.bundle,
                     value: v, isMergedSum: false)
        }
    }

    private func sample(_ uuid: String, _ bundle: String, _ start: Date, _ end: Date, _ value: Double) -> S {
        S(uuid: uuid, sourceBundle: bundle, start: start, end: end, value: value)
    }

    /// An app that shares the chosen source's name but gave no value is not named.
    @Test func onlyContributingAppsNameTheirDevice() {
        func s(_ bundle: String, _ model: String, _ start: Double, _ end: Double) -> S {
            S(uuid: "\(bundle)\(start)", sourceBundle: bundle, start: h(start), end: h(end), value: 1,
              device: MetricSource(source: "Shared", bundle: bundle, productType: model))
        }
        func b(_ hour: Int, merged: Bool = false) -> B {
            B(start: h(Double(hour)), end: h(Double(hour + 1)), sourceName: "Shared", sourceBundle: "app.a",
              value: 1, isMergedSum: merged)
        }
        let samples = [s("app.a", "Model1", 0.5, 2.5), s("app.b", "Model2", 1, 1), s("app.a", "Model3", 5, 6)]
        func models(_ buckets: [B]) -> Set<String?> {
            Set(SummedSampleDedup.devices(buckets: buckets, samples: samples).map(\.productType))
        }
        #expect(models([b(1), b(0), b(2)]) == ["Model1"])
        #expect(models([b(0), b(1, merged: true)]) == ["Model1", "Model2"])
        #expect(models([b(3), b(4)]) == [])
    }

    @Test func threeIdenticalDailySamplesCountOnce() {
        // Withings daily basal written three times: same source, start, end.
        let day = (0..<3).map { sample("UUID-\($0)", withings, h(0), h(24), 1_968) }
        let b = buckets(24, samples: day) { _ in ("Withings", withings) }
        #expect(b.compactMap(\.value).reduce(0, +).rounded() == 5_904) // what HealthKit sums
        let points = SummedSampleDedup.points(buckets: b, samples: day)
        #expect(points.count == 24)
        #expect(abs(points.map(\.value).reduce(0, +) - 1_968) < 1e-6)
        #expect(points.allSatisfy { abs($0.value - 82) < 1e-9 && $0.source == "Withings" })
        #expect(SummedSampleDedup.duplicateGroupCount(day) == 1)
    }

    @Test func zeroDurationDuplicatesGoToStartHour() {
        let instant = (0..<3).map { sample("U\($0)", withings, h(23), h(23), 1_968) }
        let b = buckets(24, samples: instant) { _ in ("Withings", withings) }
        let points = SummedSampleDedup.points(buckets: b, samples: instant)
        #expect(points == [.init(date: h(23), value: 1_968, source: "Withings")])
    }

    @Test func keptCopyIsLargestUUIDWhenValuesDiffer() {
        let group = [sample("A", withings, h(0), h(1), 10),
                     sample("C", withings, h(0), h(1), 30),
                     sample("B", withings, h(0), h(1), 20)]
        let b = buckets(1, samples: group) { _ in ("Withings", withings) }
        #expect(SummedSampleDedup.points(buckets: b, samples: group).map(\.value) == [30])
    }

    @Test func differentSourcesAtSameStartKeepPerHourSourceRule() {
        // Watch and iPhone both log the same hour; that is not a duplicate.
        let samples = [sample("W1", watch, h(0), h(1), 500),
                       sample("P1", phone, h(0), h(1), 450),
                       sample("P2", phone, h(1), h(2), 300)]
        #expect(SummedSampleDedup.extraCopies(samples).isEmpty)
        #expect(SummedSampleDedup.bestSourceIndex(["iPhone D", "Apple Watch D"]) == 1)
        #expect(SummedSampleDedup.bestSourceIndex(["Withings", "iPhone D"]) == 1)
        #expect(SummedSampleDedup.bestSourceIndex(["Withings", "Zepp"]) == 0)
        #expect(SummedSampleDedup.bestSourceIndex([]) == nil)
        let b = buckets(2, samples: samples) { i in i == 0 ? ("Apple Watch D", watch) : ("iPhone D", phone) }
        let points = SummedSampleDedup.points(buckets: b, samples: samples)
        #expect(points == [.init(date: h(0), value: 500, source: "Apple Watch D"),
                           .init(date: h(1), value: 300, source: "iPhone D")])
    }

    @Test func duplicatesOfAnotherSourceDoNotTouchTheChosenSource() {
        // Watch is chosen; the iPhone duplicates are not in the Watch's sum.
        let samples = [sample("W1", watch, h(0), h(1), 500),
                       sample("P1", phone, h(0), h(1), 450),
                       sample("P2", phone, h(0), h(1), 450)]
        let b = buckets(1, samples: samples) { _ in ("Apple Watch D", watch) }
        #expect(SummedSampleDedup.points(buckets: b, samples: samples).map(\.value) == [500])
    }

    @Test func noDuplicatesLeavesOutputUnchanged() {
        let samples = (0..<48).map { sample("S\($0)", watch, h(Double($0) / 2), h(Double($0) / 2 + 0.25), Double($0 % 7 + 1)) }
        let b = buckets(24, samples: samples) { _ in ("Apple Watch D", watch) }
        let points = SummedSampleDedup.points(buckets: b, samples: samples)
        let expected = b.compactMap { x in x.value.map { SummedSampleDedup.Point(date: x.start, value: $0, source: "Apple Watch D") } }
        #expect(points == expected)
    }

    @Test func mergedFallbackSumIsLeftAsHealthKitReportsIt() {
        let samples = (0..<2).map { sample("U\($0)", withings, h(0), h(1), 10) }
        let b = [B(start: h(0), end: h(1), sourceName: nil, sourceBundle: nil, value: 20, isMergedSum: true)]
        #expect(SummedSampleDedup.points(buckets: b, samples: samples).map(\.value) == [20])
    }

    @Test func longSampleIsRemovedHourByHourByOverlap() {
        // 90 minutes from 00:30 to 02:00, written twice, next to a single
        // sample in hour 1: the copy is taken out as 1/3 + 2/3 of its value.
        let samples = [sample("L1", withings, h(0.5), h(2), 90),
                       sample("L2", withings, h(0.5), h(2), 90),
                       sample("X", withings, h(1.25), h(1.5), 7)]
        let b = buckets(3, samples: samples) { _ in ("Withings", withings) }
        #expect(b.map(\.value) == [60, 127, nil])
        let points = SummedSampleDedup.points(buckets: b, samples: samples)
        #expect(points.count == 2)
        #expect(abs(points[0].value - 30) < 1e-9)
        #expect(abs(points[1].value - 67) < 1e-9)
    }

    @Test func samplesBeyondTheWindowEdgesAreClipped() {
        // A duplicated sample that starts before the first bucket only
        // affects the buckets it overlaps.
        let samples = (0..<2).map { sample("E\($0)", withings, h(-1), h(1), 20) }
        let b = buckets(2, samples: samples) { _ in ("Withings", withings) }
        let points = SummedSampleDedup.points(buckets: b, samples: samples)
        #expect(points.map(\.value) == [10])
    }

    @Test func withingsShapeFullDayPairPlusMidnightPartialYieldsV() {
        // 2019–2020 Withings basal: two identical full-day samples and a
        // same-start sample ending at local midnight (1 h in summer, 2 h in
        // winter). One sample per source and start: the longest stays.
        for partialHours in [1.0, 2.0] {
            let v = 1_968.0
            let day = [sample("A", withings, h(0), h(24), v),
                       sample("B", withings, h(0), h(24), v),
                       sample("C", withings, h(0), h(partialHours), v * (24 - 2 * partialHours) / 24)]
            #expect(SummedSampleDedup.duplicateGroupCount(day) == 1)
            #expect(Set(SummedSampleDedup.extraCopies(day).map(\.uuid)) == ["A", "C"])
            let b = buckets(24, samples: day) { _ in ("Withings", withings) }
            #expect(b.compactMap(\.value).reduce(0, +) > 2.8 * v) // what HealthKit sums
            let points = SummedSampleDedup.points(buckets: b, samples: day)
            #expect(points.count == 24)
            #expect(points.allSatisfy { abs($0.value - v / 24) < 1e-9 })
            #expect(abs(points.map(\.value).reduce(0, +) - v) < 1e-6)
        }
    }

    @Test func sameStartLongerSampleFromAnotherSourceIsNotDeduplicated() {
        let samples = [sample("W", withings, h(0), h(1), 50),
                       sample("P", phone, h(0), h(24), 2_400)]
        #expect(SummedSampleDedup.extraCopies(samples).isEmpty)
        #expect(SummedSampleDedup.duplicateGroupCount(samples) == 0)
        let b = buckets(2, samples: samples) { _ in ("Withings", withings) }
        #expect(SummedSampleDedup.points(buckets: b, samples: samples).map(\.value) == [50])
    }

    @Test func nestedSamplesWithDifferentStartsAreNotDeduplicated() {
        let samples = [sample("L", withings, h(0), h(24), 2_400),
                       sample("N", withings, h(2), h(3), 30),
                       sample("O", withings, h(2.5), h(26), 99)]
        #expect(SummedSampleDedup.extraCopies(samples).isEmpty)
        let b = buckets(24, samples: samples) { _ in ("Withings", withings) }
        let points = SummedSampleDedup.points(buckets: b, samples: samples)
        let expected = b.compactMap { x in x.value.map { SummedSampleDedup.Point(date: x.start, value: $0, source: "Withings") } }
        #expect(points == expected)
    }

    @Test func dedupStaysFastOnAYearOfMinuteSamples() {
        // ~525k samples (a year of minute-level steps) and 8,760 buckets,
        // with a duplicate every 1000th sample.
        var samples: [S] = []
        samples.reserveCapacity(526_000)
        for i in 0..<525_600 {
            let s = h(Double(i) / 60), e = h(Double(i + 1) / 60)
            samples.append(sample(String(format: "%08d", i), watch, s, e, 1))
            if i % 1000 == 0 { samples.append(sample(String(format: "D%07d", i), watch, s, e, 1)) }
        }
        let b = (0..<8_760).map { B(start: h(Double($0)), end: h(Double($0 + 1)), sourceName: "Apple Watch D",
                                    sourceBundle: watch, value: 60, isMergedSum: false) }
        let clock = ContinuousClock()
        var points: [SummedSampleDedup.Point] = []
        let elapsed = clock.measure { points = SummedSampleDedup.points(buckets: b, samples: samples) }
        print("SummedSampleDedup year of minute samples: \(elapsed)")
        #expect(points.count == 8_760)
        #expect(abs(points.map(\.value).reduce(0, +) - (525_600 - 526)) < 1e-6)
        #expect(elapsed < .seconds(10))
    }
}
