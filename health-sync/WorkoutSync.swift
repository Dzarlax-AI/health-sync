//
//  WorkoutSync.swift
//  health-sync
//
//  HKWorkout → server `/health/workouts` payload. The server (Go)
//  deserialises the manual Health Auto Export shape — every field follows
//  that convention (camelCase, `{qty, units}` for quantities). See
//  `internal/handler/workouts.go::haeWorkout` for the receiver side.
//
//  Optional channels are gated by AppStorage settings:
//    - `syncWorkouts`        — master switch; SyncEngine skips this whole
//                              codepath when off
//    - `workoutHRTimeline`   — emit per-sample `heartRateData` array
//                              (typically 200–600 entries per workout;
//                              powers HR-zone-time on the server)
//    - `workoutGPS`          — reserved; server currently discards route
//                              data so we skip the query entirely until
//                              the server consumes it
//
//  Encoded as a top-level `{"data":{"workouts":[…]}}` JSON document and
//  POSTed to `<serverURL>/health/workouts`. Server upserts on the workout
//  UUID, so resending is idempotent — the SyncEngine includes the last
//  N hours of workouts on every cycle (same overlap rule as metrics).
//

@preconcurrency import HealthKit
import Foundation

// MARK: - Payload (HAE manual-export shape)

struct WorkoutsPayload: Encodable, Sendable {
    struct DataWrapper: Encodable, Sendable {
        let workouts: [WorkoutItem]
    }
    let data: DataWrapper

    init(items: [WorkoutItem]) { self.data = DataWrapper(workouts: items) }
}

struct WorkoutItem: Encodable, Sendable {
    let id: String
    let name: String
    let start: String
    let end: String
    let duration: Double            // seconds
    let isIndoor: Bool
    let location: String            // "Indoor" | "Outdoor"

    let avgHeartRate:       Quantity?
    let maxHeartRate:       Quantity?
    let activeEnergyBurned: Quantity?
    let intensity:          Quantity?
    let distance:           Quantity?
    let avgSpeed:           Quantity?
    let maxSpeed:           Quantity?
    let elevationUp:        Quantity?
    let temperature:        Quantity?
    let humidity:           Quantity?

    /// Per-sample HR timeline. Empty array if HR-timeline is disabled.
    let heartRateData: [HRSamplePoint]

    /// Step-count samples linked to the workout. Server sums these
    /// (`internal/handler/workouts.go::convertHAEWorkout`) to populate
    /// `step_count_total`. We ship ONE entry with the cumulative total
    /// rather than the raw per-bucket stream — server doesn't keep the
    /// timeline, only the sum, so a single sample is the minimal valid
    /// payload. Empty array when the workout type has no step count
    /// (cycling, swimming, …) or when no samples are linked.
    let stepCount: [StepSample]

    /// Name of the app or device that recorded the workout ("RingConn"). The
    /// server shows it and decides itself which device to read a missing
    /// pulse from. Servers that do not know the field ignore it.
    var sourceName: String? = nil

    struct Quantity: Encodable, Sendable {
        let qty: Double
        let units: String
    }

    struct HRSamplePoint: Encodable, Sendable {
        let date: String
        let Avg:  Double        // Server reads camelCase `Avg`; do not rename.
    }

    struct StepSample: Encodable, Sendable {
        let date: String
        let qty:  Double
    }
}

// MARK: - Display-name mapping

/// Maps `HKWorkoutActivityType` to the human-readable activity name the
/// server uses as `workouts.name`. Every HealthKit type has a name of its own:
/// the server compares a workout with earlier ones of the same name, so two
/// sports under one name would be compared with each other. `"Workout"` is
/// left for types newer than this build; the server compares those with nothing.
///
/// The strings match the server's canonical names: the Apple Health XML
/// importer (`internal/applehealth/parse.go::workoutName`) and the Health
/// Auto Export rows stored before the app, which both use "Indoor Cycling",
/// "Outdoor Cycling", "Swimming" and "Downhill Skiing". The server stores
/// `name` verbatim (no normalization), so a different spelling splits one
/// activity into two names in filters and MCP tools.
nonisolated func workoutDisplayName(_ type: HKWorkoutActivityType, isIndoor: Bool) -> String {
    switch type {
    case .running:                          return isIndoor ? "Indoor Run" : "Outdoor Run"
    case .walking:                          return "Walking"
    case .hiking:                           return "Hiking"
    case .cycling:                          return isIndoor ? "Indoor Cycling" : "Outdoor Cycling"
    case .swimming:                         return "Swimming"
    case .rowing:                           return "Rowing"
    case .elliptical:                       return "Elliptical"
    case .stairClimbing, .stairs,
         .stepTraining:                     return "Stair Stepper"
    case .traditionalStrengthTraining:      return "Traditional Strength Training"
    case .functionalStrengthTraining:       return "Functional Strength Training"
    case .coreTraining:                     return "Core Training"
    case .highIntensityIntervalTraining:    return "HIIT"
    case .yoga:                             return "Yoga"
    case .pilates:                          return "Pilates"
    case .flexibility:                      return "Flexibility"
    case .mindAndBody:                      return "Mind and Body"
    case .dance, .socialDance,
         .cardioDance, .danceInspiredTraining: return "Dance"
    case .tennis:                           return "Tennis"
    case .basketball:                       return "Basketball"
    case .soccer:                           return "Soccer"
    case .americanFootball:                 return "American Football"
    case .baseball:                         return "Baseball"
    case .boxing:                           return "Boxing"
    case .kickboxing:                       return "Kickboxing"
    case .martialArts:                      return "Martial Arts"
    case .climbing:                         return "Climbing"
    case .crossTraining:                    return "Cross Training"
    case .mixedCardio,
         .mixedMetabolicCardioTraining:     return "Mixed Cardio"
    case .skatingSports:                    return "Skating"
    case .snowSports:                       return "Snow Sports"
    case .surfingSports:                    return "Surfing"
    case .waterSports:                      return "Water Sports"
    case .play:                             return "Play"
    case .downhillSkiing:                   return "Downhill Skiing"
    case .equestrianSports:                 return "Equestrian Sports"
    case .underwaterDiving:                 return "Underwater Diving"
    // Spelled as the server's XML importer splits the HealthKit names.
    case .archery:                           return "Archery"
    case .australianFootball:                return "Australian Football"
    case .badminton:                         return "Badminton"
    case .barre:                             return "Barre"
    case .bowling:                           return "Bowling"
    case .cooldown:                          return "Cooldown"
    case .cricket:                           return "Cricket"
    case .crossCountrySkiing:                return "Cross Country Skiing"
    case .curling:                           return "Curling"
    case .discSports:                        return "Disc Sports"
    case .fencing:                           return "Fencing"
    case .fishing:                           return "Fishing"
    case .fitnessGaming:                     return "Fitness Gaming"
    case .golf:                              return "Golf"
    case .gymnastics:                        return "Gymnastics"
    case .handCycling:                       return "Hand Cycling"
    case .handball:                          return "Handball"
    case .hockey:                            return "Hockey"
    case .hunting:                           return "Hunting"
    case .jumpRope:                          return "Jump Rope"
    case .lacrosse:                          return "Lacrosse"
    case .paddleSports:                      return "Paddle Sports"
    case .pickleball:                        return "Pickleball"
    case .preparationAndRecovery:            return "Preparation And Recovery"
    case .racquetball:                       return "Racquetball"
    case .rugby:                             return "Rugby"
    case .sailing:                           return "Sailing"
    case .snowboarding:                      return "Snowboarding"
    case .softball:                          return "Softball"
    case .squash:                            return "Squash"
    case .swimBikeRun:                       return "Swim Bike Run"
    case .tableTennis:                       return "Table Tennis"
    case .taiChi:                            return "Tai Chi"
    case .trackAndField:                     return "Track And Field"
    case .transition:                        return "Transition"
    case .volleyball:                        return "Volleyball"
    case .waterFitness:                      return "Water Fitness"
    case .waterPolo:                         return "Water Polo"
    case .wheelchairRunPace:                 return "Wheelchair Run Pace"
    case .wheelchairWalkPace:                return "Wheelchair Walk Pace"
    case .wrestling:                         return "Wrestling"
    case .other:                            return "Other"
    default:                                return "Workout"
    }
}

// MARK: - Distance type selection

/// Which distance a workout reports. Pure, so the choice is testable
/// without HealthKit objects.
nonisolated enum WorkoutDistance {
    /// The distance type that matches an activity, or nil when the activity
    /// has no distance.
    static func matchingType(for activity: HKWorkoutActivityType) -> HKQuantityTypeIdentifier? {
        switch activity {
        case .running, .walking, .hiking:                       return .distanceWalkingRunning
        case .cycling:                                          return .distanceCycling
        case .swimming:                                         return .distanceSwimming
        case .wheelchairWalkPace, .wheelchairRunPace, .handCycling: return .distanceWheelchair
        case .downhillSkiing, .snowboarding:                    return .distanceDownhillSnowSports
        case .crossCountrySkiing:                               return .distanceCrossCountrySkiing
        case .rowing:                                           return .distanceRowing
        case .paddleSports:                                     return .distancePaddleSports
        case .skatingSports:                                    return .distanceSkatingSports
        default:                                                return nil
        }
    }

    /// Every distance type a workout's statistics may carry, in the order
    /// used when the matching type has none.
    static let allTypes: [HKQuantityTypeIdentifier] = [
        .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .distanceWheelchair,
        .distanceDownhillSnowSports, .distanceCrossCountrySkiing, .distanceRowing,
        .distancePaddleSports, .distanceSkatingSports,
    ]

    /// The distance (km) from the workout's statistics: the matching type
    /// first, else the first other distance type with a positive total
    /// (e.g. an "Other" workout saved with a walking distance).
    static func fromStatistics(activity: HKWorkoutActivityType,
                               statisticsKm: [HKQuantityTypeIdentifier: Double]) -> Double? {
        func valid(_ id: HKQuantityTypeIdentifier) -> Double? {
            statisticsKm[id].flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        if let id = matchingType(for: activity), let km = valid(id) { return km }
        return allTypes.lazy.compactMap(valid).first
    }
}

// MARK: - Fetch

extension HealthKitManager {

    /// Returns workout records in [`since`, `until`] (or `since` → now).
    ///
    /// `includeHRTimeline` controls whether `heartRateData` is populated.
    /// Set to false on cold starts / full-window re-syncs where you only
    /// want the headline numbers and not the per-sample stream (saves
    /// ~200ms per workout and ~50 KB of payload).
    ///
    /// Per-workout builds run concurrently inside a task group; HealthKit
    /// has its own thread pool and handles the parallelism, and each
    /// `buildWorkoutItem` also runs its 4 sub-queries (HR, distance, step
    /// count, speed) in parallel via `async let`. Net effect on a cold
    /// 90-day backfill: ~5x faster than the previous serial loop.
    func fetchWorkouts(since: Date, until: Date? = nil, includeHRTimeline: Bool) async throws -> [WorkoutItem] {
        try await fetchWorkouts(since: since, until: until, includeHRTimeline: includeHRTimeline, options: .regular)
    }

    /// One history workouts chunk: a workout belongs to the chunk containing
    /// its start instant, so one crossing a chunk border is sent once.
    func fetchHistoryWorkouts(since: Date, until: Date, includeHRTimeline: Bool) async throws -> [WorkoutItem] {
        try await fetchWorkouts(since: since, until: until, includeHRTimeline: includeHRTimeline,
                                options: .history(.current))
    }

    private func fetchWorkouts(since: Date, until: Date?, includeHRTimeline: Bool,
                               options: HealthReadOptions) async throws -> [WorkoutItem] {
        let pred = HealthKitManager.samplePredicate(since: since, until: until, options: options)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        let read: [HKWorkout] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: pred,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                completion(.success((raw as? [HKWorkout]) ?? []))
            }
        }
        let workouts = read.filter { options.owns($0.startDate, since: since, until: until) }
        guard !workouts.isEmpty else { return [] }

        // Fan out to a task group. We index results because the task group
        // returns in completion order, not submission order, and we'd
        // rather hand the server a startDate-sorted batch (same as the
        // original sequential output) for log readability and stable
        // debugging diffs.
        return await withTaskGroup(of: (Int, WorkoutItem).self) { group in
            for (i, w) in workouts.enumerated() {
                group.addTask {
                    let item = await self.buildWorkoutItem(w, includeHRTimeline: includeHRTimeline)
                    return (i, item)
                }
            }
            var indexed: [(Int, WorkoutItem)] = []
            indexed.reserveCapacity(workouts.count)
            for await pair in group { indexed.append(pair) }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    // Non-throwing: each inner metric query that can throw is wrapped
    // in `try?` so a transient HealthKit error on one sub-query falls
    // back to nil/[] without aborting the workout (or the surrounding
    // batch in fetchWorkouts).
    private func buildWorkoutItem(_ w: HKWorkout, includeHRTimeline: Bool) async -> WorkoutItem {
        let isIndoor = (w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool) ?? false
        let name = workoutDisplayName(w.workoutActivityType, isIndoor: isIndoor)

        // Aggregates from HKWorkout.statistics(for:) — pulls associated
        // quantity samples that fall within the workout's time interval
        // and returns sum / avg / max as appropriate. iOS 16+.
        let kcal: WorkoutItem.Quantity? = quantity(
            stat: w.statistics(for: HKQuantityType(.activeEnergyBurned)),
            kind: .sum,
            unit: .kilocalorie(),
            units: "kcal"
        )

        // Fan out the four async metric paths in parallel. Each one is an
        // HK query (or pair) with predicateForObjects-then-source-window
        // fallback — independent, so `async let` runs them concurrently
        // under the same actor. Slowest-of-four instead of sum-of-four
        // per workout.
        //
        // Each is wrapped in `try?` so a transient HealthKit error on one
        // sub-query degrades to nil/[] at the field level — the workout
        // still ships with whatever succeeded.
        async let hrSamplesAsync     = heartRateSamples(for: w)
        async let hrAggsAsync        = heartRateAggregates(for: w)
        async let distanceAsync      = distanceQuantity(for: w)
        async let stepCountAsync     = stepCountSamples(for: w)
        async let speedStatsAsync    = speedAggregates(for: w)

        // HR strategy. Both branches scope the query by
        // `predicateForObjects(from: workout)` rather than
        // `workout.statistics(for: .heartRate)` because the latter
        // returns nil for many Apple-Watch workouts (their HR samples
        // are associated via HKObjectAssociation rather than "saved
        // into" the workout via HKWorkoutBuilder.addSamples).
        // Empirically observed on 78/78 walking workouts during the
        // 60-day backfill on PR #3.
        //
        //  - includeHRTimeline=true → use the materialised samples,
        //    compute avg/max in Swift from them, ship as
        //    heartRateData (one query, two outputs).
        //  - includeHRTimeline=false → use the stats-only aggregates
        //    query; no per-sample materialisation. ~200ms saving per
        //    workout on cold syncs.
        //
        // Both child tasks are kicked off above so they run in parallel;
        // we await whichever path we need.
        let hrPoints: [WorkoutItem.HRSamplePoint]
        let avgHR: WorkoutItem.Quantity?
        let maxHR: WorkoutItem.Quantity?
        if includeHRTimeline {
            hrPoints = (try? await hrSamplesAsync) ?? []
            avgHR = hrPoints.isEmpty ? nil : WorkoutItem.Quantity(
                qty: hrPoints.reduce(0.0) { $0 + $1.Avg } / Double(hrPoints.count),
                units: "bpm"
            )
            maxHR = hrPoints.map(\.Avg).max().map {
                WorkoutItem.Quantity(qty: $0, units: "bpm")
            }
        } else {
            hrPoints = []
            // `?? nil` collapses HKStatistics?? (from `try?` on a
            // function that itself returns HKStatistics?) to HKStatistics?.
            let stats: HKStatistics? = (try? await hrAggsAsync) ?? nil
            avgHR = bpmQuantity(stats?.averageQuantity())
            maxHR = bpmQuantity(stats?.maximumQuantity())
        }
        // `?? nil` collapses the `Quantity??` from `try?` on a method
        // that itself returns `Quantity?` back to `Quantity?`. Without
        // it the WorkoutItem field type wouldn't match.
        let distance: WorkoutItem.Quantity? = (try? await distanceAsync) ?? nil
        let stepCount = (try? await stepCountAsync) ?? []

        // Speed: single HKStatistics with both discreteAverage and
        // discreteMax options — one query feeds both fields. m/s →
        // km/hr conversion lives in `speedQuantity` below.
        let speedStats: HKStatistics? = (try? await speedStatsAsync) ?? nil
        let avgSpeed = speedQuantity(speedStats?.averageQuantity())
        let maxSpeed = speedQuantity(speedStats?.maximumQuantity())

        let intensity   = metadataQuantity(w, key: HKMetadataKeyAverageMETs,         unit: HKUnit(from: "kcal/(kg*hr)"), units: "MET")
        let elevationUp = metadataQuantity(w, key: HKMetadataKeyElevationAscended,   unit: .meter(),                     units: "m")
        let temperature = metadataQuantity(w, key: HKMetadataKeyWeatherTemperature,  unit: .degreeCelsius(),             units: "degC")
        // Apple Watch's HKMetadataKeyWeatherHumidity writes 0..100
        // directly (e.g. `71` for 71%), not the standard
        // HKUnit.percent() 0..1 fraction. Tell metadataQuantity to skip
        // its percent → 0..100 scaling for this specific key.
        let humidity    = metadataQuantity(w, key: HKMetadataKeyWeatherHumidity,     unit: .percent(),                   units: "%", percentIsAbsolute: true)

        return WorkoutItem(
            id: w.uuid.uuidString,
            name: name,
            start: serverDate(w.startDate),
            end:   serverDate(w.endDate),
            duration: w.duration,
            isIndoor: isIndoor,
            location: isIndoor ? "Indoor" : "Outdoor",
            avgHeartRate: avgHR,
            maxHeartRate: maxHR,
            activeEnergyBurned: kcal,
            intensity: intensity,
            distance: distance,
            avgSpeed: avgSpeed,
            maxSpeed: maxSpeed,
            elevationUp: elevationUp,
            temperature: temperature,
            humidity: humidity,
            heartRateData: hrPoints,
            stepCount: stepCount,
            sourceName: w.sourceRevision.source.name
        )
    }

    // MARK: helpers

    private enum AggKind { case sum, average, maximum }

    private func quantity(
        stat: HKStatistics?,
        kind: AggKind,
        unit: HKUnit,
        units: String
    ) -> WorkoutItem.Quantity? {
        let q: HKQuantity?
        switch kind {
        case .sum:      q = stat?.sumQuantity()
        case .average:  q = stat?.averageQuantity()
        case .maximum:  q = stat?.maximumQuantity()
        }
        guard let v = q?.doubleValue(for: unit), v.isFinite, v > 0 else { return nil }
        return WorkoutItem.Quantity(qty: v, units: units)
    }

    private func distanceQuantity(for w: HKWorkout) async throws -> WorkoutItem.Quantity? {
        // 1. The workout's own statistics (`statistics(for:)`, iOS 16+): the
        //    total its recording app saved with it. Many workouts (third-party
        //    apps, older watchOS, a large share of walks) carry a distance
        //    total there but no distance samples linked to the workout, so
        //    the sample queries below found nothing for them. This is also
        //    what the Apple Health XML export reports as the workout's
        //    distance.
        let statisticsKm = Dictionary(uniqueKeysWithValues: WorkoutDistance.allTypes.compactMap { id in
            w.statistics(for: HKQuantityType(id))?.sumQuantity().map { (id, $0.doubleValue(for: .meterUnit(with: .kilo))) }
        })
        if let km = WorkoutDistance.fromStatistics(activity: w.workoutActivityType, statisticsKm: statisticsKm) {
            return WorkoutItem.Quantity(qty: km, units: "km")
        }
        // Then the distance type that matches the activity. For activities
        // that don't track distance (yoga, strength training) there is none.
        guard let id = WorkoutDistance.matchingType(for: w.workoutActivityType) else { return nil }
        let type = HKQuantityType(id)
        // Two-stage query identical in shape to stepCountSamples below:
        //
        //   2. Workout-scoped via predicateForObjects(from:) — catches
        //      samples that Apple linked to the workout (typical for
        //      Watch-recorded walks).
        //   3. Source-filtered time-overlap on the workout's source,
        //      with manual apportionment for partial-overlap samples.
        //      Catches CMPedometer distance for passive iPhone walks.
        //
        // Source filter is critical: walks on a user with Watch+Phone+
        // RingConn typically record distance redundantly on multiple
        // sources. Summing all would inflate by 2-3x. Filtering to the
        // workout's own source (`w.sourceRevision.source`) picks the
        // device that recorded the workout and uses its distance only.
        let workoutPred = HKQuery.predicateForObjects(from: w)
        if let q = try await statsQuantity(type: type, predicate: workoutPred, options: [.cumulativeSum]),
           let qty = quantity(stat: q, kind: .sum, unit: .meterUnit(with: .kilo), units: "km") {
            return qty
        }
        if let km = try await overlapApportionedSum(type: type, in: w, unit: .meterUnit(with: .kilo)) {
            return WorkoutItem.Quantity(qty: km, units: "km")
        }
        return nil
    }

    /// Convenience: runs an `HKStatisticsQuery` with the given options
    /// (`.cumulativeSum` for additive metrics, `.discreteAverage|Max`
    /// for instantaneous ones) and returns the resulting `HKStatistics?`.
    /// Shared between distance, step-count, HR, and speed paths.
    private func statsQuantity(
        type: HKQuantityType,
        predicate: NSPredicate,
        options: HKStatisticsOptions
    ) async throws -> HKStatistics? {
        // Explicit continuation type: Swift 6 won't propagate the `HKStatistics?`
        // return type into the closure, so `cont.resume(returning: s)` (where
        // `s` is `HKStatistics?`) wouldn't compile without it.
        try await runQuery { completion in
            HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                      options: options) { _, s, err in
                if let err { completion(.failure(err)); return }
                completion(.success(s))
            }
        }
    }

    /// Sums step samples linked to the workout and returns a single
    /// `StepSample` carrying the total (server-side `convertHAEWorkout`
    /// loops and adds, so one entry with the full count is equivalent to
    /// many small entries while keeping the payload tiny). Only emitted
    /// for activities where steps are meaningful (walking, running,
    /// hiking) — cycling/swimming/etc. legitimately have no step count.
    private func stepCountSamples(for w: HKWorkout) async throws -> [WorkoutItem.StepSample] {
        switch w.workoutActivityType {
        case .walking, .running, .hiking, .crossTraining, .stairs,
             .stairClimbing, .stepTraining:
            break
        default:
            return []
        }
        let type = HKQuantityType(.stepCount)

        // Stage 1: workout-scoped via HKObjectAssociation. Catches the
        // rare cases where Apple linked step samples to the workout.
        let workoutPred = HKQuery.predicateForObjects(from: w)
        if let stats = try await statsQuantity(type: type, predicate: workoutPred, options: [.cumulativeSum]),
           let total = stats.sumQuantity()?.doubleValue(for: .count()),
           total.isFinite, total > 0 {
            return [WorkoutItem.StepSample(date: serverDate(w.startDate), qty: total)]
        }

        // Stage 2: source-filtered time-overlap with manual apportionment.
        // See `overlapApportionedSum` below for the predicate rationale.
        if let total = try await overlapApportionedSum(type: type, in: w, unit: .count()) {
            return [WorkoutItem.StepSample(date: serverDate(w.startDate), qty: total)]
        }
        return []
    }

    /// Sums the values of `type`-typed samples that overlap workout `w`,
    /// scoped to `w.sourceRevision.source`, with each sample's value
    /// apportioned by the fraction of its duration that overlaps the
    /// workout window. Returns nil when no sample contributed a
    /// positive value.
    ///
    /// Why each piece:
    ///
    ///   - **Time predicate via NSPredicate(format:)** instead of
    ///     `HKQuery.predicateForSamples(withStart:end:options:)`.
    ///     PR #5 used the default-options variant — empirically it
    ///     missed every CMPedometer step bucket on the 90-day backfill
    ///     (Apple's docs claim default = "intersects range" but
    ///     observed behaviour was strict-containment). PR #7 tried
    ///     OR of strict + encompassing predicates with `withStart:nil`
    ///     to cover encompassing samples — still 0/101 after the
    ///     re-sync. Direct NSPredicate format using the public
    ///     `HKPredicateKeyPathStartDate` / `HKPredicateKeyPathEndDate`
    ///     constants expresses overlap unambiguously:
    ///     `sample.endDate >= w.startDate AND
    ///      sample.startDate <= w.endDate`.
    ///
    ///   - **Source predicate**. Walks on a user with multiple
    ///     wearables (Apple Watch + RingConn + iPhone) typically
    ///     record step and distance redundantly on 2-3 sources.
    ///     Summing all would inflate the workout's step count by
    ///     2-3x. The workout itself was recorded by one specific
    ///     source (`w.sourceRevision.source`); use only that source's
    ///     samples to avoid double-counting. For explicit Watch
    ///     workouts this means Watch's pedometer; for passive iPhone-
    ///     detected walks this means iPhone's CMPedometer.
    ///
    ///   - **Manual apportionment**. A 1-hour pedometer bucket of 600
    ///     steps spanning a 10-minute workout contributes 100 steps,
    ///     not 600. HKStatisticsQuery doesn't apportion partial
    ///     overlaps for cumulativeSum, so Swift-side scaling is
    ///     required.
    ///
    /// Used by both step count and distance fallbacks. Heart rate
    /// stays on the predicateForObjects-only path because for passive
    /// iPhone walks the workout's source is iPhone, which has no HR
    /// hardware — source-filtering for HR would yield zero samples
    /// regardless.
    private func overlapApportionedSum(
        type: HKQuantityType,
        in w: HKWorkout,
        unit: HKUnit
    ) async throws -> Double? {
        let timePred = NSPredicate(
            format: "%K >= %@ AND %K <= %@",
            HKPredicateKeyPathEndDate,   w.startDate as NSDate,
            HKPredicateKeyPathStartDate, w.endDate   as NSDate
        )
        let sourcePred = HKQuery.predicateForObjects(from: [w.sourceRevision.source])
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [timePred, sourcePred])
        let samples: [HKQuantitySample] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: type,
                predicate: pred,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                completion(.success((raw as? [HKQuantitySample]) ?? []))
            }
        }
        let total = samples.reduce(0.0) { sum, s in
            let overlapStart = max(s.startDate, w.startDate)
            let overlapEnd   = min(s.endDate,   w.endDate)
            let overlapDur   = overlapEnd.timeIntervalSince(overlapStart)
            guard overlapDur > 0 else { return sum }
            let sampleDur = max(0.001, s.endDate.timeIntervalSince(s.startDate))
            let fraction  = min(1.0, overlapDur / sampleDur)
            return sum + s.quantity.doubleValue(for: unit) * fraction
        }
        return (total.isFinite && total > 0) ? total : nil
    }

    /// Speed avg+max as a single `HKStatistics`. Same two-stage strategy
    /// as distance/steps: predicateForObjects first (catches workouts
    /// where Apple linked the runningSpeed/cyclingSpeed samples — rare
    /// in practice), then a source-filtered time-window fallback for
    /// the passive case. No manual apportionment because speed is
    /// instantaneous, not cumulative — `.discreteAverage`/`.discreteMax`
    /// handle that natively.
    ///
    /// Returns nil for activities that don't track speed (.walking and
    /// everything strength/yoga). `.walking` is excluded deliberately:
    /// the runningSpeed type only carries data for running motion, and
    /// walking workouts would yield nothing useful here — distance/duration
    /// already cover that metric.
    private func speedAggregates(for w: HKWorkout) async throws -> HKStatistics? {
        let type: HKQuantityType?
        switch w.workoutActivityType {
        case .running:  type = HKQuantityType(.runningSpeed)
        case .cycling:  type = HKQuantityType(.cyclingSpeed)
        default:        type = nil
        }
        guard let type else { return nil }
        let opts: HKStatisticsOptions = [.discreteAverage, .discreteMax]
        let workoutPred = HKQuery.predicateForObjects(from: w)
        if let stats = try await statsQuantity(type: type, predicate: workoutPred, options: opts),
           stats.averageQuantity() != nil || stats.maximumQuantity() != nil {
            return stats
        }
        let timePred = NSPredicate(
            format: "%K >= %@ AND %K <= %@",
            HKPredicateKeyPathEndDate,   w.startDate as NSDate,
            HKPredicateKeyPathStartDate, w.endDate   as NSDate
        )
        let sourcePred = HKQuery.predicateForObjects(from: [w.sourceRevision.source])
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [timePred, sourcePred])
        return try await statsQuantity(type: type, predicate: pred, options: opts)
    }

    /// Converts an `HKQuantity` in HK's native speed unit (m/s) to a
    /// server-shape `Quantity` in km/hr. The server's `NormalizeSpeedKmh`
    /// accepts km/hr verbatim — conversion stays client-side.
    private func speedQuantity(_ q: HKQuantity?) -> WorkoutItem.Quantity? {
        let mpsUnit = HKUnit.meter().unitDivided(by: .second())
        guard let mps = q?.doubleValue(for: mpsUnit), mps.isFinite, mps > 0 else { return nil }
        return WorkoutItem.Quantity(qty: mps * 3.6, units: "km/hr")
    }

    /// Reads a single `HKQuantity` from workout metadata.
    ///
    /// `percentIsAbsolute` overrides the default `HKUnit.percent()`
    /// fraction-form (0..1) handling: when true the raw value is taken
    /// at face value rather than multiplied by 100. Used for
    /// `HKMetadataKeyWeatherHumidity`, which Apple Watch writes as
    /// 0..100 directly (e.g. `71` for 71%) — non-compliant with the
    /// `HKUnit.percent()` documented convention, but consistent across
    /// all 12/12 walks in the 90-day backfill. The boolean is preferable
    /// to a magnitude heuristic (e.g. "scale if raw < 1.0") because the
    /// answer is keyed to the metadata key, not the runtime value —
    /// 1% humidity exists in the real world and shouldn't get
    /// double-scaled.
    private func metadataQuantity(
        _ w: HKWorkout,
        key: String,
        unit: HKUnit,
        units: String,
        percentIsAbsolute: Bool = false
    ) -> WorkoutItem.Quantity? {
        guard let q = w.metadata?[key] as? HKQuantity,
              q.is(compatibleWith: unit)
        else { return nil }
        let raw = q.doubleValue(for: unit)
        let v: Double
        if unit == HKUnit.percent() && !percentIsAbsolute {
            v = raw * 100.0
        } else {
            v = raw
        }
        guard v.isFinite else { return nil }
        return WorkoutItem.Quantity(qty: v, units: units)
    }

    /// Stats-only HR aggregates (avg + max) for a workout, computed by
    /// HealthKit without materialising individual samples. Used when
    /// `includeHRTimeline` is off — saves ~200ms per workout vs the
    /// full sample fetch + Swift-side aggregation. The
    /// `predicateForObjects(from: workout)` scope is the same as
    /// `heartRateSamples` (and is necessary for the reason described
    /// there).
    private func heartRateAggregates(for w: HKWorkout) async throws -> HKStatistics? {
        try await statsQuantity(
            type: HKQuantityType(.heartRate),
            predicate: HKQuery.predicateForObjects(from: w),
            options: [.discreteAverage, .discreteMax]
        )
    }

    /// Maps an `HKQuantity` (in heart-rate units) to a server-shape
    /// `WorkoutItem.Quantity`. Centralised so both HR code paths
    /// (timeline-on samples + timeline-off stats) share the same
    /// finite/positive guards and the same `bpm` unit constant.
    private func bpmQuantity(_ q: HKQuantity?) -> WorkoutItem.Quantity? {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        guard let v = q?.doubleValue(for: bpm), v.isFinite, v > 0 else { return nil }
        return WorkoutItem.Quantity(qty: v, units: "bpm")
    }

    /// Returns HR samples linked to the workout, formatted as server
    /// HRSamplePoint items. Single source of truth — `buildWorkoutItem`
    /// reuses the same array to compute avg/max in Swift AND (optionally)
    /// to emit the per-sample timeline. Avoids running two near-identical
    /// queries per workout.
    private func heartRateSamples(for w: HKWorkout) async throws -> [WorkoutItem.HRSamplePoint] {
        let hrType = HKQuantityType(.heartRate)
        // Scope to HR samples linked to THIS workout via HKObjectAssociation,
        // not a time-window query. The workout was recorded by one device
        // (typically the Apple Watch); HR samples from concurrent sources
        // — a second wearable on the other wrist, an iPhone optical sensor
        // reading during a passive walk, a third-party chest strap that's
        // also writing to Health — would pollute the time-in-zone
        // computation server-side if included. The workout-scoped predicate
        // returns exactly the samples Apple associated with this session.
        // The redundant time predicate is kept as an AND term —
        // `predicateForObjects(from:)` already implies the workout's
        // interval per Apple's docs, but explicit beats implicit.
        let timePred = HKQuery.predicateForSamples(withStart: w.startDate, end: w.endDate)
        let workoutPred = HKQuery.predicateForObjects(from: w)
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [workoutPred, timePred])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let samples: [HKQuantitySample] = try await runQuery { completion in
            HKSampleQuery(
                sampleType: hrType,
                predicate: pred,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, raw, err in
                if let err { completion(.failure(err)); return }
                completion(.success((raw as? [HKQuantitySample]) ?? []))
            }
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return samples.compactMap { s in
            let v = s.quantity.doubleValue(for: bpm)
            guard v.isFinite, v > 0 else { return nil }
            return WorkoutItem.HRSamplePoint(
                date: serverDate(s.startDate),
                Avg: v
            )
        }
    }
}
