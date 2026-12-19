import Foundation

// MARK: - Summed metrics: same-source duplicate samples
//
// `HKStatisticsCollectionQuery(.cumulativeSum, .separateBySource)` resolves
// overlap only *between* sources. Inside one source every sample is summed,
// so a source that writes several samples with the same start (seen with
// Withings basal energy in 2019–2020: a duplicated daily sample plus a
// same-start sample ending at midnight) inflates the hourly sums. The reader
// keeps the statistics query, so hours without such samples stay identical
// to the Health app, and subtracts what the dropped samples added to the
// chosen source's hour buckets.
//
// Pure values only: the HealthKit callbacks copy what they need into these
// records, which keeps the logic testable without a health store.

nonisolated enum SummedSampleDedup {
    /// One quantity sample, already converted to the metric's unit.
    struct Sample: Sendable, Equatable {
        /// `HKObject.uuid.uuidString`.
        let uuid: String
        /// `sourceRevision.source.bundleIdentifier`.
        let sourceBundle: String
        let start: Date
        let end: Date
        let value: Double
        var device: MetricSource? = nil
    }

    /// One hour interval of the statistics collection, with the source the
    /// reader picked for it.
    struct Bucket: Sendable, Equatable {
        let start: Date
        let end: Date
        /// Display name of the chosen source; nil when the hour has none.
        let sourceName: String?
        /// Bundle identifier of the chosen source.
        let sourceBundle: String?
        /// HealthKit's sum for the chosen source, or the merged sum when the
        /// source has none.
        let value: Double?
        /// True when `value` is HealthKit's merged (all-source) sum.
        let isMergedSum: Bool
    }

    struct Point: Sendable, Equatable {
        let date: Date
        let value: Double
        let source: String
    }

    /// The devices behind the hours that are sent: samples of the chosen app,
    /// or of every app where HealthKit's merged sum is used.
    static func devices(buckets: [Bucket], samples: [Sample]) -> Set<MetricSource> {
        let buckets = buckets.sorted { $0.start < $1.start }
        var found: Set<MetricSource> = []
        for sample in samples {
            guard let device = sample.device, !found.contains(device) else { continue }
            var low = 0, high = buckets.count
            while low < high {
                let middle = (low + high) / 2
                if buckets[middle].end <= sample.start { low = middle + 1 } else { high = middle }
            }
            while low < buckets.count, buckets[low].start < sample.end || buckets[low].start == sample.start {
                if buckets[low].isMergedSum || buckets[low].sourceBundle == sample.sourceBundle {
                    found.insert(device)
                    break
                }
                low += 1
            }
        }
        return found
    }

    // MARK: Source choice (Apple Health rule: Watch first, then iPhone)

    /// Index of the source an hour is attributed to: a Watch (or "Ultra")
    /// first, then an iPhone, else the first source HealthKit lists.
    static func bestSourceIndex(_ names: [String]) -> Int? {
        if let i = names.firstIndex(where: {
            $0.localizedCaseInsensitiveContains("Ultra") ||
            $0.localizedCaseInsensitiveContains("Apple Watch") ||
            $0.localizedCaseInsensitiveContains("Watch")
        }) { return i }
        if let i = names.firstIndex(where: { $0.localizedCaseInsensitiveContains("iPhone") }) { return i }
        return names.isEmpty ? nil : 0
    }

    // MARK: Duplicates

    private struct Key: Hashable {
        let source: String
        let start: Date
    }

    /// The samples to drop. Within one source, samples that share a start
    /// collapse to the longest one: every other sample with that start lies
    /// inside it and is dropped (one sample per source and start, as the old
    /// XML importer kept). Identical copies (same start and end) are the
    /// special case. Never across sources, and never for samples with
    /// different starts, even when they overlap or nest.
    ///
    /// Among equally long samples the kept one has the largest UUID string:
    /// HealthKit does not expose when a sample was created, and the choice
    /// is deterministic across reads.
    static func extraCopies(_ samples: [Sample]) -> [Sample] {
        var groups: [Key: [Sample]] = [:]
        groups.reserveCapacity(samples.count)
        for s in samples {
            groups[Key(source: s.sourceBundle, start: s.start), default: []].append(s)
        }
        var extra: [Sample] = []
        for (_, group) in groups where group.count > 1 {
            let kept = group.max(by: { ($0.end, $0.uuid) < ($1.end, $1.uuid) })!
            // Same start and end ≤ kept.end: each one lies inside `kept`.
            extra.append(contentsOf: group.filter { $0.uuid != kept.uuid })
        }
        return extra
    }

    /// Number of groups (same source and start, two or more samples) in
    /// `samples`.
    static func duplicateGroupCount(_ samples: [Sample]) -> Int {
        var counts: [Key: Int] = [:]
        for s in samples { counts[Key(source: s.sourceBundle, start: s.start), default: 0] += 1 }
        return counts.values.filter { $0 > 1 }.count
    }

    /// What `samples` add to each bucket, per source bundle, apportioned the
    /// way HealthKit fills cumulative hourly buckets: a sample with duration
    /// is split linearly by its overlap with each bucket; a zero-duration
    /// sample goes whole to the bucket containing its start. `buckets` must
    /// be sorted by start and must not overlap.
    static func contributions(of samples: [Sample], buckets: [Bucket]) -> [String: [Int: Double]] {
        var out: [String: [Int: Double]] = [:]
        guard !buckets.isEmpty else { return out }
        for s in samples {
            // First bucket that ends after the sample starts.
            var lo = 0, hi = buckets.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if buckets[mid].end <= s.start { lo = mid + 1 } else { hi = mid }
            }
            let duration = s.end.timeIntervalSince(s.start)
            if duration <= 0 {
                if lo < buckets.count, buckets[lo].start <= s.start {
                    out[s.sourceBundle, default: [:]][lo, default: 0] += s.value
                }
                continue
            }
            var i = lo
            while i < buckets.count, buckets[i].start < s.end {
                let overlap = min(s.end, buckets[i].end).timeIntervalSince(max(s.start, buckets[i].start))
                if overlap > 0 {
                    out[s.sourceBundle, default: [:]][i, default: 0] += s.value * overlap / duration
                }
                i += 1
            }
        }
        return out
    }

    // MARK: Hourly points

    /// The uploaded hourly points: each bucket's chosen-source sum minus
    /// what that source's extra copies added to the bucket. A merged
    /// (fallback) sum is left as HealthKit reports it. Buckets that end at
    /// or below zero are dropped, as before.
    static func points(buckets: [Bucket], samples: [Sample]) -> [Point] {
        let extra = extraCopies(samples)
        let excess = extra.isEmpty ? [:] : contributions(of: extra, buckets: buckets)
        var out: [Point] = []
        out.reserveCapacity(buckets.count)
        for (i, b) in buckets.enumerated() {
            guard var value = b.value else { continue }
            if !b.isMergedSum, let bundle = b.sourceBundle, let minus = excess[bundle]?[i] {
                let raw = value
                value -= minus
                // Float noise from the apportioning must not leave a sliver.
                if value <= raw * 1e-9 { value = 0 }
            }
            guard value > 0 else { continue }
            out.append(Point(date: b.start, value: value, source: b.sourceName ?? "iPhone"))
        }
        return out
    }
}
